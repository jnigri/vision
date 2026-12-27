import AppKit
import Observation
import SwiftUI

enum Settings {
    static let showInMenuBar = "showInMenuBar"
    static let highQualityGrid = "highQualityGrid"
    static let host = "host"
    static let webPort = "webPort"
    static let streamPort = "streamPort"
    static let username = "username"
    static let cameraNames = "cameraNames"
    static let alertCameras = "alertCameras"
    static let alertSound = "alertSound"
}

struct Camera: Identifiable, Equatable {
    let id: Int
    let name: String
}

@MainActor
@Observable
final class AppState {
    private(set) var recorder: Recorder
    private(set) var cameras: [Camera]
    /// Bumped to restart every stream.
    private(set) var generation = 0
    let motion = MotionMonitor()
    /// Cameras whose motion turns the icon red. None by default.
    var alertCameras: Set<Int> = [] {
        didSet {
            UserDefaults.standard.set(alertCameras.sorted(), forKey: Settings.alertCameras)
            watchMotion()
        }
    }

    init() {
        let defaults = UserDefaults.standard
        var recorder = Recorder()
        recorder.host = defaults.string(forKey: Settings.host) ?? ""
        recorder.webPort = defaults.object(forKey: Settings.webPort) as? Int ?? 80
        recorder.streamPort = defaults.object(forKey: Settings.streamPort) as? Int ?? 554
        recorder.username = defaults.string(forKey: Settings.username) ?? ""
        if !recorder.username.isEmpty { recorder.password = PasswordStore.read() ?? "" }
        self.recorder = recorder
        cameras = Self.cameras(defaults.stringArray(forKey: Settings.cameraNames) ?? [])
        alertCameras = Set(defaults.array(forKey: Settings.alertCameras) as? [Int] ?? [])
        motion.onAlert = {
            if UserDefaults.standard.bool(forKey: Settings.alertSound) { NSSound(named: "Glass")?.play() }
        }
        watchMotion()
    }

    /// For tests: a signed-in state that touches neither Keychain nor stored settings.
    init(recorder: Recorder, cameraNames: [String]) {
        self.recorder = recorder
        cameras = Self.cameras(cameraNames)
    }

    /// Tries the login once, and only keeps it if the recorder accepts it.
    /// `fallbackCount` is used when the recorder won't list its cameras.
    func connect(_ candidate: Recorder, fallbackCount: Int) async throws {
        try await RTSPClient(candidate.source(channel: 1, quality: .low)).check()
        let names = await candidate.cameraNames() ?? Array(repeating: "", count: fallbackCount)

        guard PasswordStore.save(candidate.password) else { throw KeychainError() }
        let defaults = UserDefaults.standard
        defaults.set(candidate.host, forKey: Settings.host)
        defaults.set(candidate.webPort, forKey: Settings.webPort)
        defaults.set(candidate.streamPort, forKey: Settings.streamPort)
        defaults.set(candidate.username, forKey: Settings.username)
        defaults.set(names, forKey: Settings.cameraNames)
        LoginGate.reset()
        recorder = candidate
        cameras = Self.cameras(names)
        generation += 1
        watchMotion()
    }

    func forget() {
        PasswordStore.remove()
        UserDefaults.standard.removeObject(forKey: Settings.username)
        UserDefaults.standard.removeObject(forKey: Settings.cameraNames)
        recorder.username = ""
        recorder.password = ""
        cameras = []
        watchMotion()
    }

    func reload() {
        LoginGate.reset()
        generation += 1
        watchMotion()
    }

    private func watchMotion() {
        motion.watch(alertCameras.intersection(cameras.map(\.id)), on: recorder)
    }

    private static func cameras(_ names: [String]) -> [Camera] {
        names.enumerated().map { Camera(id: $0 + 1, name: $1.isEmpty ? "Camera \($0 + 1)" : $1) }
    }
}

struct KeychainError: LocalizedError {
    var errorDescription: String? { "Can't save the password to Keychain" }
}
