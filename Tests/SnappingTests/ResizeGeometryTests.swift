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

final class MagnetTests: XCTestCase {
    private let zones = Zones.gridZones(work: CGRect(x: 8, y: 33, width: 1424, height: 859), gap: 8)

    private func line(_ edge: DragProcessor.Edge, _ proposed: CGFloat) -> CGFloat? {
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
        for edge in [DragProcessor.Edge.left, .right] {
            let found = ResizeGeometry.magnetLine(edge: edge, proposed: 596, zones: flush, tolerance: 10)
            XCTAssertEqual(try XCTUnwrap(found), 600, accuracy: 0.001)
        }
    }
}

final class ExpansionTests: XCTestCase {
    private let store = TestDefaults()

    func testAFreeEdgeExpandsIntoTheVoidBesideIt() throws {
        let fx = try ScreenFixture(settings: store.settings)
        let tile = fx.zone(width: 0, side: 0, height: 0)   // left third
        let layout = SnapLayout()
        layout.register(fx.tile(100, tile))
        let voids = Zones.voids(screenID: fx.screenID, layout: layout, visible: fx.visible, settings: store.settings)
        let beside = CGRect(x: tile.maxX + fx.gap, y: fx.work.minY,
                            width: fx.work.maxX - tile.maxX - fx.gap, height: fx.work.height)
        assertRect(ResizeGeometry.expansionTarget(edge: .right, frame: tile, voids: voids, gap: fx.gap), beside)
        XCTAssertNil(ResizeGeometry.expansionTarget(edge: .left, frame: tile, voids: voids, gap: fx.gap))
        XCTAssertNil(ResizeGeometry.expansionTarget(edge: .bottom, frame: tile, voids: voids, gap: fx.gap))
    }

    /// A larger void that only runs along part of the edge would put the
    /// expanded window over the tile beside the rest of it.
    func testOnlyAVoidSpanningTheWholeEdgeIsATarget() throws {
        let fx = try ScreenFixture(settings: store.settings)
        let tile = fx.zone(width: 0, side: 0, height: 0)    // left third, full height
        let other = fx.zone(width: 0, side: 1, height: 1)   // right third, top half
        let layout = SnapLayout()
        layout.register(fx.tile(100, tile))
        layout.register(fx.tile(101, other))
        let voids = Zones.voids(screenID: fx.screenID, layout: layout, visible: fx.visible, settings: store.settings)
        let column = CGRect(x: tile.maxX + fx.gap, y: fx.work.minY,
                            width: other.minX - tile.maxX - 2 * fx.gap, height: fx.work.height)
        let target = ResizeGeometry.expansionTarget(edge: .right, frame: tile, voids: voids, gap: fx.gap)
        assertRect(target, column)
        XCTAssertFalse(ResizeGeometry.covers(ResizeGeometry.settingEdge(.right, of: tile, to: column.maxX), anyOf: [other]))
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
