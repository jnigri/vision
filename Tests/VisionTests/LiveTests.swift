import CoreMedia
import SwiftUI
import XCTest
@testable import Vision

/// Runs against a real recorder when VISION_HOST, VISION_USER and VISION_PASSWORD are set.
final class LiveTests: XCTestCase {
    private func recorder() throws -> Recorder {
        let env = ProcessInfo.processInfo.environment
        guard let host = env["VISION_HOST"], let user = env["VISION_USER"], let password = env["VISION_PASSWORD"]
        else { throw XCTSkip("no recorder configured") }
        return Recorder(host: host, username: user, password: password)
    }

    func testEveryCameraPlays() async throws {
        let recorder = try recorder()
        let names = await recorder.cameraNames()
        let count = try XCTUnwrap(names).count
        try await withThrowingTaskGroup(of: String.self) { group in
            for channel in 1...count {
                for quality in [StreamSource.Quality.low, .high] {
                    group.addTask {
                        let start = Date()
                        var first: TimeInterval?
                        var pictures = 0
                        var size = CMVideoDimensions()
                        let play = Task {
                            try await RTSPClient(recorder.source(channel: channel, quality: quality)).play { codec, unit in
                                pictures += 1
                                if first == nil {
                                    first = Date().timeIntervalSince(start)
                                    if let format = SampleSink.makeFormat(codec, unit.parameterSets) {
                                        size = CMVideoFormatDescriptionGetDimensions(format)
                                    }
                                }
                            }
                        }
                        try await Task.sleep(for: .seconds(4))
                        play.cancel()
                        _ = await play.result
                        XCTAssertGreaterThan(pictures, 10, "channel \(channel) \(quality)")
                        XCTAssertGreaterThan(size.width, 0)
                        return "channel \(channel) \(quality): \(size.width)x\(size.height), \(pictures) pictures, first after \(String(format: "%.2f", first ?? -1)) s"
                    }
                }
            }
            for try await line in group { print(line) }
        }
    }

    func testUnreachableHost() async throws {
        var recorder = try recorder()
        recorder.streamPort = 1
        do {
            try await RTSPClient(recorder.source(channel: 1, quality: .low)).check()
            XCTFail("connected")
        } catch { XCTAssertEqual(error as? StreamError, .unreachable) }
    }

    func testMotionSubscriptionIsAccepted() async throws {
        for try await event in MotionListener.events(from: try recorder()) {
            XCTAssertEqual(event, .connected)
            return
        }
        XCTFail("ended without an answer")
    }

    func testWrongPasswordIsReportedOnce() async throws {
        var recorder = try recorder()
        recorder.password = "wrong"
        do {
            try await RTSPClient(recorder.source(channel: 1, quality: .low)).check()
            XCTFail("signed in")
        } catch { XCTAssertEqual(error as? StreamError, .badLogin) }
    }

    /// Shows the real interface, and checks that hiding it stops every stream.
    /// Set VISION_SHOTS to a folder to keep pictures of the window.
    @MainActor
    func testInterfaceStreamsOnlyWhileVisible() async throws {
        let recorder = try recorder()
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: .darkAqua)
        let state = AppState(recorder: recorder, cameraNames: ["CAM 1", "CAM 2", "CAM 3", "CAM 4"])
        let window = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 968, height: 586),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.level = .floating
        window.contentView = NSHostingView(rootView: MainView().environment(state))
        app.finishLaunching()
        window.makeKeyAndOrderFront(nil)
        app.activate()
        defer { window.close() }

        // The recorder may need a moment to release the streams of the previous test.
        for _ in 0..<12 {
            await pump(app, seconds: 1)
            if playing(in: window.contentView) == 4 { break }
        }
        try shoot(window, "grid")
        XCTAssertEqual(playing(in: window.contentView), 4)
        XCTAssertEqual(state.motion.visibleCameras, [1, 2, 3, 4])

        press("2", 19, in: window)
        await pump(app, seconds: 2.5)
        try shoot(window, "single")
        XCTAssertEqual(playing(in: window.contentView), 1)
        XCTAssertEqual(state.motion.visibleCameras, [2])

        window.orderOut(nil)
        await pump(app, seconds: 4)
        XCTAssertEqual(playing(in: window.contentView), 0)
        XCTAssertEqual(state.motion.visibleCameras, [])

        window.makeKeyAndOrderFront(nil)
        await pump(app, seconds: 2)
        try shoot(window, "reopened")
        XCTAssertEqual(playing(in: window.contentView), 1)
    }

    /// Tests don't run NSApplication's event loop, which is what reports windows as visible or hidden.
    @MainActor
    private func pump(_ app: NSApplication, seconds: TimeInterval) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            while let event = app.nextEvent(matching: .any, until: nil, inMode: .default, dequeue: true) { app.sendEvent(event) }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    @MainActor
    private func press(_ characters: String, _ code: UInt16, in window: NSWindow) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil, characters: characters,
                                            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) {
                window.sendEvent(event)
            }
        }
    }

    @MainActor
    private func playing(in view: NSView?) -> Int {
        guard let view else { return 0 }
        return ((view as? StreamView)?.status == .playing ? 1 : 0) + view.subviews.reduce(0) { $0 + playing(in: $1) }
    }

    @MainActor
    private func shoot(_ window: NSWindow, _ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["VISION_SHOTS"] else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-o", "-l\(window.windowNumber)", "\(folder)/\(name).png"]
        try process.run()
        process.waitUntilExit()
    }
}
