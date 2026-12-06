import AppKit
import XCTest
@testable import Snapping

final class GridZonesTests: XCTestCase {
    func testEighteenZonesForAKnownWorkArea() {
        let zones = Zones.gridZones(work: CGRect(x: 0, y: 0, width: 1200, height: 800), gap: 10)
        let expected: [CGRect] = [
            CGRect(x: 0, y: 0, width: 395, height: 800),
            CGRect(x: 0, y: 0, width: 395, height: 395),
            CGRect(x: 0, y: 405, width: 395, height: 395),
            CGRect(x: 805, y: 0, width: 395, height: 800),
            CGRect(x: 805, y: 0, width: 395, height: 395),
            CGRect(x: 805, y: 405, width: 395, height: 395),
            CGRect(x: 0, y: 0, width: 595, height: 800),
            CGRect(x: 0, y: 0, width: 595, height: 395),
            CGRect(x: 0, y: 405, width: 595, height: 395),
            CGRect(x: 605, y: 0, width: 595, height: 800),
            CGRect(x: 605, y: 0, width: 595, height: 395),
            CGRect(x: 605, y: 405, width: 595, height: 395),
            CGRect(x: 0, y: 0, width: 795, height: 800),
            CGRect(x: 0, y: 0, width: 795, height: 395),
            CGRect(x: 0, y: 405, width: 795, height: 395),
            CGRect(x: 405, y: 0, width: 795, height: 800),
            CGRect(x: 405, y: 0, width: 795, height: 395),
            CGRect(x: 405, y: 405, width: 795, height: 395),
        ]
        XCTAssertEqual(zones.count, 18)
        for (zone, want) in zip(zones, expected) { assertRect(zone, want) }
    }

    func testZeroGapTilesExactly() {
        let zones = Zones.gridZones(work: CGRect(x: 100, y: 50, width: 900, height: 600), gap: 0)
        assertRect(zones[0], CGRect(x: 100, y: 50, width: 300, height: 600))
        assertRect(zones[3], CGRect(x: 700, y: 50, width: 300, height: 600))
        assertRect(zones[8], CGRect(x: 100, y: 350, width: 450, height: 300))
        assertRect(zones[15], CGRect(x: 400, y: 50, width: 600, height: 600))
    }

    func testComplementaryZonesAreOneGapApart() {
        let zones = Zones.gridZones(work: CGRect(x: 0, y: 0, width: 1200, height: 800), gap: 10)
        // left third + right two thirds, left half + right half, top + bottom
        XCTAssertEqual(zones[15].minX - zones[0].maxX, 10, accuracy: 0.001)
        XCTAssertEqual(zones[9].minX - zones[6].maxX, 10, accuracy: 0.001)
        XCTAssertEqual(zones[2].minY - zones[1].maxY, 10, accuracy: 0.001)
    }

    func testDenseWorkAreaAddsQuarterAndThirdTargets() {
        let work = CGRect(x: 0, y: 0, width: 2400, height: 1400)
        let zones = Zones.gridZones(work: work, gap: 10)
        XCTAssertEqual(zones.count, 50)
        let heights = Zones.heightKinds(work: work).count
        func zone(_ width: Int, _ side: Int, _ height: Int) -> CGRect {
            zones[(width * 2 + side) * heights + height]
        }
        assertRect(zone(3, 0, 0), CGRect(x: 0, y: 0, width: 595, height: 1400))          // left quarter, full
        assertRect(zone(3, 1, 0), CGRect(x: 1805, y: 0, width: 595, height: 1400))       // right quarter, full
        assertRect(zone(3, 0, 3), CGRect(x: 0, y: 0, width: 595, height: 461.666))       // left quarter, top third
        assertRect(zone(3, 0, 4), CGRect(x: 0, y: 938.333, width: 595, height: 461.666)) // left quarter, bottom third
        assertRect(zone(4, 0, 0), CGRect(x: 0, y: 0, width: 1795, height: 1400))         // left three quarters
        assertRect(zone(4, 1, 0), CGRect(x: 605, y: 0, width: 1795, height: 1400))       // right three quarters
        // Quarter + three quarters leave one gap at each seam.
        XCTAssertEqual(zone(4, 1, 0).minX - zone(3, 0, 0).maxX, 10, accuracy: 0.001)
        XCTAssertEqual(zone(3, 1, 0).minX - zone(4, 0, 0).maxX, 10, accuracy: 0.001)
    }

