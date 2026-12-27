import Foundation
import Network

/// Plays one stream over a single TCP connection (RTSP with interleaved RTP).
/// Not reusable: make a new client for each attempt.
final class RTSPClient: @unchecked Sendable {
    private enum Message {
        case response(RTSPResponse)
        case packet(channel: UInt8, [UInt8])
    }

    private static let stallTimeout: TimeInterval = 10

    private let source: StreamSource
    private let queue = DispatchQueue(label: "dev.nigri.vision.rtsp")
    private let connection: NWConnection

    // Only touched on `queue`.
    private var lastActivity = Date()
    private var stalled = false
    private var opening: CheckedContinuation<Void, Error>?

    // Only touched by the task running the client.
    private var buffer: [UInt8] = []
    private var position = 0
    private var sequence = 0
    private var auth: Authenticator?
    private var session: String?

    init(_ source: StreamSource) {
        self.source = source
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        connection = NWConnection(
            host: NWEndpoint.Host(source.host),
            port: NWEndpoint.Port(rawValue: UInt16(clamping: source.port)) ?? 554,
            using: NWParameters(tls: nil, tcp: tcp)
        )
    }

    /// Checks address and login without starting the video.
    func check() async throws {
        try await connected { _ = try await self.describe() }
    }

    /// Delivers pictures until the task is cancelled or the connection fails.
    func play(_ onPicture: @escaping (VideoCodec, AccessUnit) -> Void) async throws {
        try await connected {
            let (track, base) = try await self.describe()
            let setup = try await self.request("SETUP", track.controlURL(base: base),
                                               ["Transport": "RTP/AVP/TCP;unicast;interleaved=0-1"])
            let parts = (setup.header("Session") ?? "").split(separator: ";")
            self.session = parts.first.map(String.init)
            let timeout = parts.compactMap { part -> Double? in
                let part = part.trimmingCharacters(in: .whitespaces)
                return part.hasPrefix("timeout=") ? Double(part.dropFirst(8)) : nil
            }.first ?? 60
            _ = try await self.request("PLAY", base, ["Range": "npt=0.000-"])

            var depacketizer = Depacketizer(codec: track.codec, payloadType: track.payloadType,
                                            parameterSets: track.parameterSets)
            var keepAlive = Date()
            while true {
                try Task.checkCancellation()
                if case .packet(channel: 0, let packet) = try await self.nextMessage() {
                    for unit in depacketizer.push(packet) { onPicture(track.codec, unit) }
                }
                if Date().timeIntervalSince(keepAlive) > max(5, timeout / 2) {
                    keepAlive = Date()
                    // The answer comes back between packets and is skipped by the loop.
                    self.send("GET_PARAMETER", base)
                }
            }
        }
    }

    // MARK: Requests

    private func describe() async throws -> (VideoTrack, base: String) {
        let response = try await request("DESCRIBE", source.url, ["Accept": "application/sdp"])
        guard let track = VideoTrack(sdp: response.body) else { throw StreamError.unsupported }
        return (track, response.header("Content-Base") ?? source.url)
    }

    private func request(_ method: String, _ uri: String, _ headers: [String: String] = [:]) async throws -> RTSPResponse {
        let hadAuth = auth != nil
        send(method, uri, headers)
        var response = try await nextResponse()
        if response.status == 401, let fresh = Authenticator(challenges: response.headers["www-authenticate"] ?? []) {
            // One answer per challenge: recorders lock accounts after repeated failures.
            if hadAuth, fresh == auth { throw StreamError.badLogin }
            auth = fresh
            send(method, uri, headers)
            response = try await nextResponse()
        }
        switch response.status {
        case 200: return response
        case 401, 403: throw StreamError.badLogin
        default: throw StreamError.refused(response.status)
        }
    }

