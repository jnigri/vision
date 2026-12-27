import CryptoKit
import Foundation

/// One stream on a Dahua recorder.
struct StreamSource: Hashable, Sendable {
    enum Quality: Int, Sendable {
        case high = 0, low = 1
    }

    var host: String
    var port: Int
    var username: String
    var password: String
    var channel: Int
    var quality: Quality

    /// Credentials stay out of the URL: they are only ever sent as an authentication header.
    var url: String {
        let host = host.contains(":") ? "[\(host)]" : host
        return "rtsp://\(host):\(port)/cam/realmonitor?channel=\(channel)&subtype=\(quality.rawValue)"
    }
}

enum StreamError: LocalizedError, Equatable {
    case badLogin
    case unreachable
    case stalled
    case closed
    case unsupported
    case refused(Int)

    var errorDescription: String? {
        switch self {
        case .badLogin: "Wrong username or password"
        case .unreachable: "Can't reach the recorder"
        case .stalled: "No picture from the recorder"
        case .closed: "The recorder closed the connection"
        case .unsupported: "Unsupported video format"
        case .refused(453), .refused(503): "The recorder is busy: too many streams open"
        case .refused(let code): "The recorder refused the stream (\(code))"
        }
    }
}

struct RTSPResponse: Equatable {
    var status: Int
    /// Lowercased names. Repeated headers keep every value.
    var headers: [String: [String]]
    var body: String

    func header(_ name: String) -> String? { headers[name.lowercased()]?.first }

    /// Parses the status line and headers, without the blank line that ends them.
    init?(head: String, body: String = "") {
        var lines = head.components(separatedBy: "\r\n")
        let parts = lines.removeFirst().split(separator: " ")
        guard parts.count >= 2, parts[0].hasPrefix("RTSP/"), let status = Int(parts[1]) else { return nil }
        self.status = status
        self.body = body
        headers = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[line[..<colon].lowercased(), default: []].append(value)
        }
    }
}

/// Answers a WWW-Authenticate challenge (RFC 2617 Digest with MD5, or Basic).
struct Authenticator: Equatable {
    private enum Scheme: Equatable {
        case basic
        case digest(realm: String, nonce: String, opaque: String?, qop: Bool)
    }

    private let scheme: Scheme

    init?(challenges: [String]) {
        if let digest = challenges.first(where: { $0.lowercased().hasPrefix("digest") }),
           let realm = Self.field("realm", in: digest),
           let nonce = Self.field("nonce", in: digest) {
            let qop = Self.field("qop", in: digest)?.split(separator: ",")
                .contains { $0.trimmingCharacters(in: .whitespaces) == "auth" } ?? false
            scheme = .digest(realm: realm, nonce: nonce, opaque: Self.field("opaque", in: digest), qop: qop)
        } else if challenges.contains(where: { $0.lowercased().hasPrefix("basic") }) {
            scheme = .basic
        } else {
            return nil
        }
    }

    func header(method: String, uri: String, username: String, password: String,
                cnonce: String = UUID().uuidString) -> String {
        switch scheme {
        case .basic:
            return "Basic " + Data("\(username):\(password)".utf8).base64EncodedString()
        case .digest(let realm, let nonce, let opaque, let qop):
            let ha1 = Self.md5("\(username):\(realm):\(password)")
            let ha2 = Self.md5("\(method):\(uri)")
            var header = "Digest username=\"\(username)\", realm=\"\(realm)\", nonce=\"\(nonce)\", uri=\"\(uri)\""
            if qop {
                let response = Self.md5("\(ha1):\(nonce):00000001:\(cnonce):auth:\(ha2)")
                header += ", qop=auth, nc=00000001, cnonce=\"\(cnonce)\", response=\"\(response)\""
            } else {
                header += ", response=\"\(Self.md5("\(ha1):\(nonce):\(ha2)"))\""
            }
            if let opaque { header += ", opaque=\"\(opaque)\"" }
            return header
        }
    }

    private static func field(_ name: String, in challenge: String) -> String? {
        guard let match = challenge.range(of: "\\b\(name)=(\"[^\"]*\"|[^,\\s]+)",
                                          options: [.regularExpression, .caseInsensitive]) else { return nil }
        return challenge[match].dropFirst(name.count + 1).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
    }

    private static func md5(_ text: String) -> String {
        Insecure.MD5.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// The video track of a session description.
struct VideoTrack: Equatable {
    var codec: VideoCodec
    var payloadType: Int
    var control: String
    /// Parameter sets announced up front, so decoding can start on the first keyframe.
    var parameterSets: [[UInt8]]

    init?(sdp: String) {
        var inVideo = false
        var codec: VideoCodec?
        var payloadType: Int?
        var control: String?
        var sets: [[UInt8]] = []

        for line in sdp.split(whereSeparator: \.isNewline).map(String.init) {
            if line.hasPrefix("m=") {
                if payloadType != nil { break }
                inVideo = line.hasPrefix("m=video")
                if inVideo { payloadType = line.split(separator: " ").dropFirst(3).first.flatMap { Int($0) } }
            } else if inVideo, line.hasPrefix("a=control:") {
                control = String(line.dropFirst("a=control:".count))
            } else if inVideo, line.hasPrefix("a=rtpmap:") {
                let encoding = line.split(separator: " ").last?.split(separator: "/").first?.uppercased()
                codec = encoding == "H264" ? .h264 : encoding == "H265" ? .h265 : nil
            } else if inVideo, line.hasPrefix("a=fmtp:") {
                let fields = line.drop { $0 != " " }.split(separator: ";")
                for field in fields {
                    let pair = field.split(separator: "=", maxSplits: 1)
                    guard pair.count == 2,
                          pair[0].trimmingCharacters(in: .whitespaces).hasPrefix("sprop-") else { continue }
                    for value in pair[1].split(separator: ",") {
                        if let data = Data(base64Encoded: value.trimmingCharacters(in: .whitespaces)) {
                            sets.append([UInt8](data))
                        }
                    }
                }
            }
        }
        guard let codec, let payloadType, let control else { return nil }
        self.codec = codec
        self.payloadType = payloadType
        self.control = control
        parameterSets = sets
    }

    func controlURL(base: String) -> String {
        if control.lowercased().hasPrefix("rtsp://") { return control }
        if control == "*" { return base }
        return base.hasSuffix("/") ? base + control : base + "/" + control
    }
}
