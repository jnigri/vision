import Foundation
import Security

/// Where the recorder is and how to sign in.
struct Recorder: Equatable {
    static let maxCameras = 64

    var host = ""
    var webPort = 80
    var streamPort = 554
    var username = ""
    var password = ""

    var isComplete: Bool { !host.isEmpty && !username.isEmpty && !password.isEmpty }

    /// Accepts what people paste: "192.168.1.100", "http://192.168.1.100/", "recorder.local:8080".
    static func parseAddress(_ text: String) -> (host: String, webPort: Int)? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: text.contains("://") ? text : "http://" + text),
              let host = parts.host?.trimmingCharacters(in: CharacterSet(charactersIn: "[]")), !host.isEmpty
        else { return nil }
        return (host, parts.port ?? 80)
    }

    func source(channel: Int, quality: StreamSource.Quality) -> StreamSource {
        StreamSource(host: host, port: streamPort, username: username, password: password,
                     channel: channel, quality: quality)
    }

    /// Asks the recorder for its camera names. Nil when it won't say.
    func cameraNames() async -> [String]? {
        var url = URLComponents()
        url.scheme = "http"
        url.host = host.contains(":") ? "[\(host)]" : host
        url.port = webPort
        url.path = "/cgi-bin/configManager.cgi"
        url.queryItems = [.init(name: "action", value: "getConfig"), .init(name: "name", value: "ChannelTitle")]
        guard let url = url.url else { return nil }
        let login = Login(username: username, password: password)
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: URLRequest(url: url, timeoutInterval: 5), delegate: login),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let names = Self.parseNames(String(decoding: data, as: UTF8.self))
        return names.isEmpty ? nil : names
    }

    /// Reads lines like `table.ChannelTitle[0].Name=CAM 1`.
    static func parseNames(_ text: String) -> [String] {
        var names: [Int: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let match = line.wholeMatch(of: #/table\.ChannelTitle\[(\d+)\]\.Name=(.*)/#),
                  let index = Int(match.1), index < maxCameras else { continue }
            names[index] = match.2.trimmingCharacters(in: .whitespaces)
        }
        guard let last = names.keys.max() else { return [] }
        return (0...last).map { names[$0] ?? "" }
    }

    private final class Login: NSObject, URLSessionTaskDelegate {
        let credential: URLCredential

        init(username: String, password: String) {
            credential = URLCredential(user: username, password: password, persistence: .none)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        didReceive challenge: URLAuthenticationChallenge) async
            -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            challenge.previousFailureCount == 0 ? (.useCredential, credential) : (.cancelAuthenticationChallenge, nil)
        }
    }
}

/// The password is the only thing kept in Keychain.
enum PasswordStore {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "dev.nigri.vision",
        kSecAttrAccount as String: "recorder"
    ]

    static func read() -> String? {
        var request = query
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ password: String) -> Bool {
        let data = [kSecValueData as String: Data(password.utf8)]
        var result = SecItemUpdate(query as CFDictionary, data as CFDictionary)
        if result == errSecItemNotFound {
            let item = query.merging(data) { $1 }
                .merging([kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]) { $1 }
            result = SecItemAdd(item as CFDictionary, nil)
        }
        return result == errSecSuccess
    }

    static func remove() { SecItemDelete(query as CFDictionary) }
}
