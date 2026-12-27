import AppKit
import XCTest

extension XCTestCase {
    /// Tests don't run NSApplication's event loop, which is what reports windows as visible or hidden.
    @MainActor
    func pump(_ app: NSApplication, seconds: TimeInterval) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            while let event = app.nextEvent(matching: .any, until: nil, inMode: .default, dequeue: true) { app.sendEvent(event) }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Keeps a picture of the window when VISION_SHOTS is set to a folder.
    @MainActor
    func shoot(_ window: NSWindow, _ name: String) throws {
        guard let folder = ProcessInfo.processInfo.environment["VISION_SHOTS"] else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-o", "-l\(window.windowNumber)", "\(folder)/\(name).png"]
        try process.run()
        process.waitUntilExit()
    }
}