    private func send(_ method: String, _ uri: String, _ headers: [String: String] = [:]) {
        sequence += 1
        var text = "\(method) \(uri) RTSP/1.0\r\nCSeq: \(sequence)\r\nUser-Agent: Vision\r\n"
        if let session { text += "Session: \(session)\r\n" }
        if let auth {
            text += "Authorization: "
                + auth.header(method: method, uri: uri, username: source.username, password: source.password) + "\r\n"
        }
        for (name, value) in headers { text += "\(name): \(value)\r\n" }
        connection.send(content: Data((text + "\r\n").utf8), completion: .contentProcessed { _ in })
    }

    // MARK: Reading

    private func nextResponse() async throws -> RTSPResponse {
        while true {
            if case .response(let response) = try await nextMessage() { return response }
        }
    }

    private func nextMessage() async throws -> Message {
        while true {
            try await fill(1)
            if buffer[position] == 0x24 { // "$": interleaved packet
                try await fill(4)
                let channel = buffer[position + 1]
                let size = Int(buffer[position + 2]) << 8 | Int(buffer[position + 3])
                try await fill(4 + size)
                let packet = Array(buffer[position + 4..<position + 4 + size])
                position += 4 + size
                return .packet(channel: channel, packet)
            }
            if buffer[position] == 0x0D || buffer[position] == 0x0A || buffer[position] == 0x20 {
                position += 1 // stray whitespace between messages
                continue
            }
            return .response(try await readResponse())
        }
    }

    private func readResponse() async throws -> RTSPResponse {
        var length = 4
        while true {
            try await fill(length)
            if buffer[(position + length - 4)..<(position + length)].elementsEqual([13, 10, 13, 10]) { break }
            length += 1
            guard length < 65536 else { throw StreamError.closed }
        }
        let head = String(decoding: buffer[position..<position + length - 4], as: UTF8.self)
        guard var response = RTSPResponse(head: head) else { throw StreamError.closed }
        position += length
        let size = response.header("Content-Length").flatMap { Int($0) } ?? 0
        guard (0..<1_000_000).contains(size) else { throw StreamError.closed }
        try await fill(size)
        response.body = String(decoding: buffer[position..<position + size], as: UTF8.self)
        position += size
        return response
    }

    /// Makes sure `count` unread bytes are buffered.
    private func fill(_ count: Int) async throws {
        while buffer.count - position < count {
            if position > 0 {
                buffer.removeFirst(position)
                position = 0
            }
            buffer.append(contentsOf: try await receive())
        }
    }

    private func receive() async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 17) { data, _, _, _ in
                self.lastActivity = Date()
                if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(throwing: self.stalled ? StreamError.stalled : StreamError.closed)
                }
            }
        }
    }

    // MARK: Connection

    private func connected(_ body: @escaping () async throws -> Void) async throws {
        try await withTaskCancellationHandler {
            defer { connection.cancel() }
            try Task.checkCancellation()
            try await open()
            let watchdog = DispatchSource.makeTimerSource(queue: queue)
            watchdog.schedule(deadline: .now() + 1, repeating: 1)
            watchdog.setEventHandler { [self] in
                guard Date().timeIntervalSince(lastActivity) > Self.stallTimeout else { return }
                stalled = true
                connection.cancel()
            }
            watchdog.resume()
            defer { watchdog.cancel() }
            do {
                try await body()
            } catch {
                try Task.checkCancellation()
                throw error
            }
            if session != nil { send("TEARDOWN", source.url) }
        } onCancel: {
            connection.cancel()
        }
    }

    private func open() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                opening = continuation
                connection.stateUpdateHandler = { [self] state in
                    switch state {
                    case .ready: opened(.success(()))
                    case .waiting, .failed: opened(.failure(StreamError.unreachable))
                    case .cancelled:
                        opened(.failure(CancellationError()))
                        // Breaks the cycle between the connection and this handler.
                        connection.stateUpdateHandler = nil
                    default: break
                    }
                }
                connection.start(queue: queue)
            }
        }
    }

    private func opened(_ result: Result<Void, Error>) {
        lastActivity = Date()
        opening?.resume(with: result)
        opening = nil
    }
}