    func testDenseThresholdUsesTheWorkArea() {
        XCTAssertTrue(Zones.usesDenseGrid(work: CGRect(x: 0, y: 0, width: 1600, height: 1000)))
        XCTAssertFalse(Zones.usesDenseGrid(work: CGRect(x: 0, y: 0, width: 1599, height: 1000)))
        XCTAssertFalse(Zones.usesDenseGrid(work: CGRect(x: 0, y: 0, width: 1600, height: 999)))
        XCTAssertEqual(Zones.widthKinds(work: CGRect(x: 0, y: 0, width: 1599, height: 999)).count, 3)
        XCTAssertEqual(Zones.heightKinds(work: CGRect(x: 0, y: 0, width: 1600, height: 1000)).count, 5)
        XCTAssertEqual(Zones.widestWidthFraction(work: CGRect(x: 0, y: 0, width: 1600, height: 1000)),
                       0.75, accuracy: 0.001)
        XCTAssertEqual(Zones.widestWidthFraction(work: CGRect(x: 0, y: 0, width: 1200, height: 800)),
                       2.0 / 3.0, accuracy: 0.001)
    }
}

/// Selection against a synthetic visible frame, so expectations do not depend
/// on the machine's current display mode.
final class ZoneCandidateTests: XCTestCase {
    private var store: TestDefaults!
    private var settings: Settings { store.settings }

    override func setUp() { store = TestDefaults() }
    override func tearDown() { store = nil }

    private func candidate(_ fx: ScreenFixture, at p: CGPoint, dragged: CGWindowID = 1,
                           tiled: Bool = false, layout: SnapLayout = SnapLayout()) -> SnapCandidate? {
        Zones.candidate(at: p, visible: fx.visible, screenID: fx.screenID,
                        draggedID: dragged, draggedTiled: tiled, layout: layout,
                        settings: settings)
    }

    func testTopBandFillsTheScreen() throws {
        let fx = try ScreenFixture(settings: settings)
        let p = CGPoint(x: fx.visible.midX, y: fx.visible.minY + settings.topEdgeBand - 1)
        let c = candidate(fx, at: p)
        XCTAssertEqual(c?.kind, .fillScreen)
        assertRect(c?.frame, fx.visible.insetBy(dx: fx.gap, dy: fx.gap))
        XCTAssertNotEqual(candidate(fx, at: CGPoint(x: p.x, y: p.y + 2))?.kind, .fillScreen)
    }

    func testHorizontalBandsPickSideAndWidth() throws {
        let fx = try ScreenFixture(settings: settings)
        typealias K = SnapCandidate.Kind
        let cases: [(CGFloat, K.Side, K.Width, Int, Int)] = [
            (0.10, .left, .third, 0, 0),
            (0.23, .left, .third, 0, 0),
            (0.25, .left, .half, 1, 0),
            (0.35, .left, .half, 1, 0),
            (0.37, .left, .twoThirds, 2, 0),
            (0.49, .left, .twoThirds, 2, 0),
            (0.51, .right, .twoThirds, 2, 1),
            (0.65, .right, .half, 1, 1),
            (0.77, .right, .third, 0, 1),
            (0.95, .right, .third, 0, 1),
        ]
        for (x, side, width, wi, si) in cases {
            let c = candidate(fx, at: fx.point(x, 0.5))
            XCTAssertEqual(c?.kind, .grid(side: side, width: width, height: .full), "fx \(x)")
            assertRect(c?.frame, fx.zone(width: wi, side: si, height: 0))
            XCTAssertNil(c?.neighborID)
        }
    }

    func testVerticalBandsPickHeight() throws {
        let fx = try ScreenFixture(settings: settings)
        typealias K = SnapCandidate.Kind
        let cases: [(CGFloat, K.Height, Int)] = [
            (0.34, .top, 1), (0.36, .full, 0), (0.64, .full, 0), (0.66, .bottom, 2), (0.95, .bottom, 2),
        ]
        for (y, height, hi) in cases {
            let p = fx.point(0.10, y)
            guard p.y >= fx.visible.minY + settings.topEdgeBand else { continue }
            let c = candidate(fx, at: p)
            XCTAssertEqual(c?.kind, .grid(side: .left, width: .third, height: height), "fy \(y)")
            assertRect(c?.frame, fx.zone(width: 0, side: 0, height: hi))
        }
    }

