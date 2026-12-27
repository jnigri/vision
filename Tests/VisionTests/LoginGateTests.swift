import Network
import XCTest
@testable import Vision

final class LoginGateTests: XCTestCase {
    /// A recorder that refuses every login and counts the attempts.
    private final class RefusingRecorder: @unchecked Sendable {
        private let queue = DispatchQueue(label: "refusing-recorder")
        private let listener: NWListener
        private var logins = 0

        init() throws {
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            listener = try NWListener(using: parameters)
        }

        var attempts: Int { queue.sync { logins } }

        func start() async -> Int {
            await withCheckedContinuation { continuation in
                listener.stateUpdateHandler = { [listener] state in
                    if case .ready = state { continuation.resume(returning: Int(listener.port?.rawValue ?? 0)) }
                }
                listener.newConnectionHandler = { [self] connection in
                    connection.start(queue: queue)
                    answer(connection)
                }
                listener.start(queue: queue)
            }
        }

        func stop() { listener.cancel() }

        private func answer(_ connection: NWConnection) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [self] data, _, _, _ in
                guard let data else { return connection.cancel() }
                if String(decoding: data, as: UTF8.self).contains("Authorization:") { logins += 1 }
                let reply = "RTSP/1.0 401 Unauthorized\r\nWWW-Authenticate: Digest realm=\"r\", nonce=\"n\"\r\n\r\n"
                connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in })
                answer(connection)
            }
        }
    }

    @MainActor
    func testRefusedLoginIsTriedOnceForAllCameras() async throws {
        let server = try RefusingRecorder()
        defer { server.stop() }
        let port = await server.start()
        let recorder = Recorder(host: "127.0.0.1", streamPort: port, username: "user", password: "wrong")
        LoginGate.reset()

        await expectRefusals(recorder)
        XCTAssertEqual(server.attempts, 1)
        await expectRefusals(recorder)
        XCTAssertEqual(server.attempts, 1, "a refusal must be remembered")

        LoginGate.reset()
        await expectRefusals(recorder)
        XCTAssertEqual(server.attempts, 2)
    }

    @MainActor
    private func expectRefusals(_ recorder: Recorder) async {
        let tasks = (1...4).map { channel in
            Task { _ = try await LoginGate.pass(recorder.source(channel: channel, quality: .low)) }
        }
        for task in tasks {
            do {
                try await task.value
                XCTFail("signed in")
            } catch { XCTAssertEqual(error as? StreamError, .badLogin) }
        }
    }
}
