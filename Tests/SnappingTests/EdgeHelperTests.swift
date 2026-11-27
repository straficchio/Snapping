import CoreGraphics
import XCTest
@testable import Snapping

final class EdgeHelperTests: XCTestCase {
    private let frame = CGRect(x: 100, y: 200, width: 400, height: 300)

    func testEdgeHits() {
        func hits(_ x: CGFloat, _ y: CGFloat, band: CGFloat = 5) -> [Edge] {
            ResizeGeometry.edgeHits(in: frame, at: CGPoint(x: x, y: y), band: band)
        }
        XCTAssertEqual(hits(300, 350), [])
        XCTAssertEqual(hits(102, 350), [.left])
        XCTAssertEqual(hits(498, 350), [.right])
        XCTAssertEqual(hits(300, 203), [.top])
        XCTAssertEqual(hits(300, 497), [.bottom])
        // A corner gives both, horizontal first.
        XCTAssertEqual(hits(101, 201), [.left, .top])
        XCTAssertEqual(hits(499, 499), [.right, .bottom])
        // The band reaches outside the frame and includes its limit.
        XCTAssertEqual(hits(96, 350), [.left])
        XCTAssertEqual(hits(95, 350), [.left])
        XCTAssertEqual(hits(94.9, 350), [])
        XCTAssertEqual(hits(105, 350), [.left])
        XCTAssertEqual(hits(105.1, 350), [])
        // Beyond the end of an edge nothing is hit.
        XCTAssertEqual(hits(102, 190), [])
        XCTAssertEqual(hits(300, 203, band: 2), [])
    }

    func testEdgeDistanceAndCoordinate() {
        let p = CGPoint(x: 130, y: 260)
        XCTAssertEqual(ResizeGeometry.edgeDistance(frame, edge: .left, p: p), 30)
        XCTAssertEqual(ResizeGeometry.edgeDistance(frame, edge: .right, p: p), 370)
        XCTAssertEqual(ResizeGeometry.edgeDistance(frame, edge: .top, p: p), 60)
        XCTAssertEqual(ResizeGeometry.edgeDistance(frame, edge: .bottom, p: p), 240)
        XCTAssertEqual(ResizeGeometry.coordinate(frame, .left), 100)
        XCTAssertEqual(ResizeGeometry.coordinate(frame, .right), 500)
        XCTAssertEqual(ResizeGeometry.coordinate(frame, .top), 200)
        XCTAssertEqual(ResizeGeometry.coordinate(frame, .bottom), 500)
    }

    func testCursorOnEmptySideIsStrict() {
        XCTAssertTrue(ResizeGeometry.isCursorOnEmptySide(.right, of: frame, at: CGPoint(x: 501, y: 0)))
        XCTAssertFalse(ResizeGeometry.isCursorOnEmptySide(.right, of: frame, at: CGPoint(x: 500, y: 0)))
        XCTAssertTrue(ResizeGeometry.isCursorOnEmptySide(.left, of: frame, at: CGPoint(x: 99, y: 0)))
        XCTAssertTrue(ResizeGeometry.isCursorOnEmptySide(.top, of: frame, at: CGPoint(x: 0, y: 199)))
        XCTAssertTrue(ResizeGeometry.isCursorOnEmptySide(.bottom, of: frame, at: CGPoint(x: 0, y: 501)))
        XCTAssertFalse(ResizeGeometry.isCursorOnEmptySide(.bottom, of: frame, at: CGPoint(x: 0, y: 300)))
    }

    /// The pressed window's dragged edge moves; a neighbour's facing edge moves with it.
    func testAdjustedFrame() {
        func adjust(_ edge: Edge, _ delta: CGFloat, primary: Bool) -> CGRect {
            ResizeGeometry.adjustedFrame(frame, edge: edge, delta: delta, primary: primary)
        }
        assertRect(adjust(.right, 40, primary: true), CGRect(x: 100, y: 200, width: 440, height: 300))
        assertRect(adjust(.right, 40, primary: false), CGRect(x: 140, y: 200, width: 360, height: 300))
        assertRect(adjust(.left, -30, primary: true), CGRect(x: 70, y: 200, width: 430, height: 300))
        assertRect(adjust(.left, -30, primary: false), CGRect(x: 100, y: 200, width: 370, height: 300))
        assertRect(adjust(.bottom, 25, primary: true), CGRect(x: 100, y: 200, width: 400, height: 325))
        assertRect(adjust(.bottom, 25, primary: false), CGRect(x: 100, y: 225, width: 400, height: 275))
        assertRect(adjust(.top, -10, primary: true), CGRect(x: 100, y: 190, width: 400, height: 310))
        assertRect(adjust(.top, -10, primary: false), CGRect(x: 100, y: 200, width: 400, height: 290))
        assertRect(adjust(.top, 0, primary: true), frame)
    }

    /// A primary and a neighbour adjusted by the same delta keep their seam.
    func testAdjustedPairKeepsTheSeam() {
        let a = CGRect(x: 8, y: 33, width: 708, height: 859)
        let b = CGRect(x: 724, y: 33, width: 708, height: 859)
        let movedA = ResizeGeometry.adjustedFrame(a, edge: .right, delta: 92, primary: true)
        let movedB = ResizeGeometry.adjustedFrame(b, edge: .right, delta: 92, primary: false)
        XCTAssertEqual(movedB.minX - movedA.maxX, 8)
        XCTAssertEqual(movedB.maxX, b.maxX)
    }

    func testAlignedFrameFollowsTheZoneEdgeAndKeepsTheMinimum() {
        let minSize = CGSize(width: 200, height: 120)
        let zone = CGRect(x: 0, y: 0, width: 716, height: 892)
        func align(_ edge: Edge, _ zone: CGRect) -> CGRect {
            ResizeGeometry.alignedFrame(frame, edge: edge, zone: zone, minSize: minSize)
        }
        assertRect(align(.right, zone), CGRect(x: 100, y: 200, width: 616, height: 300))
        assertRect(align(.bottom, zone), CGRect(x: 100, y: 200, width: 400, height: 692))
        assertRect(align(.left, zone), CGRect(x: 0, y: 200, width: 500, height: 300))
        assertRect(align(.top, zone), CGRect(x: 100, y: 0, width: 400, height: 500))
        // A zone edge on the wrong side leaves the minimum size.
        let far = CGRect(x: 900, y: 900, width: 100, height: 100)
        assertRect(align(.left, far), CGRect(x: 300, y: 200, width: 200, height: 300))
        assertRect(align(.top, far), CGRect(x: 100, y: 380, width: 400, height: 120))
        let near = CGRect(x: 0, y: 0, width: 150, height: 250)
        assertRect(align(.right, near), CGRect(x: 100, y: 200, width: 200, height: 300))
        assertRect(align(.bottom, near), CGRect(x: 100, y: 200, width: 400, height: 120))
    }
}