    func testDenseHorizontalBandsPickQuartersAndThirds() throws {
        let fx = try ScreenFixture(settings: settings,
                                   visible: CGRect(x: 0, y: 0, width: 2400, height: 1400))
        typealias K = SnapCandidate.Kind
        let cases: [(CGFloat, K.Side, K.Width, Int, Int)] = [
            (0.06, .left, .quarter, 3, 0),
            (0.18, .left, .third, 0, 0),
            (0.30, .left, .half, 1, 0),
            (0.40, .left, .twoThirds, 2, 0),
            (0.47, .left, .threeQuarters, 4, 0),
            (0.53, .right, .threeQuarters, 4, 1),
            (0.60, .right, .twoThirds, 2, 1),
            (0.70, .right, .half, 1, 1),
            (0.82, .right, .third, 0, 1),
            (0.94, .right, .quarter, 3, 1),
        ]
        for (x, side, width, wi, si) in cases {
            let c = candidate(fx, at: fx.point(x, 0.5))
            XCTAssertEqual(c?.kind, .grid(side: side, width: width, height: .full), "fx \(x)")
            assertRect(c?.frame, fx.zone(width: wi, side: si, height: 0))
        }
    }

    func testDenseVerticalBandsPickThirds() throws {
        let fx = try ScreenFixture(settings: settings,
                                   visible: CGRect(x: 0, y: 0, width: 2400, height: 1400))
        typealias K = SnapCandidate.Kind
        let cases: [(CGFloat, K.Height, Int)] = [
            (0.10, .topThird, 3),
            (0.26, .top, 1),
            (0.50, .full, 0),
            (0.74, .bottom, 2),
            (0.90, .bottomThird, 4),
        ]
        for (y, height, hi) in cases {
            let p = fx.point(0.18, y)
            guard p.y >= fx.visible.minY + settings.topEdgeBand else { continue }
            let c = candidate(fx, at: p)
            XCTAssertEqual(c?.kind, .grid(side: .left, width: .third, height: height), "fy \(y)")
            assertRect(c?.frame, fx.zone(width: 0, side: 0, height: hi))
        }
    }

    func testCentreThirdFullHeightBesideTwoHalfTiles() throws {
        let fx = try ScreenFixture(settings: settings)
        let topLeft = fx.zone(width: 0, side: 0, height: 1)
        let bottomRight = fx.zone(width: 0, side: 1, height: 2)
        let layout = SnapLayout()
        layout.register(fx.tile(100, topLeft))
        layout.register(fx.tile(101, bottomRight))

        let c = candidate(fx, at: fx.point(0.5, 0.5), layout: layout)
        XCTAssertEqual(c?.kind, .void(.full))
        let centre = CGRect(x: fx.work.minX + fx.work.width / 3 + fx.gap / 2,
                            y: fx.work.minY,
                            width: fx.work.width / 3 - fx.gap,
                            height: fx.work.height)
        assertRect(c?.frame, centre)
    }

    func testZoneOnlyIgnoresTiles() throws {
        let fx = try ScreenFixture(settings: settings)
        let c = Zones.zoneOnly(at: fx.point(0.30, 0.5), visible: fx.visible,
                               settings: settings)
        XCTAssertEqual(c?.kind, .grid(side: .left, width: .half, height: .full))
        let fill = Zones.zoneOnly(at: CGPoint(x: fx.visible.midX, y: fx.visible.minY + 1),
                                  visible: fx.visible, settings: settings)
        XCTAssertEqual(fill?.kind, .fillScreen)
    }

    func testInteriorOfATileIsSwapOrTakeover() throws {
        let fx = try ScreenFixture(settings: settings)
        let tile = fx.zone(width: 1, side: 0, height: 0)
        let layout = SnapLayout()
        layout.register(fx.tile(100, tile))
        let p = CGPoint(x: tile.midX, y: tile.midY)

        let free = candidate(fx, at: p, tiled: false, layout: layout)
        XCTAssertEqual(free?.kind, .takeover(100))
        assertRect(free?.frame, tile)
        XCTAssertEqual(free?.neighborID, 100)
        XCTAssertNil(free?.neighborFrame)

        XCTAssertEqual(candidate(fx, at: p, tiled: true, layout: layout)?.kind, .swap(100))
    }

