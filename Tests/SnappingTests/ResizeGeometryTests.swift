import CoreGraphics
import XCTest
@testable import Snapping

final class ClampedDeltaTests: XCTestCase {
    private let work = CGRect(x: 8, y: 33, width: 1424, height: 859)
    private let minSize = CGSize(width: 200, height: 120)

    private func clamp(_ edge: DragProcessor.Edge, _ a: CGRect, _ neighbors: [CGRect], _ raw: CGFloat) -> CGFloat {
        ResizeGeometry.clampedDelta(edge: edge, primary: a, neighbors: neighbors, work: work, minSize: minSize, raw: raw)
    }

    func testSharedVerticalSeam() {
        let a = CGRect(x: 8, y: 33, width: 708, height: 859)
        let b = CGRect(x: 724, y: 33, width: 708, height: 859)
        XCTAssertEqual(clamp(.right, a, [b], 100), 100)
        XCTAssertEqual(clamp(.right, a, [b], 900), 508)     // b stops at its minimum width
        XCTAssertEqual(clamp(.right, a, [b], -900), -508)   // a stops at its minimum width
        XCTAssertEqual(clamp(.left, b, [a], -900), -508)
        XCTAssertEqual(clamp(.left, b, [a], 900), 508)
    }

    func testSharedHorizontalSeam() {
        let top = CGRect(x: 8, y: 33, width: 708, height: 425.5)
        let bottom = CGRect(x: 8, y: 466.5, width: 708, height: 425.5)
        XCTAssertEqual(clamp(.bottom, top, [bottom], 1000), 305.5)
        XCTAssertEqual(clamp(.bottom, top, [bottom], -1000), -305.5)
        XCTAssertEqual(clamp(.top, bottom, [top], -1000), -305.5)
        XCTAssertEqual(clamp(.top, bottom, [top], 1000), 305.5)
    }

    func testFreeEdgeStopsAtTheWorkArea() {
        let a = CGRect(x: 8, y: 33, width: 708, height: 425.5)
        XCTAssertEqual(clamp(.right, a, [], 5000), 716)
        XCTAssertEqual(clamp(.bottom, a, [], 5000), 433.5)
        XCTAssertEqual(clamp(.left, a, [], -50), 0)
        XCTAssertEqual(clamp(.top, a, [], -50), 0)
    }

    /// Tiles narrower than the minimum come from repeated splits. Touching
    /// their edge must not make them jump.
    func testTilesBelowTheMinimumDoNotJump() {
        let a = CGRect(x: 8, y: 33, width: 111.667, height: 859)
        let b = CGRect(x: 127.667, y: 33, width: 111.667, height: 859)
        XCTAssertEqual(clamp(.right, a, [b], 1), 0)
        XCTAssertEqual(clamp(.right, a, [b], -1), 0)
        XCTAssertEqual(clamp(.left, b, [a], 1), 0)
        // Beside a large neighbour the small tile can grow but not shrink.
        let wide = CGRect(x: 127.667, y: 33, width: 600, height: 859)
        XCTAssertEqual(clamp(.right, a, [wide], 50), 50)
        XCTAssertEqual(clamp(.right, a, [wide], -50), 0)
        XCTAssertEqual(clamp(.right, a, [wide], 1000), 400)
    }

    func testCenteredLength() {
        // Inside both bounds.
        XCTAssertEqual(ResizeGeometry.centeredLength(proposed: 500, start: 400, minimum: 200, limit: 800), 500)
        XCTAssertEqual(ResizeGeometry.centeredLength(proposed: 100, start: 400, minimum: 200, limit: 800), 200)
        XCTAssertEqual(ResizeGeometry.centeredLength(proposed: 900, start: 400, minimum: 200, limit: 800), 800)
        // Already larger than the room around its center: it keeps its size and can shrink.
        XCTAssertEqual(ResizeGeometry.centeredLength(proposed: 1160, start: 1152, minimum: 200, limit: 900), 1152)
        XCTAssertEqual(ResizeGeometry.centeredLength(proposed: 1000, start: 1152, minimum: 200, limit: 900), 1000)
        XCTAssertEqual(ResizeGeometry.centeredLength(proposed: 700, start: 600, minimum: 200, limit: -40), 600)
        // Already smaller than the minimum: it is not forced up to it.
        XCTAssertEqual(ResizeGeometry.centeredLength(proposed: 140, start: 150, minimum: 200, limit: 800), 150)
        XCTAssertEqual(ResizeGeometry.centeredLength(proposed: 260, start: 150, minimum: 200, limit: 800), 260)
    }
}
