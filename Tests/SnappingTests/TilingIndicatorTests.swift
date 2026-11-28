import CoreGraphics
import XCTest
@testable import Snapping

final class TilingIndicatorTests: XCTestCase {
    func testTheDotSitsInTheTopLeftCorner() {
        let frame = CGRect(x: 100, y: 200, width: 500, height: 400)
        let point = TilingIndicator.dotCenter(for: frame)
        XCTAssertEqual(point.x, 102)
        XCTAssertEqual(point.y, 202)
        XCTAssertTrue(frame.contains(point))
    }

    func testTheDotIsClearOfTheRoundedFrame() {
        // A 2 pt radius dot at 2 pt in sits in the empty corner and reaches
        // at most 4 pt from the frame's edges: clear of the corner arc.
        let frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        let point = TilingIndicator.dotCenter(for: frame)
        XCTAssertLessThanOrEqual(point.x + TilingIndicator.dotRadius, 4)
        XCTAssertLessThanOrEqual(point.y + TilingIndicator.dotRadius, 4)
    }
}