    func testEdgeBandOfATileSplitsIt() throws {
        let fx = try ScreenFixture(settings: settings)
        let tile = fx.zone(width: 1, side: 0, height: 0)
        let g = fx.gap
        let layout = SnapLayout()
        layout.register(fx.tile(100, tile))
        let halfW = (tile.width - g) / 2
        let halfH = (tile.height - g) / 2
        let leftHalf = CGRect(x: tile.minX, y: tile.minY, width: halfW, height: tile.height)
        let rightHalf = CGRect(x: tile.minX + halfW + g, y: tile.minY, width: halfW, height: tile.height)
        let bottomHalf = CGRect(x: tile.minX, y: tile.minY + halfH + g, width: tile.width, height: halfH)
        let topHalf = CGRect(x: tile.minX, y: tile.minY, width: tile.width, height: halfH)

        let left = candidate(fx, at: CGPoint(x: tile.minX + 0.1 * tile.width, y: tile.midY), layout: layout)
        XCTAssertEqual(left?.kind, .split(.left))
        assertRect(left?.frame, leftHalf)
        assertRect(left?.neighborFrame, rightHalf)
        XCTAssertEqual(left?.neighborID, 100)

        let right = candidate(fx, at: CGPoint(x: tile.maxX - 0.1 * tile.width, y: tile.midY), layout: layout)
        XCTAssertEqual(right?.kind, .split(.right))
        assertRect(right?.frame, rightHalf)
        assertRect(right?.neighborFrame, leftHalf)

        let bottom = candidate(fx, at: CGPoint(x: tile.midX, y: tile.maxY - 0.1 * tile.height), layout: layout)
        XCTAssertEqual(bottom?.kind, .split(.bottom))
        assertRect(bottom?.frame, bottomHalf)
        assertRect(bottom?.neighborFrame, topHalf)

        // Just inside the band is a split, just outside is the interior.
        let inside = CGPoint(x: tile.minX + 0.24 * tile.width, y: tile.midY)
        let outside = CGPoint(x: tile.minX + 0.26 * tile.width, y: tile.midY)
        XCTAssertEqual(candidate(fx, at: inside, layout: layout)?.kind, .split(.left))
        XCTAssertEqual(candidate(fx, at: outside, layout: layout)?.kind, .takeover(100))
    }

    func testCenteredWindowsAreNotSplitTargets() throws {
        let fx = try ScreenFixture(settings: settings)
        let tile = fx.zone(width: 1, side: 0, height: 0)
        let layout = SnapLayout()
        layout.register(fx.tile(100, tile, placement: .centered))
        let c = candidate(fx, at: CGPoint(x: tile.midX, y: tile.midY), layout: layout)
        XCTAssertEqual(c?.kind, .grid(side: .left, width: .half, height: .full))
    }

    func testVoidReplacesAGridZoneThatWouldOverlapATile() throws {
        let fx = try ScreenFixture(settings: settings)
        let tile = fx.zone(width: 2, side: 0, height: 0)   // left two thirds
        let layout = SnapLayout()
        layout.register(fx.tile(100, tile))
        let remainder = CGRect(x: tile.maxX + fx.gap, y: fx.work.minY,
                               width: fx.work.maxX - tile.maxX - fx.gap, height: fx.work.height)

        // Right half would overlap the tile: the void takes over.
        let c = candidate(fx, at: fx.point(0.70, 0.5), layout: layout)
        XCTAssertEqual(c?.kind, .void(.full))
        assertRect(c?.frame, remainder)
        XCTAssertNil(c?.neighborID)

        let h = remainder.height / 2 - fx.gap / 2
        let top = candidate(fx, at: fx.point(0.70, 0.2), layout: layout)
        if fx.point(0.70, 0.2).y >= fx.visible.minY + settings.topEdgeBand {
            XCTAssertEqual(top?.kind, .void(.top))
            assertRect(top?.frame, CGRect(x: remainder.minX, y: remainder.minY, width: remainder.width, height: h))
        }
        let bottom = candidate(fx, at: fx.point(0.70, 0.9), layout: layout)
        XCTAssertEqual(bottom?.kind, .void(.bottom))
        assertRect(bottom?.frame, CGRect(x: remainder.minX, y: remainder.maxY - h, width: remainder.width, height: h))

        // The right third still fits beside the tile: the grid zone is kept.
        let third = candidate(fx, at: fx.point(0.90, 0.5), layout: layout)
        XCTAssertEqual(third?.kind, .grid(side: .right, width: .third, height: .full))
        assertRect(third?.frame, fx.zone(width: 0, side: 1, height: 0))
    }

