import Foundation
import Network

enum MotionEvent: Equatable {
    /// The recorder accepted the subscription.
    case connected
    case started(camera: Int)
    case stopped(camera: Int)

    /// Reads lines like `Code=VideoMotion;action=Start;index=1;data={`. The recorder counts cameras from 0.
    init?(line: String) {
        var fields: [Substring: Substring] = [:]
        for field in line.split(separator: ";") {
            let pair = field.split(separator: "=", maxSplits: 1)
            if pair.count == 2 { fields[pair[0]] = pair[1] }
        }
        guard fields["Code"] == "VideoMotion", let index = fields["index"].flatMap({ Int($0) }) else { return nil }
        switch fields["action"] {
        case "Start": self = .started(camera: index + 1)
        case "Stop": self = .stopped(camera: index + 1)
        default: return nil
        }
    }
}

/// Subscribes to the motion detection of the recorder itself: no video is received or analyzed.
/// The answer is a multipart document that never ends. URLSession holds such parts back, so this
/// reads the connection directly.
enum MotionListener {
    private static let path = "/cgi-bin/eventManager.cgi?action=attach&codes=[VideoMotion]&heartbeat=5"
    /// Several missed heartbeats in a row mean the connection is dead.
    private static let silenceTimeout: TimeInterval = 20

    /// Ends with an error when the connection is lost. Stop listening by cancelling the task that reads it.
    static func events(from recorder: Recorder) -> AsyncThrowingStream<MotionEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await listen(to: recorder) { continuation.yield($0) }
                    continuation.finish(throwing: StreamError.closed)
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func listen(to recorder: Recorder, onEvent: (MotionEvent) -> Void) async throws {
        guard let challenges = try await attach(to: recorder, auth: nil, onEvent) else { return }
        guard let auth = Authenticator(challenges: challenges) else { throw StreamError.badLogin }
        // One answer per challenge: recorders lock accounts after repeated failures.
        if try await attach(to: recorder, auth: auth, onEvent) != nil { throw StreamError.badLogin }
    }

    /// Reads events until the connection ends. Returns the login challenges if the recorder asks for a login.
    private static func attach(to recorder: Recorder, auth: Authenticator?,
                               _ onEvent: (MotionEvent) -> Void) async throws -> [String]? {
        var request = "GET \(path) HTTP/1.1\r\nHost: \(recorder.host):\(recorder.webPort)\r\nUser-Agent: Vision\r\n"
        if let auth {
            request += "Authorization: " + auth.header(method: "GET", uri: path, username: recorder.username,
                                                       password: recorder.password) + "\r\n"
        }
        var status: Int?
        var challenges: [String] = []
        var inHead = true
        for try await line in lines(from: recorder, request: request + "\r\n") {
            if !inHead {
                if let event = MotionEvent(line: line) { onEvent(event) }
            } else if status == nil {
                status = line.split(separator: " ").dropFirst().first.flatMap { Int($0) } ?? 0
            } else if line.lowercased().hasPrefix("www-authenticate:") {
                challenges.append(line.dropFirst("www-authenticate:".count).trimmingCharacters(in: .whitespaces))
            } else if line.isEmpty {
                switch status {
                case 200: onEvent(.connected)
                case 401: return challenges
                case 403: throw StreamError.badLogin
                default: throw StreamError.refused(status ?? 0)
                }
                inHead = false
            }
        }
        return nil
    }

    private static func lines(from recorder: Recorder, request: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let queue = DispatchQueue(label: "dev.nigri.vision.motion")
            let connection = NWConnection(host: NWEndpoint.Host(recorder.host),
                                          port: NWEndpoint.Port(rawValue: UInt16(clamping: recorder.webPort)) ?? 80, using: .tcp)
            let watchdog = DispatchSource.makeTimerSource(queue: queue)
            watchdog.setEventHandler { continuation.finish(throwing: StreamError.stalled) }
            watchdog.schedule(deadline: .now() + silenceTimeout)
            continuation.onTermination = { _ in
                watchdog.cancel()
                connection.cancel()
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .waiting, .failed: continuation.finish(throwing: StreamError.unreachable)
                default: break
                }
            }

            func read(_ unread: Data) {
                connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 14) { data, _, isComplete, error in
                    watchdog.schedule(deadline: .now() + silenceTimeout)
                    var parts = (unread + (data ?? Data())).split(separator: 0x0A, omittingEmptySubsequences: false)
                    let rest = Data(parts.removeLast())
                    for part in parts {
                        continuation.yield(String(decoding: part, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                    if isComplete || error != nil || rest.count > 65536 {
                        continuation.finish(throwing: StreamError.closed)
                    } else {
                        read(rest)
                    }
                }
            }
            watchdog.resume()
            connection.start(queue: queue)
            connection.send(content: Data(request.utf8), completion: .contentProcessed { _ in })
            read(Data())
        }
    }
}
