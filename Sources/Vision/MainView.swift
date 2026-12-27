import SwiftUI

/// Everything shown in the window and in the menu bar panel.
struct MainView: View {
    var inPanel = false

    @Environment(AppState.self) private var state
    @AppStorage(Settings.highQualityGrid) private var highQualityGrid = false
    @State private var selected: Int?
    @State private var showSettings = false
    @State private var isWindowOpen = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            if showSettings || !state.recorder.isComplete {
                SettingsView { showSettings = false }
            } else {
                cameras
            }
        }
        .background(Color(white: 0.07))
        .ignoresSafeArea()
        .onExitCommand { back() }
        .onReceive(Self.windowChanges) { _ in isWindowOpen = AppMode.isWindowOpen }
    }

    /// Any window appearing or going away, including the panel itself each time it opens.
    private static let windowChanges = NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)
        .merge(with: NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification))
        .merge(with: NotificationCenter.default.publisher(for: NSWindow.willCloseNotification))
        // Next run loop turn: a closing window still counts as visible during the notification.
        .receive(on: DispatchQueue.main)

    private var header: some View {
        HStack(spacing: 14) {
            if showSettings && state.recorder.isComplete || selected != nil && !showSettings {
                button("chevron.left", "Back") { back() }
            }
            Text(title).font(.headline)
            Spacer()
            if state.recorder.isComplete, !showSettings {
                button("arrow.clockwise", "Reconnect") { state.reload() }
                if inPanel {
                    button("macwindow", isWindowOpen ? "Show the window" : "Open in a window", isOn: isWindowOpen) {
                        AppMode.showWindow()
                    }
                }
                button("gearshape", "Settings") { showSettings = true }
                    .keyboardShortcut(",", modifiers: .command)
            }
            if inPanel {
                button("power", "Quit Vision") { NSApp.terminate(nil) }
            }
        }
        // Leaves room for the window's close, minimize and zoom buttons.
        .padding(.leading, inPanel ? 14 : 84)
        .padding(.trailing, 14)
        .frame(height: 38)
    }

    private var title: String {
        if showSettings || !state.recorder.isComplete { return "Settings" }
        return selectedCamera?.name ?? "Cameras"
    }

    private var selectedCamera: Camera? { state.cameras.first { $0.id == selected } }

    private var cameras: some View {
        GeometryReader { area in
            if let camera = selectedCamera {
                tile(camera, quality: .high)
                    .onTapGesture { selected = nil }
            } else {
                grid(in: area.size)
            }
        }
        .padding([.horizontal, .bottom], 4)
        .id(state.generation)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(.leftArrow) { step(-1) }
        .onKeyPress(.rightArrow) { step(1) }
        .onKeyPress(characters: .decimalDigits) { press in
            guard let number = Int(press.characters), state.cameras.contains(where: { $0.id == number }) else { return .ignored }
            selected = number
            return .handled
        }
    }

    private func grid(in size: CGSize) -> some View {
        let layout = GridLayout.best(count: state.cameras.count, in: size)
        return VStack(spacing: GridLayout.spacing) {
            ForEach(0..<layout.rows, id: \.self) { row in
                HStack(spacing: GridLayout.spacing) {
                    ForEach(state.cameras.dropFirst(row * layout.columns).prefix(layout.columns)) { camera in
                        tile(camera, quality: highQualityGrid ? .high : .low)
                            .frame(width: layout.tile.width, height: layout.tile.height)
                            .onTapGesture { selected = camera.id }
                    }
                }
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func tile(_ camera: Camera, quality: StreamSource.Quality) -> some View {
        CameraTile(source: state.recorder.source(channel: camera.id, quality: quality), name: camera.name,
                   hasMotion: state.motion.alerting.contains(camera.id),
                   alerts: !state.motion.cameras.contains(camera.id) ? .off : state.motion.isConnected ? .on : .disconnected,
                   onVisible: { state.motion.viewing(camera.id, $0) })
            .id("\(camera.id)-\(quality.rawValue)")
    }

    private func button(_ symbol: String, _ help: String, isOn: Bool = false, action: @escaping () -> Void) -> some View {
        Button(help, systemImage: symbol, action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .fontWeight(isOn ? .bold : nil)
            .foregroundStyle(isOn ? .primary : .secondary)
            .help(help)
    }

    private func back() {
        if showSettings { showSettings = false } else { selected = nil }
    }

    private func step(_ offset: Int) -> KeyPress.Result {
        guard let selected, let index = state.cameras.firstIndex(where: { $0.id == selected }) else { return .ignored }
        let count = state.cameras.count
        self.selected = state.cameras[(index + offset + count) % count].id
        return .handled
    }
}

/// Columns and widescreen tile size that fill an area best.
struct GridLayout: Equatable {
    static let spacing: CGFloat = 4

    var columns = 1
    var rows = 0
    var tile = CGSize.zero

    static func best(count: Int, in size: CGSize) -> GridLayout {
        var best = GridLayout()
        guard count > 0 else { return best }
        for columns in 1...count {
            let rows = (count + columns - 1) / columns
            let width = (size.width - spacing * CGFloat(columns - 1)) / CGFloat(columns)
            let height = (size.height - spacing * CGFloat(rows - 1)) / CGFloat(rows)
            let fitted = max(0, min(width, height * 16 / 9))
            if fitted > best.tile.width {
                best = GridLayout(columns: columns, rows: rows, tile: CGSize(width: fitted, height: fitted * 9 / 16))
            }
        }
        return best
    }
}

struct CameraTile: View {
    enum Alerts {
        case off, on, disconnected
    }

    let source: StreamSource
    let name: String
    let hasMotion: Bool
    let alerts: Alerts
    let onVisible: (Bool) -> Void

    @State private var status = StreamStatus.connecting

    var body: some View {
        ZStack {
            Color.black
            VideoView(source: source, status: $status, onVisible: onVisible)
            switch status {
            case .playing: EmptyView()
            case .connecting: ProgressView().controlSize(.small)
            case .failed(let error):
                VStack(spacing: 6) {
                    Image(systemName: "video.slash")
                    Text(error.localizedDescription)
                    if error == .unreachable {
                        Text("Check that Vision is allowed in System Settings → Privacy & Security → Local Network.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.center)
                .padding(8)
                .background(.black.opacity(0.7), in: .rect(cornerRadius: 6))
                .padding(8)
            }
        }
        // Top left: recorders usually burn the time in at the top right and the name at the bottom left.
        .overlay(alignment: .topLeading) {
            HStack(spacing: 4) {
                Text(name)
                switch alerts {
                case .off: EmptyView()
                case .on: Image(systemName: "bell.fill").imageScale(.small).foregroundStyle(hasMotion ? .white : .green)
                case .disconnected: Image(systemName: "bell.slash.fill").imageScale(.small).foregroundStyle(.orange)
                }
            }
            .help(alertsDescription ?? "")
            .font(.caption.weight(.medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(hasMotion ? AnyShapeStyle(.red) : AnyShapeStyle(.black.opacity(0.55)), in: .capsule)
            .padding(7)
        }
        .clipShape(.rect(cornerRadius: 6))
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityLabel([name, hasMotion ? "motion" : nil, alertsDescription].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
    }

    private var alertsDescription: String? {
        switch alerts {
        case .off: nil
        case .on: "Motion alerts on"
        case .disconnected: "Motion alerts not connected"
        }
    }
}