    func testVoidsBesideATwoThirdsTile() throws {
        let fx = try ScreenFixture(settings: settings)
        let tile = fx.zone(width: 2, side: 0, height: 0)
        let layout = SnapLayout()
        layout.register(fx.tile(100, tile))
        let remainder = CGRect(x: tile.maxX + fx.gap, y: fx.work.minY,
                               width: fx.work.maxX - tile.maxX - fx.gap, height: fx.work.height)
        let voids = Zones.voids(screenID: fx.screenID, layout: layout, visible: fx.visible, settings: settings)
        XCTAssertEqual(voids.count, 1)
        assertRect(voids.first, remainder)
        let variants = Zones.voidZones(screenID: fx.screenID, layout: layout, visible: fx.visible, settings: settings)
        XCTAssertEqual(variants.count, 3)
    }

    func testVoidsBesideATileThatDoesNotSpanTheWorkArea() throws {
        let fx = try ScreenFixture(settings: settings)
        let g = fx.gap
        let tile = fx.zone(width: 1, side: 0, height: 1)   // left half, top
        let layout = SnapLayout()
        layout.register(fx.tile(100, tile))
        let beside = CGRect(x: tile.maxX + g, y: tile.minY,
                            width: fx.work.maxX - tile.maxX - g, height: tile.height)
        let below = CGRect(x: tile.minX, y: tile.maxY + g,
                           width: tile.width, height: fx.work.maxY - tile.maxY - g)
        let voids = Zones.voids(screenID: fx.screenID, layout: layout, visible: fx.visible, settings: settings)
            .sorted { $0.minX < $1.minX }
        XCTAssertEqual(voids.count, 2)
        assertRect(voids.first, below)
        assertRect(voids.last, beside)

        // The right two thirds would overlap the tile: the void is offered.
        let c = candidate(fx, at: CGPoint(x: fx.work.minX + 0.60 * fx.work.width, y: tile.midY), layout: layout)
        XCTAssertEqual(c?.kind, .void(.full))
        assertRect(c?.frame, beside)
    }

    /// A one-third tile leaves two thirds uncovered. The third nearest the
    /// tile is the centre third, not the whole wide remainder: that is the
    /// zone that fills the gap beside a side tile.
    func testTwoThirdsRemainderBesideAThirdOffersTheCentreThird() throws {
        let fx = try ScreenFixture(settings: settings)
        let g = fx.gap
        let centre = CGRect(x: fx.work.minX + fx.work.width / 3 + g / 2,
                            y: fx.work.minY,
                            width: fx.work.width / 3 - g,
                            height: fx.work.height / 2 - g / 2)
        for (side, x) in [(0, CGFloat(0.45)), (1, CGFloat(0.55))] {
            let layout = SnapLayout()
            layout.register(fx.tile(100, fx.zone(width: 0, side: side, height: 1)))
            let p = fx.point(x, 0.20)
            let c = candidate(fx, at: p, layout: layout)
            XCTAssertEqual(c?.kind, .void(.full), "side \(side)")
            assertRect(c?.frame, centre)

            // The centre tile is left out while it is dragged, and freeing it
            // leaves the zone behind for the next window.
            layout.register(fx.tile(102, centre))
            let dragging = candidate(fx, at: p, dragged: 102, tiled: true, layout: layout)
            XCTAssertEqual(dragging?.kind, .void(.full), "side \(side), while dragging")
            assertRect(dragging?.frame, centre)

            // The void list shows the same centre third, not the wide remainder.
            let map = Zones.voidZones(screenID: fx.screenID, layout: layout,
                                      visible: fx.visible, excluding: 102, settings: settings)
            let showsCentre = map.contains {
                abs($0.minX - centre.minX) < 0.001 && abs($0.minY - centre.minY) < 0.001 &&
                abs($0.width - centre.width) < 0.001 && abs($0.height - centre.height) < 0.001
            }
            XCTAssertTrue(showsCentre, "side \(side)")

            layout.remove(102)
            let again = candidate(fx, at: p, layout: layout)
            XCTAssertEqual(again?.kind, .void(.full), "side \(side), after freeing")
            assertRect(again?.frame, centre)
        }
    }

