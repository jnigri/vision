import XCTest
@testable import Vision

final class GridLayoutTests: XCTestCase {
    func testGridLayout() {
        XCTAssertEqual(GridLayout.best(count: 4, in: CGSize(width: 960, height: 540)).columns, 2)
        XCTAssertEqual(GridLayout.best(count: 4, in: CGSize(width: 1600, height: 240)).columns, 4)
        XCTAssertEqual(GridLayout.best(count: 0, in: CGSize(width: 10, height: 10)).rows, 0)
    }
}
