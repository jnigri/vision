import XCTest
@testable import Vision

final class RecorderTests: XCTestCase {
    func testAddresses() {
        XCTAssertEqual(Recorder.parseAddress(" http://192.168.1.100/ ")?.host, "192.168.1.100")
        XCTAssertEqual(Recorder.parseAddress("recorder.local:8080")?.webPort, 8080)
        XCTAssertNil(Recorder.parseAddress("  "))
    }

    func testCameraNames() {
        XCTAssertEqual(Recorder.parseNames("table.ChannelTitle[1].Name=Door = back\r\ntable.ChannelTitle[0].Name=CAM 1\r\n"),
                       ["CAM 1", "Door = back"])
        XCTAssertEqual(Recorder.parseNames("Error"), [])
    }
}