    func testVoidsKeepTheGapFromEveryTile() throws {
        let fx = try ScreenFixture(settings: settings)
        let g = fx.gap
        let half = fx.zone(width: 1, side: 0, height: 0)      // left half
        let quarter = fx.zone(width: 1, side: 1, height: 1)   // right half, top
        let layout = SnapLayout()
        layout.register(fx.tile(100, half))
        layout.register(fx.tile(101, quarter))
        let voids = Zones.voids(screenID: fx.screenID, layout: layout, visible: fx.visible, settings: settings)
        XCTAssertEqual(voids.count, 1)
        assertRect(voids.first, CGRect(x: quarter.minX, y: quarter.maxY + g,
                                       width: quarter.width, height: fx.work.maxY - quarter.maxY - g))
        for void in voids {
            for tile in [half, quarter] {
                XCTAssertFalse(tile.insetBy(dx: -(g - 0.5), dy: -(g - 0.5)).intersects(void))
            }
        }
    }

    func testThirdsWithTheMiddleMissingLeaveOneVoid() throws {
        let fx = try ScreenFixture(settings: settings)
        let left = fx.zone(width: 0, side: 0, height: 0)
        let right = fx.zone(width: 0, side: 1, height: 0)
        let layout = SnapLayout()
        layout.register(fx.tile(100, left))
        layout.register(fx.tile(101, right))
        let voids = Zones.voids(screenID: fx.screenID, layout: layout, visible: fx.visible, settings: settings)
        XCTAssertEqual(voids.count, 1)
        assertRect(voids.first, CGRect(x: left.maxX + fx.gap, y: fx.work.minY,
                                       width: right.minX - left.maxX - 2 * fx.gap, height: fx.work.height))
    }

    func testVoidsFollowEveryChangeOfTheirInputs() throws {
        let fx = try ScreenFixture(settings: settings)
        let layout = SnapLayout()
        func count(visible: CGRect? = nil) -> Int {
            Zones.voids(screenID: fx.screenID, layout: layout, visible: visible ?? fx.visible, settings: settings).count
        }
        XCTAssertEqual(count(), 0)
        layout.register(fx.tile(100, fx.zone(width: 2, side: 0, height: 0)))
        XCTAssertEqual(count(), 1)
        XCTAssertEqual(count(), 1)
        layout.updateFrame(100, frame: fx.zone(width: 1, side: 0, height: 1))
        XCTAssertEqual(count(), 2)
        // A larger gap moves every void although the layout did not change.
        let before = Zones.voids(screenID: fx.screenID, layout: layout, visible: fx.visible, settings: settings)
        settings.gap = 24
        let after = Zones.voids(screenID: fx.screenID, layout: layout, visible: fx.visible, settings: settings)
        XCTAssertNotEqual(before, after)
        settings.gap = fx.gap
        // So does a different visible frame (Dock shown, resolution changed).
        let shorter = CGRect(x: fx.visible.minX, y: fx.visible.minY, width: fx.visible.width, height: fx.visible.height - 80)
        let moved = Zones.voids(screenID: fx.screenID, layout: layout, visible: shorter, settings: settings)
        XCTAssertNotEqual(before, moved)
        layout.remove(100)
        XCTAssertEqual(count(), 0)
        layout.register(fx.tile(100, fx.zone(width: 2, side: 0, height: 0)))
        layout.prune(liveIDs: [])
        XCTAssertEqual(count(), 0)
    }

    func testNoVoidsWithoutTilesOrWhenTheScreenIsCovered() throws {
        let fx = try ScreenFixture(settings: settings)
        let layout = SnapLayout()
        XCTAssertTrue(Zones.voids(screenID: fx.screenID, layout: layout, visible: fx.visible, settings: settings).isEmpty)
        layout.register(fx.tile(100, fx.zone(width: 1, side: 0, height: 0)))
        layout.register(fx.tile(101, fx.zone(width: 1, side: 1, height: 0)))
        XCTAssertTrue(Zones.voids(screenID: fx.screenID, layout: layout, visible: fx.visible, settings: settings).isEmpty)
    }

