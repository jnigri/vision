import SwiftUI
import XCTest
@testable import Vision

final class WindowButtonTests: XCTestCase {
    /// Like the menu bar panel: no title bar, but it takes the keyboard.
    private final class Panel: NSWindow {
        override var canBecomeKey: Bool { true }
    }

    /// The button in the menu bar panel brings the window back, even when it is minimized.
    @MainActor
    func testPanelButtonShowsTheWindow() async throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        // Nothing listens there: this test needs no cameras.
        let recorder = Recorder(host: "127.0.0.1", streamPort: 1, username: "u", password: "p")
        let state = AppState(recorder: recorder, cameraNames: ["CAM 1"])

        let panel = Panel(contentRect: NSRect(x: 60, y: 60, width: 640, height: 402),
                          styleMask: .borderless, backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: MainView(inPanel: true).environment(state))
        panel.makeKeyAndOrderFront(nil)
        let main = NSWindow(contentRect: NSRect(x: 760, y: 60, width: 300, height: 200),
                            styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        main.isReleasedWhenClosed = false
        main.identifier = NSUserInterfaceItemIdentifier(AppMode.mainWindowID)
        defer {
            panel.close()
            main.close()
        }
        await pump(app, seconds: 0.5)
        XCTAssertFalse(AppMode.isWindowOpen)
        try shoot(panel, "button-closed")

        main.makeKeyAndOrderFront(nil)
        await pump(app, seconds: 0.5)
        XCTAssertTrue(AppMode.isWindowOpen)
        try shoot(panel, "button-open")

        main.miniaturize(nil)
        await pump(app, seconds: 1.5)
        XCTAssertTrue(main.isMiniaturized)
        XCTAssertTrue(AppMode.isWindowOpen, "minimized is still open")

        // The middle of the window button in the header.
        click(NSPoint(x: panel.frame.width - 82, y: panel.frame.height - 19), in: panel)
        await pump(app, seconds: 1.5)
        XCTAssertFalse(main.isMiniaturized)
        XCTAssertTrue(main.isVisible)

        main.close()
        await pump(app, seconds: 0.3)
        XCTAssertFalse(AppMode.isWindowOpen)
    }

    @MainActor
    private func click(_ point: NSPoint, in window: NSWindow) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                NSApp.postEvent(event, atStart: false)
            }
        }
    }
}
