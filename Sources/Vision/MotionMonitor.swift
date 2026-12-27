import Foundation
import Observation

/// Tracks which of the chosen cameras see motion.
@MainActor
@Observable
final class MotionMonitor {
    /// Cameras with motion now or a few seconds ago.
    private(set) var active: Set<Int> = []
    /// Cameras that saw motion while they weren't on screen, until they are looked at.
    private(set) var missed: Set<Int> = []
    /// Cameras to show in red.
    var alerting: Set<Int> { active.union(missed) }
    private(set) var problem: StreamError?
    /// The cameras being watched, whether or not the recorder can be reached.
    private(set) var cameras: Set<Int> = []
    /// True while the recorder is sending its events.
    private(set) var isConnected = false

    /// Called when a camera goes from quiet to motion.
    @ObservationIgnored var onAlert: () -> Void = {}

    private let hold: Duration
    @ObservationIgnored private var endings: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var acknowledgements: [Int: Task<Void, Never>] = [:]
    /// How many views show each camera: it can be in the window and in the menu bar panel.
    @ObservationIgnored private var viewers: [Int: Int] = [:]
    @ObservationIgnored private var listening: Task<Void, Never>?
    @ObservationIgnored private var activity: NSObjectProtocol?

    /// An alert lasts `hold` longer than the motion, so flickering detection counts as one alert.
    init(hold: Duration = .seconds(10)) {
        self.hold = hold
    }

    /// Replaces what is watched. Nothing connects to the recorder when no camera is chosen.
    func watch(_ cameras: Set<Int>, on recorder: Recorder) {
        listening?.cancel()
        listening = nil
        clear()
        problem = nil
        isConnected = false
        self.cameras = cameras
        missed.formIntersection(cameras)
        guard !cameras.isEmpty, recorder.isComplete else {
            if let activity { ProcessInfo.processInfo.endActivity(activity) }
            activity = nil
            return
        }
        // Without this, macOS slows the app down when it has no window. The Mac can still sleep.
        activity = activity ?? ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep, reason: "Listening for motion alerts")
        listening = Task { [weak self] in await Self.listen(recorder) { self?.handle($0) } failed: { self?.failed($0) } }
    }

    private static func listen(_ recorder: Recorder, event: (MotionEvent) -> Void,
                               failed: (StreamError) -> Void) async {
        var delay = 2.0
        while !Task.isCancelled {
            do {
                // Shares the login attempt of the streams, so a refused password isn't tried again here.
                _ = try await LoginGate.pass(recorder.source(channel: 1, quality: .low))
                for try await next in MotionListener.events(from: recorder) {
                    delay = 2
                    event(next)
                }
            } catch {
                if Task.isCancelled { return }
                let error = error as? StreamError ?? .closed
                failed(error)
                if error == .badLogin { return }
            }
            try? await Task.sleep(for: .seconds(delay))
            delay = min(delay * 2, 60)
        }
    }

    func handle(_ event: MotionEvent) {
        switch event {
        case .connected:
            problem = nil
            isConnected = true
        case .started(let camera):
            guard cameras.contains(camera) else { return }
            endings.removeValue(forKey: camera)?.cancel()
            if active.insert(camera).inserted { onAlert() }
            if !visibleCameras.contains(camera) {
                acknowledgements.removeValue(forKey: camera)?.cancel()
                missed.insert(camera)
            }
        case .stopped(let camera):
            guard active.contains(camera) else { return }
            endings.removeValue(forKey: camera)?.cancel()
            endings[camera] = Task { [weak self, hold] in
                try? await Task.sleep(for: hold)
                if !Task.isCancelled { self?.active.remove(camera) }
            }
        }
    }

    var visibleCameras: Set<Int> { Set(viewers.filter { $0.value > 0 }.keys) }

    /// Call when a camera appears on screen or leaves it.
    func viewing(_ camera: Int, _ isVisible: Bool) {
        viewers[camera, default: 0] += isVisible ? 1 : -1
        guard isVisible, missed.contains(camera), acknowledgements[camera] == nil else { return }
        // Stays red for a moment, to show which camera it was.
        acknowledgements[camera] = Task { [weak self, hold] in
            try? await Task.sleep(for: hold)
            guard !Task.isCancelled else { return }
            self?.missed.remove(camera)
            self?.acknowledgements[camera] = nil
        }
    }

    private func failed(_ error: StreamError) {
        // The end of an ongoing motion would be missed.
        clear()
        isConnected = false
        problem = error
    }

    private func clear() {
        endings.values.forEach { $0.cancel() }
        endings = [:]
        active = []
    }
}
