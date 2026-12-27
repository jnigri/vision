import SwiftUI

struct SettingsView: View {
    let onDone: () -> Void

    @Environment(AppState.self) private var state
    @AppStorage(Settings.showInMenuBar) private var showInMenuBar = false
    @AppStorage(Settings.highQualityGrid) private var highQualityGrid = false
    @AppStorage(Settings.alertSound) private var alertSound = false
    @State private var address = ""
    @State private var streamPort = 554
    @State private var username = ""
    @State private var password = ""
    @State private var cameraCount = 4
    @State private var connecting = false
    @State private var problem: String?

    var body: some View {
        Form {
            Section {
                TextField("Address", text: $address, prompt: Text("192.168.1.100"))
                TextField("Username", text: $username)
                SecureField("Password", text: $password)
                TextField("Stream port", value: $streamPort, format: .number.grouping(.never))
                Stepper("Cameras: \(cameraCount)", value: $cameraCount, in: 1...Recorder.maxCameras)
                    .help("Only used if the recorder doesn't list its cameras.")
                HStack {
                    if let problem {
                        Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    Spacer()
                    if connecting { ProgressView().controlSize(.small) }
                    if state.recorder.isComplete {
                        Button("Sign Out") {
                            state.forget()
                            load()
                        }
                    }
                    Button("Connect", action: connect)
                        .buttonStyle(.borderedProminent)
                        .disabled(candidate?.isComplete != true)
                }
                .disabled(connecting)
            } header: {
                Text("Recorder")
            } footer: {
                Text("The password is stored in your Mac's Keychain.").foregroundStyle(.secondary)
            }

            if state.recorder.isComplete {
                Section {
                    ForEach(state.cameras) { camera in
                        Toggle(camera.name, isOn: alert(for: camera.id))
                    }
                    Toggle("Play a sound", isOn: $alertSound)
                        .disabled(state.alertCameras.isEmpty)
                    if let problem = state.motion.problem {
                        Label(problem.localizedDescription, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text("Motion alerts")
                } footer: {
                    Text("Vision's icon turns red when a chosen camera sees motion, until you look at that camera. Uses the motion detection set up on the recorder.")
                        .foregroundStyle(.secondary)
                }
            }

            Section("Display") {
                Toggle(isOn: $showInMenuBar) {
                    Text("Show in menu bar")
                    Text("Vision lives next to the clock and hides its Dock icon.")
                }
                Toggle(isOn: $highQualityGrid) {
                    Text("Full quality in the grid")
                    Text("Uses more network. A camera opened on its own is always in full quality.")
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .onAppear(perform: load)
    }

    private func alert(for camera: Int) -> Binding<Bool> {
        Binding {
            state.alertCameras.contains(camera)
        } set: { isOn in
            if isOn { state.alertCameras.insert(camera) } else { state.alertCameras.remove(camera) }
        }
    }

    private var candidate: Recorder? {
        guard let (host, webPort) = Recorder.parseAddress(address), (1...65535).contains(streamPort) else { return nil }
        return Recorder(host: host, webPort: webPort, streamPort: streamPort, username: username, password: password)
    }

    private func load() {
        let recorder = state.recorder
        address = recorder.webPort == 80 ? recorder.host : "\(recorder.host):\(recorder.webPort)"
        streamPort = recorder.streamPort
        username = recorder.username
        password = recorder.password
        if !state.cameras.isEmpty { cameraCount = state.cameras.count }
    }

    private func connect() {
        guard let candidate else { return }
        connecting = true
        problem = nil
        Task {
            do {
                try await state.connect(candidate, fallbackCount: cameraCount)
                onDone()
            } catch {
                problem = error.localizedDescription
            }
            connecting = false
        }
    }
}
