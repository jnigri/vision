import XCTest
@testable import Vision

final class DepacketizerTests: XCTestCase {
    private let sets264: [[UInt8]] = [[0x67, 1], [0x68, 1]]

    private func packet(_ sequence: UInt16, time: UInt8 = 1, marker: Bool = true, _ payload: [UInt8]) -> [UInt8] {
        [0x80, (marker ? 0x80 : 0) | 96, UInt8(sequence >> 8), UInt8(sequence & 0xFF), 0, 0, 0, time, 0, 0, 0, 0] + payload
    }

    func testFragmentsAcrossSequenceWrap() {
        var d = Depacketizer(codec: .h264, payloadType: 96, parameterSets: sets264)
        XCTAssertEqual(d.push(packet(65535, marker: false, [0x7C, 0x85, 10])), [])
        let units = d.push(packet(0, [0x7C, 0x45, 11]))
        XCTAssertEqual(units, [AccessUnit(nals: [[0x65, 10, 11]], isKeyframe: true, parameterSets: sets264)])
    }

    func testAggregatedParameterSets() {
        var d = Depacketizer(codec: .h264, payloadType: 96)
        let units = d.push(packet(1, [24, 0, 2, 0x67, 1, 0, 2, 0x68, 1, 0, 2, 0x65, 9]))
        XCTAssertEqual(units.first?.nals, [[0x65, 9]])
        XCTAssertEqual(units.first?.parameterSets, sets264)
    }

    func testLossWaitsForKeyframe() {
        var d = Depacketizer(codec: .h264, payloadType: 96, parameterSets: sets264)
        XCTAssertEqual(d.push(packet(1, time: 1, [0x65, 1])).count, 1)
        XCTAssertEqual(d.push(packet(2, time: 2, [0x41, 1])).count, 1)
        XCTAssertEqual(d.push(packet(4, time: 4, [0x41, 1])).count, 0)
        XCTAssertEqual(d.push(packet(5, time: 5, [0x41, 1])).count, 0)
        XCTAssertEqual(d.push(packet(6, time: 6, [0x65, 1])).count, 1)
    }

    func testH265Fragment() {
        let sets: [[UInt8]] = [[0x40, 1], [0x42, 1], [0x44, 1]]
        var d = Depacketizer(codec: .h265, payloadType: 96, parameterSets: sets)
        XCTAssertEqual(d.push(packet(1, marker: false, [0x62, 1, 0x93, 7])), [])
        XCTAssertEqual(d.push(packet(2, [0x62, 1, 0x53, 8])).first?.nals, [[0x26, 1, 7, 8]])
    }

    func testMalformedPacketsAreIgnored() {
        var d = Depacketizer(codec: .h265, payloadType: 96)
        for bytes in [[], [0x80], [UInt8](repeating: 0xFF, count: 13), packet(1, [0x62]), packet(2, [0x60, 1, 0xFF, 0xFF, 1])] {
            XCTAssertEqual(d.push(bytes), [])
        }
    }
}
