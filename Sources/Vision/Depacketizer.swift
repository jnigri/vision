import Foundation

enum VideoCodec: Equatable, Sendable {
    case h264, h265

    enum Kind: Equatable {
        case parameterSet(Int)
        case keyframe
        case frame
        case other
    }

    func kind(of nal: [UInt8]) -> Kind {
        guard let first = nal.first else { return .other }
        switch self {
        case .h264:
            switch first & 0x1F {
            case 7: return .parameterSet(0)
            case 8: return .parameterSet(1)
            case 5: return .keyframe
            case 1...4: return .frame
            default: return .other
            }
        case .h265:
            switch (first >> 1) & 0x3F {
            case 32: return .parameterSet(0)
            case 33: return .parameterSet(1)
            case 34: return .parameterSet(2)
            case 16...21: return .keyframe
            case 0...9: return .frame
            default: return .other
            }
        }
    }

    var parameterSetCount: Int { self == .h264 ? 2 : 3 }
}

/// One picture: its slices, plus the parameter sets needed to decode it.
struct AccessUnit: Equatable {
    var nals: [[UInt8]]
    var isKeyframe: Bool
    var parameterSets: [[UInt8]]
}

/// Rebuilds pictures from RTP packets (RFC 6184 for H.264, RFC 7798 for H.265).
/// After a lost packet it stays silent until the next keyframe rather than emit garbage.
struct Depacketizer {
    private let codec: VideoCodec
    private let payloadType: Int
    private var parameterSets: [Int: [UInt8]] = [:]
    private var slices: [[UInt8]] = []
    private var isKeyframe = false
    private var fragment: [UInt8]?
    private var timestamp: UInt32?
    private var sequence: UInt16?
    private var waitingForKeyframe = true

    init(codec: VideoCodec, payloadType: Int, parameterSets: [[UInt8]] = []) {
        self.codec = codec
        self.payloadType = payloadType
        parameterSets.forEach { add($0) }
    }

    /// Returns the pictures this packet completed: usually none or one.
    mutating func push(_ packet: [UInt8]) -> [AccessUnit] {
        guard packet.count > 12, packet[0] >> 6 == 2, Int(packet[1] & 0x7F) == payloadType else { return [] }

        var start = 12 + Int(packet[0] & 0x0F) * 4
        if packet[0] & 0x10 != 0 {
            guard packet.count >= start + 4 else { return [] }
            start += 4 + (Int(packet[start + 2]) << 8 | Int(packet[start + 3])) * 4
        }
        let padding = packet[0] & 0x20 != 0 ? Int(packet[packet.count - 1]) : 0
        let end = packet.count - padding
        guard start < end else { return [] }

        let number = UInt16(packet[2]) << 8 | UInt16(packet[3])
        let time = packet[4..<8].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        var units: [AccessUnit] = []

        if let sequence, number != sequence &+ 1 {
            slices = []
            fragment = nil
            isKeyframe = false
            waitingForKeyframe = true
        } else if let timestamp, time != timestamp, let unit = finish() {
            units.append(unit)
        }
        sequence = number
        timestamp = time

        read(packet[start..<end])
        if packet[1] & 0x80 != 0, let unit = finish() { units.append(unit) }
        return units
    }

    private mutating func read(_ payload: ArraySlice<UInt8>) {
        let first = payload.startIndex
        let headerSize = codec == .h264 ? 1 : 2
        guard payload.count > headerSize else { return }
        let type = codec == .h264 ? payload[first] & 0x1F : (payload[first] >> 1) & 0x3F

        switch (codec, type) {
        case (.h264, 24), (.h265, 48): // several units in one packet
            var i = first + (codec == .h264 ? 1 : 2)
            while i + 2 <= payload.endIndex {
                let size = Int(payload[i]) << 8 | Int(payload[i + 1])
                i += 2
                guard size > 0, i + size <= payload.endIndex else { return }
                add(Array(payload[i..<i + size]))
                i += size
            }
        case (.h264, 28), (.h265, 49): // one unit split over packets
            guard payload.count > headerSize + 1 else { return }
            let marks = payload[first + headerSize]
            if marks & 0x80 != 0 {
                fragment = codec == .h264
                    ? [payload[first] & 0xE0 | marks & 0x1F]
                    : [payload[first] & 0x81 | (marks & 0x3F) << 1, payload[first + 1]]
            }
            fragment?.append(contentsOf: payload[(first + headerSize + 1)...])
            if marks & 0x40 != 0, let whole = fragment {
                fragment = nil
                add(whole)
            }
        default:
            add(Array(payload))
        }
    }

    private mutating func add(_ nal: [UInt8]) {
        switch codec.kind(of: nal) {
        case .parameterSet(let slot): parameterSets[slot] = nal
        case .keyframe:
            isKeyframe = true
            slices.append(nal)
        case .frame: slices.append(nal)
        case .other: break
        }
    }

    private mutating func finish() -> AccessUnit? {
        defer {
            slices = []
            fragment = nil
            isKeyframe = false
        }
        guard !slices.isEmpty, parameterSets.count == codec.parameterSetCount else { return nil }
        if isKeyframe { waitingForKeyframe = false }
        guard !waitingForKeyframe else { return nil }
        return AccessUnit(nals: slices, isKeyframe: isKeyframe,
                          parameterSets: (0..<codec.parameterSetCount).compactMap { parameterSets[$0] })
    }
}