    /// The dragged window's own tile is skipped for split, swap and takeover,
    /// and it does not occupy its old place for zones either: its own zone and
    /// the zone beside it are free.
    func testOwnTileDoesNotBlockZones() throws {
        let fx = try ScreenFixture(settings: settings)
        // The dragged window sits in the right third, top.
        let layout = SnapLayout()
        layout.register(fx.tile(100, fx.zone(width: 0, side: 1, height: 1)))
        // Its own old region is a grid zone again, not a blocked one.
        let own = candidate(fx, at: fx.point(0.90, 0.2), dragged: 100, tiled: true, layout: layout)
        XCTAssertEqual(own?.kind, .grid(side: .right, width: .third, height: .top))
        // Another window's wide tile still blocks the grid and leaves a void.
        layout.register(fx.tile(101, fx.zone(width: 2, side: 0, height: 0)))
        let blocked = candidate(fx, at: fx.point(0.72, 0.8), dragged: 100, tiled: true, layout: layout)
        XCTAssertEqual(blocked?.kind, .void(.bottom))
    }

    /// The void search leaves the dragged tile out: it is not there any more,
    /// so the space beside the remaining tiles is free.
    func testVoidsIgnoreTheDraggedTile() throws {
        let fx = try ScreenFixture(settings: settings)
        let left = fx.zone(width: 0, side: 0, height: 0)
        let right = fx.zone(width: 0, side: 1, height: 0)
        let layout = SnapLayout()
        layout.register(fx.tile(100, left))
        layout.register(fx.tile(101, right))
        let both = Zones.voids(screenID: fx.screenID, layout: layout, visible: fx.visible,
                               settings: settings)
        XCTAssertEqual(both.count, 1)
        let dragged = Zones.voids(screenID: fx.screenID, layout: layout, visible: fx.visible,
                                  excluding: 100, settings: settings)
        XCTAssertEqual(dragged.count, 1)
        assertRect(dragged.first, CGRect(x: fx.work.minX, y: fx.work.minY,
                                         width: right.minX - fx.gap - fx.work.minX,
                                         height: fx.work.height))
        XCTAssertGreaterThan(dragged[0].width, both[0].width)
    }

    func testGapSeamDoesNotFallbackToOverlappingGridZone() throws {
        let fx = try ScreenFixture(settings: settings)
        let tile = fx.zone(width: 2, side: 0, height: 0)   // left two thirds
        let layout = SnapLayout()
        layout.register(fx.tile(100, tile))
        // Cursor inside the gap seam between the left 2/3 tile and the void.
        let seamPoint = CGPoint(x: tile.maxX + fx.gap / 2, y: tile.midY)
        XCTAssertNil(candidate(fx, at: seamPoint, layout: layout))
    }

    func testSplitRespectsMinimumWindowSize() throws {
        let fx = try ScreenFixture(settings: settings)
        let narrow = CGRect(x: fx.work.minX, y: fx.work.minY, width: 300, height: fx.work.height)
        let layout = SnapLayout()
        layout.register(fx.tile(100, narrow))
        let edgePoint = CGPoint(x: narrow.minX + 10, y: narrow.midY)
        // Splitting 300 pt wide would be < 200 pt minWindowWidth -> falls back to takeover.
        XCTAssertEqual(candidate(fx, at: edgePoint, layout: layout)?.kind, .takeover(100))
    }

    func testVoidsAreMaximal() throws {
        let fx = try ScreenFixture(settings: settings)
        let layout = SnapLayout()
        layout.register(fx.tile(100, fx.zone(width: 0, side: 0, height: 1)))   // top-left third
        layout.register(fx.tile(101, fx.zone(width: 0, side: 1, height: 2)))   // bottom-right third
        let voids = Zones.voids(screenID: fx.screenID, layout: layout, visible: fx.visible, settings: settings)
        for a in voids {
            for b in voids where a != b {
                XCTAssertFalse(b.contains(a), "void \(a) should not be contained in \(b)")
            }
        }
    }
}
