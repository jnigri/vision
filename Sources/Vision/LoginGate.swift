import Foundation

/// Lets every stream share a single login attempt. Recorders lock accounts after a few
/// failures, so a grid of cameras must not each try a password that is refused.
@MainActor
enum LoginGate {
    typealias Check = Task<Void, Error>

    private static var checks: [StreamSource: Check] = [:]

    /// Returns once the login is known to work. A refusal is remembered until `reset`.
    static func pass(_ source: StreamSource) async throws -> Check {
        let key = key(source)
        let check = checks[key] ?? Task.detached {
            do {
                try await RTSPClient(key).check()
            } catch StreamError.refused, StreamError.unsupported {
                // The login was accepted: only this camera has a problem.
            }
        }
        checks[key] = check
        do {
            try await check.value
            return check
        } catch {
            if error as? StreamError != .badLogin { expire(check, for: source) }
            throw error
        }
    }

    /// Call when a stream fails, so that reconnecting checks the login again, once for all streams.
    static func expire(_ check: Check, for source: StreamSource) {
        if checks[key(source)] == check { checks[key(source)] = nil }
    }

    /// Forgets refusals: the user asked to try again or changed the login.
    static func reset() { checks = [:] }

    /// The same for every camera of a recorder.
    private static func key(_ source: StreamSource) -> StreamSource {
        var key = source
        key.channel = 1
        key.quality = .low
        return key
    }
}
