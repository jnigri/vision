import AppKit
import SwiftUI

@main
struct VisionApp: App {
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
    }

    var body: some Scene {
        Window("Vision", id: AppMode.mainWindowID) { Text("Vision") }
    }
}

enum AppMode {
    static let mainWindowID = "main"
}
