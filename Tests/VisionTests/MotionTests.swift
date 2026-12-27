import Network
import XCTest
@testable import Vision

final class MotionTests: XCTestCase {
    func testEventLines() {
        XCTAssertEqual(MotionEvent(line: "Code=VideoMotion;action=Start;index=1;data={"), .started(camera: 2))
        XCTAssertEqual(MotionEvent(line: "Code=VideoMotion;action=Stop;index=0"), .stopped(camera: 1))
        for line in ["Heartbeat", "", "--myboundary", "Code=VideoLoss;action=Start;index=1", "Code=VideoMotion;action=Start"] {
            XCTAssertNil(MotionEvent(line: line), line)
        }
    }

    /// The recorder answers with a multipart stream that never ends, cut anywhere.
    func testReadsEventsFromAnEndlessAnswer() async throws {
        let queue = DispatchQueue(label: "event-server")
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        defer { listener.cancel() }
        func part(_ text: String) -> String { "--myboundary\r\nContent-Type: text/plain\r\nContent-Length:\(text.utf8.count)\r\n\r\n\(text)\r\n\r\n" }
        let chunks = [
            "HTTP/1.1 200 OK\r\nContent-Type: multipart/x-mixed-replace; boundary=myboundary\r\n\r\n" + part("Heartbeat"),
            String(part("Code=VideoMotion;action=Start;index=2;data={\n}\n").dropLast(30)),
            String(part("Code=VideoMotion;action=Start;index=2;data={\n}\n").suffix(30)) + part("Code=VideoMotion;action=Stop;index=2;data={\n}\n")
        ]
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { _, _, _, _ in
                for (i, chunk) in chunks.enumerated() {
                    queue.asyncAfter(deadline: .now() + Double(i) * 0.1) {
                        connection.send(content: Data(chunk.utf8), completion: .contentProcessed { _ in })
                    }
                }
            }
        }
        let port = await withCheckedContinuation { (continuation: CheckedContinuation<Int, Never>) in
            listener.stateUpdateHandler = { state in
                if case .ready = state { continuation.resume(returning: Int(listener.port?.rawValue ?? 0)) }
            }
            listener.start(queue: queue)
        }

        var events: [MotionEvent] = []
        for try await event in MotionListener.events(from: Recorder(host: "127.0.0.1", webPort: port, username: "u", password: "p")) {
            if event != .connected { events.append(event) }
            if events.count == 2 { break }
        }
        XCTAssertEqual(events, [.started(camera: 3), .stopped(camera: 3)])
    }

    @MainActor
    func testOnlyChosenCamerasAlertAndFlickerCountsOnce() async throws {
        let monitor = MotionMonitor(hold: .milliseconds(200))
        var alerts = 0
        monitor.onAlert = { alerts += 1 }
        // An incomplete recorder keeps the monitor offline.
        monitor.watch([2], on: Recorder())

        XCTAssertEqual(monitor.cameras, [2])
        XCTAssertFalse(monitor.isConnected)
        monitor.handle(.connected)
        XCTAssertTrue(monitor.isConnected)

        monitor.handle(.started(camera: 1))
        XCTAssertEqual(monitor.active, [])
        monitor.handle(.started(camera: 2))
        monitor.handle(.stopped(camera: 2))
        monitor.handle(.started(camera: 2))
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(monitor.active, [2], "still moving")
        XCTAssertEqual(alerts, 1)

        monitor.handle(.stopped(camera: 2))
        XCTAssertEqual(monitor.active, [2], "held for a moment")
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(monitor.active, [])
        monitor.handle(.started(camera: 2))
        XCTAssertEqual(alerts, 2)
    }

    @MainActor
    func testMissedMotionStaysUntilThatCameraIsLookedAt() async throws {
        let monitor = MotionMonitor(hold: .milliseconds(100))
        var alerts = 0
        monitor.onAlert = { alerts += 1 }
        monitor.watch([1, 2], on: Recorder())
        func move(_ camera: Int) {
            monitor.handle(.started(camera: camera))
            monitor.handle(.stopped(camera: camera))
        }

        move(2)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(monitor.active, [])
        XCTAssertEqual(monitor.alerting, [2], "nobody looked")
        move(2)
        XCTAssertEqual(alerts, 2, "new motion is a new alert even if the last one was missed")

        monitor.viewing(1, true)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(monitor.alerting, [2], "another camera was looked at")

        monitor.viewing(2, true)
        XCTAssertEqual(monitor.alerting, [2], "still shown for a moment")
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(monitor.alerting, [])

        move(2)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(monitor.alerting, [], "was on screen")

        monitor.viewing(2, false)
        move(2)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(monitor.alerting, [2])
    }
}
