import CoreGraphics
import XCTest
@testable import Snapping

final class ClampedDeltaTests: XCTestCase {
    private let work = CGRect(x: 8, y: 33, width: 1424, height: 859)
    private let minSize = CGSize(width: 200, height: 120)

    private func clamp(_ edge: Edge, _ a: CGRect, _ neighbors: [CGRect], _ raw: CGFloat) -> CGFloat {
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

final class MagnetTests: XCTestCase {
    private let zones = Zones.gridZones(work: CGRect(x: 8, y: 33, width: 1424, height: 859), gap: 8)

    private func line(_ edge: Edge, _ proposed: CGFloat) -> CGFloat? {
        ResizeGeometry.magnetLine(edge: edge, proposed: proposed, zones: zones, tolerance: 10)
    }

    /// The half seam is the pair 716 (end of the left half) and 724 (start of
    /// the right half).
    func testEachEdgeSnapsToItsOwnLineOfASeam() throws {
        XCTAssertEqual(try XCTUnwrap(line(.right, 712)), 716, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(line(.right, 725)), 716, accuracy: 0.001)
        XCTAssertNil(line(.right, 727))
        XCTAssertEqual(try XCTUnwrap(line(.left, 728)), 724, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(line(.left, 715)), 724, accuracy: 0.001)
        XCTAssertNil(line(.left, 713))
        XCTAssertEqual(try XCTUnwrap(line(.bottom, 455)), 458.5, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(line(.top, 470)), 466.5, accuracy: 0.001)
    }

    func testOuterLinesAndTolerance() throws {
        XCTAssertEqual(try XCTUnwrap(line(.right, 1425)), 1432, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(line(.left, 12)), 8, accuracy: 0.001)
        XCTAssertNil(line(.right, 600))
        XCTAssertNil(line(.bottom, 300))
    }

    func testWithoutAGapBothEdgesShareTheLine() throws {
        let flush = Zones.gridZones(work: CGRect(x: 0, y: 0, width: 1200, height: 800), gap: 0)
        for edge in [Edge.left, .right] {
            let found = ResizeGeometry.magnetLine(edge: edge, proposed: 596, zones: flush, tolerance: 10)
            XCTAssertEqual(try XCTUnwrap(found), 600, accuracy: 0.001)
        }
    }
}

final class ExpansionTests: XCTestCase {
    private var store: TestDefaults!

    override func setUp() { store = TestDefaults() }
    override func tearDown() { store = nil }

    func testSnapResizeFrameTakesTheClosestNonOverlappingEdge() {
        let frame = CGRect(x: 0, y: 0, width: 500, height: 100)
        let candidates: [CGFloat] = [500, 700, 900]
        // Closest edge wins.
        assertRect(ResizeGeometry.snapResizeFrame(
            edge: .right, frame: frame, proposed: 680,
            candidates: candidates, others: []),
                   CGRect(x: 0, y: 0, width: 700, height: 100))
        // 700 would overlap a tile; the next closest is 500.
        let other = CGRect(x: 690, y: 0, width: 100, height: 100)
        assertRect(ResizeGeometry.snapResizeFrame(
            edge: .right, frame: frame, proposed: 680,
            candidates: candidates, others: [other]),
                   CGRect(x: 0, y: 0, width: 500, height: 100))
        // Shrinking: the start edge is closest until the side passes the
        // midpoint to the smaller edge.
        assertRect(ResizeGeometry.snapResizeFrame(
            edge: .right, frame: frame, proposed: 380,
            candidates: [300, 500, 700], others: []),
                   CGRect(x: 0, y: 0, width: 300, height: 100))
        assertRect(ResizeGeometry.snapResizeFrame(
            edge: .left, frame: frame, proposed: 150,
            candidates: [0, 200, 400], others: []),
                   CGRect(x: 200, y: 0, width: 300, height: 100))
    }

    func testSnapResizeFrameHandlesBothEdgesOfACorner() {
        let frame = CGRect(x: 0, y: 0, width: 500, height: 300)
        let candidates: [Edge: [CGFloat]] = [
            .right: [500, 700, 900],
            .bottom: [300, 400],
        ]
        let proposed: [Edge: CGFloat] = [.right: 680, .bottom: 380]
        assertRect(ResizeGeometry.snapResizeFrame(
            edges: [.right, .bottom], frame: frame, proposed: proposed,
            candidates: candidates, others: []),
                   CGRect(x: 0, y: 0, width: 700, height: 400))
        // A tile in the corner forces the next best combination: the same
        // width, the old height.
        let other = CGRect(x: 690, y: 380, width: 50, height: 50)
        assertRect(ResizeGeometry.snapResizeFrame(
            edges: [.right, .bottom], frame: frame, proposed: proposed,
            candidates: candidates, others: [other]),
                   CGRect(x: 0, y: 0, width: 700, height: 300))
    }

    func testOutwardMovementOnly() {
        let start = CGPoint(x: 100, y: 100)
        XCTAssertFalse(ResizeGeometry.movedOutward(.right, from: start, to: start, by: 4))
        XCTAssertFalse(ResizeGeometry.movedOutward(.right, from: start, to: CGPoint(x: 104, y: 100), by: 4))
        XCTAssertTrue(ResizeGeometry.movedOutward(.right, from: start, to: CGPoint(x: 105, y: 100), by: 4))
        XCTAssertFalse(ResizeGeometry.movedOutward(.right, from: start, to: CGPoint(x: 90, y: 100), by: 4))
        XCTAssertFalse(ResizeGeometry.movedOutward(.right, from: start, to: CGPoint(x: 100, y: 140), by: 4))
        XCTAssertTrue(ResizeGeometry.movedOutward(.left, from: start, to: CGPoint(x: 90, y: 100), by: 4))
        XCTAssertTrue(ResizeGeometry.movedOutward(.top, from: start, to: CGPoint(x: 100, y: 90), by: 4))
        XCTAssertTrue(ResizeGeometry.movedOutward(.bottom, from: start, to: CGPoint(x: 100, y: 110), by: 4))
        XCTAssertFalse(ResizeGeometry.movedOutward(.bottom, from: start, to: CGPoint(x: 100, y: 90), by: 4))
    }

    func testSettingOneEdgeKeepsTheOthers() {
        let f = CGRect(x: 10, y: 20, width: 300, height: 200)
        assertRect(ResizeGeometry.settingEdge(.right, of: f, to: 500), CGRect(x: 10, y: 20, width: 490, height: 200))
        assertRect(ResizeGeometry.settingEdge(.left, of: f, to: 0), CGRect(x: 0, y: 20, width: 310, height: 200))
        assertRect(ResizeGeometry.settingEdge(.bottom, of: f, to: 400), CGRect(x: 10, y: 20, width: 300, height: 380))
        assertRect(ResizeGeometry.settingEdge(.top, of: f, to: 5), CGRect(x: 10, y: 5, width: 300, height: 215))
    }

    func testCoversIgnoresTouchingFrames() {
        let f = CGRect(x: 0, y: 0, width: 100, height: 100)
        XCTAssertFalse(ResizeGeometry.covers(f, anyOf: [CGRect(x: 100, y: 0, width: 100, height: 100)]))
        XCTAssertFalse(ResizeGeometry.covers(f, anyOf: []))
        XCTAssertTrue(ResizeGeometry.covers(f, anyOf: [CGRect(x: 90, y: 90, width: 100, height: 100)]))
    }
}

/// Work area x 8...1432, y 33...892, gap 8.
final class LineGroupTests: XCTestCase {
    typealias Tile = ResizeGeometry.Tile
    private let leftHalf = CGRect(x: 8, y: 33, width: 708, height: 859)
    private let rightHalf = CGRect(x: 724, y: 33, width: 708, height: 859)
    private let topLeft = CGRect(x: 8, y: 33, width: 708, height: 425.5)
    private let bottomLeft = CGRect(x: 8, y: 466.5, width: 708, height: 425.5)
    private let topRight = CGRect(x: 724, y: 33, width: 708, height: 425.5)
    private let bottomRight = CGRect(x: 724, y: 466.5, width: 708, height: 425.5)

    private func group(_ edge: Edge, _ primary: CGRect, _ others: [Tile],
                       gap: CGFloat = 8,
                       cornerTouches: Bool = false) -> (allies: Set<CGWindowID>, far: Set<CGWindowID>) {
        let g = ResizeGeometry.lineGroup(edge: edge, primary: primary, others: others,
                                         gap: gap, includeCornerTouches: cornerTouches)
        XCTAssertEqual(g.allies.count, Set(g.allies).count)
        XCTAssertEqual(g.far.count, Set(g.far).count)
        return (Set(g.allies), Set(g.far))
    }

    func testAPairIsJustTheNeighbour() {
        let g = group(.right, leftHalf, [Tile(id: 2, frame: rightHalf)])
        XCTAssertEqual(g.far, [2])
        XCTAssertTrue(g.allies.isEmpty)
        XCTAssertTrue(group(.left, leftHalf, [Tile(id: 2, frame: rightHalf)]).far.isEmpty)
    }

    /// Left half beside two stacked quarters. Dragging the upper quarter's
    /// left edge moves the whole line: the lower quarter comes along.
    func testTJunctionFromTheShortSide() {
        let others = [Tile(id: 1, frame: leftHalf), Tile(id: 3, frame: bottomRight)]
        let g = group(.left, topRight, others)
        XCTAssertEqual(g.far, [1])
        XCTAssertEqual(g.allies, [3])
    }

    func testTJunctionFromTheLongSide() {
        let others = [Tile(id: 2, frame: topRight), Tile(id: 3, frame: bottomRight)]
        let g = group(.right, leftHalf, others)
        XCTAssertEqual(g.far, [2, 3])
        XCTAssertTrue(g.allies.isEmpty)
    }

    /// In a 2 x 2 grid a single edge between the top pair is not the edge
    /// between the bottom pair: they are separate presses.
    func testTwoByTwoSingleEdgeMovesOnePair() {
        let others = [Tile(id: 2, frame: topRight), Tile(id: 3, frame: bottomLeft), Tile(id: 4, frame: bottomRight)]
        let vertical = group(.right, topLeft, others)
        XCTAssertEqual(vertical.far, [2])
        XCTAssertTrue(vertical.allies.isEmpty)
        let horizontal = group(.bottom, topLeft, others)
        XCTAssertEqual(horizontal.far, [3])
        XCTAssertTrue(horizontal.allies.isEmpty)
    }

    /// Three columns of two: the middle column's left line runs the full
    /// height through four tiles.
    func testALineThroughSeveralTilesIsCollectedTransitively() {
        let w: CGFloat = 469.333
        func cell(_ column: Int, _ row: Int) -> CGRect {
            CGRect(x: 8 + CGFloat(column) * (w + 8), y: row == 0 ? 33 : 466.5, width: w, height: 425.5)
        }
        let tall = CGRect(x: 8, y: 33, width: w, height: 859)   // column 0, full height
        let others = [Tile(id: 1, frame: tall), Tile(id: 3, frame: cell(1, 1)),
                      Tile(id: 4, frame: cell(2, 0)), Tile(id: 5, frame: cell(2, 1))]
        let g = group(.left, cell(1, 0), others)
        XCTAssertEqual(g.far, [1])
        XCTAssertEqual(g.allies, [3])
    }

    func testTilesTouchingOnlyAtACornerAreNotJoinedWithoutAGap() {
        let a = CGRect(x: 0, y: 0, width: 600, height: 400)
        let b = CGRect(x: 600, y: 0, width: 600, height: 400)
        let d = CGRect(x: 600, y: 400, width: 600, height: 400)
        let c = CGRect(x: 0, y: 400, width: 600, height: 400)
        let g = group(.right, a, [Tile(id: 2, frame: b), Tile(id: 3, frame: c), Tile(id: 4, frame: d)], gap: 0)
        XCTAssertEqual(g.far, [2])
        XCTAssertTrue(g.allies.isEmpty)
    }

    /// A corner press on the four-tile junction must bring the whole cross
    /// along: both tiles across each line and both tiles on its far side.
    /// A single-edge press must not.
    func testCornerTouchesJoinBothLinesOfATwoByTwo() {
        let others = [Tile(id: 2, frame: topRight), Tile(id: 3, frame: bottomLeft),
                      Tile(id: 4, frame: bottomRight)]
        let vertical = group(.right, topLeft, others, cornerTouches: true)
        XCTAssertEqual(vertical.far, [2, 4])
        XCTAssertEqual(vertical.allies, [3])
        let horizontal = group(.bottom, topLeft, others, cornerTouches: true)
        XCTAssertEqual(horizontal.far, [3, 4])
        XCTAssertEqual(horizontal.allies, [2])
        // A single edge keeps the old, narrower group.
        XCTAssertEqual(group(.right, topLeft, others).far, [2])
        XCTAssertTrue(group(.right, topLeft, others).allies.isEmpty)
    }

    /// Dragging the four-tile junction by both deltas leaves a clean 2 × 2:
    /// no overlaps and every seam still one gap. Before this, the primary
    /// grew over the diagonal tile.
    func testFourTileCornerDragKeepsTheWholeCrossTogether() {
        let others = [Tile(id: 2, frame: topRight), Tile(id: 3, frame: bottomLeft),
                      Tile(id: 4, frame: bottomRight)]
        var frames: [CGWindowID: CGRect] = [1: topLeft, 2: topRight, 3: bottomLeft, 4: bottomRight]
        let deltas: [Edge: CGFloat] = [.right: 100, .bottom: 50]
        for (edge, delta) in deltas {
            let g = ResizeGeometry.lineGroup(edge: edge, primary: topLeft, others: others,
                                             gap: 8, includeCornerTouches: true)
            frames[1] = ResizeGeometry.adjustedFrame(frames[1]!, edge: edge, delta: delta, primary: true)
            for id in g.far {
                frames[id] = ResizeGeometry.adjustedFrame(frames[id]!, edge: edge, delta: delta, primary: false)
            }
            for id in g.allies {
                frames[id] = ResizeGeometry.adjustedFrame(frames[id]!, edge: edge, delta: delta, primary: true)
            }
        }
        for (a, fa) in frames {
            for (b, fb) in frames where a < b {
                XCTAssertFalse(fa.intersects(fb.insetBy(dx: 0.5, dy: 0.5)), "tile \(a) overlaps tile \(b)")
            }
        }
        // The junction moved by both deltas, and the whole cross followed it.
        XCTAssertEqual(frames[4]!.minX, topLeft.maxX + 8 + 100)
        XCTAssertEqual(frames[4]!.minY, topLeft.maxY + 8 + 50)
        XCTAssertEqual(frames[2]!.minX, topLeft.maxX + 8 + 100)   // top-right followed the vertical line
        XCTAssertEqual(frames[2]!.maxY, topLeft.maxY + 50)        // and the horizontal one
        XCTAssertEqual(frames[3]!.maxX, topLeft.maxX + 100)       // bottom-left followed both too
        XCTAssertEqual(frames[3]!.minY, topLeft.maxY + 8 + 50)
    }

    func testClampPositionPullsAWindowBackInsideTheScreen() {
        let visible = CGRect(x: 0, y: 38, width: 1710, height: 1074)
        // An app that refused the width keeps the origin chosen for it.
        let over = CGRect(x: 1330, y: 42, width: 548, height: 1066)
        assertRect(ResizeGeometry.clampPosition(of: over, into: visible),
                   CGRect(x: 1162, y: 42, width: 548, height: 1066))
        let inside = CGRect(x: 4, y: 42, width: 500, height: 500)
        XCTAssertEqual(ResizeGeometry.clampPosition(of: inside, into: visible), inside)
        // Larger than the screen: aligned to its origin, size kept.
        let huge = CGRect(x: 100, y: 100, width: 2000, height: 2000)
        XCTAssertEqual(ResizeGeometry.clampPosition(of: huge, into: visible),
                       CGRect(x: 0, y: 38, width: 2000, height: 2000))
    }

    func testAlliesTightenTheClamp() {
        let work = CGRect(x: 8, y: 33, width: 1424, height: 859)
        let minSize = CGSize(width: 200, height: 120)
        // The ally is narrower than the primary, so it reaches its minimum first.
        let primary = topRight
        let ally = CGRect(x: 724, y: 466.5, width: 300, height: 425.5)
        let delta = ResizeGeometry.clampedDelta(edge: .left, primary: primary, allies: [ally], neighbors: [leftHalf],
                                                work: work, minSize: minSize, raw: 900)
        XCTAssertEqual(delta, 100)
        let back = ResizeGeometry.clampedDelta(edge: .left, primary: primary, allies: [ally], neighbors: [leftHalf],
                                               work: work, minSize: minSize, raw: -900)
        XCTAssertEqual(back, -508)
    }
}
