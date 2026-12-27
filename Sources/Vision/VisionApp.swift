import AppKit
import SwiftUI

@main
struct VisionApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @AppStorage(Settings.showInMenuBar) private var showInMenuBar = false
    @State private var state: AppState

    init() {
        // Used by scripts/build-app.sh: `Vision --render-icon <out.iconset>`.
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--render-icon"), i + 1 < args.count {
            do {
                try AppIcon.renderIconSet(to: URL(fileURLWithPath: args[i + 1]))
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("\(error)\n".utf8))
                exit(1)
            }
        }
        _state = State(initialValue: AppState())
    }

    var body: some Scene {
        Window("Vision", id: AppMode.mainWindowID) {
            MainView()
                .environment(state)
                .frame(minWidth: 480, minHeight: 320)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 968, height: 586)
        .defaultLaunchBehavior(showInMenuBar ? .suppressed : .presented)

        MenuBarExtra(isInserted: $showInMenuBar) {
            MainView(inPanel: true)
                .environment(state)
                .frame(width: 640, height: 402)
        } label: {
            MenuBarLabel(hasMotion: !state.motion.alerting.isEmpty)
        }
        .menuBarExtraStyle(.window)
        // In window mode the Dock icon gets a red badge instead.
        .onChange(of: state.motion.alerting.isEmpty) { _, isQuiet in
            NSApp.dockTile.badgeLabel = isQuiet ? nil : "!"
        }
    }
}

private struct MenuBarLabel: View {
    let hasMotion: Bool

    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(nsImage: hasMotion ? Self.alertIcon : Self.icon)
            .accessibilityLabel(hasMotion ? "Vision, motion" : "Vision")
            .onAppear { AppMode.openWindow = openWindow }
    }

    private static let icon = NSImage(systemSymbolName: "video.fill", accessibilityDescription: nil) ?? NSImage()

    /// The menu bar draws template images in its own color, so the red one must not be a template.
    private static let alertIcon: NSImage = {
        let red = NSImage.SymbolConfiguration(paletteColors: [.systemRed])
        let image = icon.withSymbolConfiguration(red) ?? icon
        image.isTemplate = false
        return image
    }()
}

@MainActor
enum AppMode {
    static let mainWindowID = "main"

    /// Captured from the menu bar icon so the window can be reopened from app-level code.
    static var openWindow: OpenWindowAction?

    /// Menu bar mode hides the Dock icon; window mode shows it.
    static func applyActivationPolicy(menuBar: Bool) {
        NSApp.setActivationPolicy(menuBar ? .accessory : .regular)
    }

    /// Driven by the stored setting (see AppDelegate), not by the toggle's view:
    /// the toggle lives inside the very window or panel this closes.
    static func switchTo(menuBar: Bool) {
        applyActivationPolicy(menuBar: menuBar)
        if menuBar {
            mainWindow?.close()
        } else {
            showWindow()
        }
    }

    static func showWindow() {
        if let window = mainWindow {
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow?(id: mainWindowID)
        }
        NSApp.activate()
    }

    /// Open, even if minimized or behind other windows.
    static var isWindowOpen: Bool {
        guard let window = mainWindow else { return false }
        return window.isVisible || window.isMiniaturized
    }

    private static var mainWindow: NSWindow? {
        NSApp.windows.first { window in
            guard let id = window.identifier?.rawValue else { return false }
            return id == mainWindowID || id.hasPrefix(mainWindowID + "-")
        }
    }
}

extension UserDefaults {
    /// KVO-observable mirror of the showInMenuBar key (name must match the key).
    @objc dynamic var showInMenuBar: Bool { bool(forKey: Settings.showInMenuBar) }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var menuBarObservation: NSKeyValueObservation?

    func applicationWillFinishLaunching(_ notification: Notification) {
        AppMode.applyActivationPolicy(menuBar: UserDefaults.standard.showInMenuBar)
        NSApp.appearance = NSAppearance(named: .darkAqua)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        menuBarObservation = UserDefaults.standard.observe(\.showInMenuBar, options: [.old, .new]) { _, change in
            guard let menuBar = change.newValue, menuBar != change.oldValue else { return }
            // Next run loop turn: let SwiftUI finish updating the toggle and scenes first.
            DispatchQueue.main.async { AppMode.switchTo(menuBar: menuBar) }
        }
    }

    /// Opening Vision again from Spotlight or Finder. In menu bar mode nothing else would
    /// happen, and the app would look dead.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard UserDefaults.standard.showInMenuBar else { return true }
        AppMode.showWindow()
        return false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
