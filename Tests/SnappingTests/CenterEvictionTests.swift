import CoreGraphics
import XCTest
@testable import Snapping

final class CenterEvictionTests: XCTestCase {
    private let tile = CGRect(x: 4, y: 42, width: 849, height: 1066)
    private let placed = CGRect(x: 100, y: 900, width: 400, height: 300)
    private let other = CGRect(x: 1000, y: 100, width: 500, height: 500)

    /// The old centre's frame is irrelevant to the plan; its origin is what
    /// it would return to when it has no tile.
    private func centered(from tile: CGRect?) -> SnapEntry {
        SnapEntry(pid: 1, windowID: 10, frame: placed, originalFrame: placed,
                  screenID: 1, placement: .centered,
                  centeredFrom: tile ?? placed, centeredFromTiled: tile != nil)
    }

    func testARestorableTileIsPreferred() {
        let old = centered(from: tile)
        XCTAssertEqual(CenterEviction.action(for: old, targetWasTiled: true, canSwap: true,
                                             occupiedTiles: [other]),
                       .restoreToTile(tile))
        // A window merely beside the tile does not occupy it.
        let beside = CGRect(x: tile.maxX, y: tile.minY, width: 100, height: 100)
        XCTAssertEqual(CenterEviction.action(for: old, targetWasTiled: true, canSwap: true,
                                             occupiedTiles: [beside]),
                       .restoreToTile(tile))
    }

    func testATakenTileFallsBackToTheSwap() {
        let old = centered(from: tile)
        XCTAssertEqual(CenterEviction.action(for: old, targetWasTiled: true, canSwap: true,
                                             occupiedTiles: [tile]),
                       .swapIntoTargetPlace)
    }

    func testNoTileSwapsWithATiledTarget() {
        let old = centered(from: nil)
        XCTAssertEqual(CenterEviction.action(for: old, targetWasTiled: true, canSwap: true,
                                             occupiedTiles: []),
                       .swapIntoTargetPlace)
    }

    func testNoTileAndAFreeTargetGoesBackToItsFreeFrame() {
        let old = centered(from: nil)
        XCTAssertEqual(CenterEviction.action(for: old, targetWasTiled: false, canSwap: true,
                                             occupiedTiles: []),
                       .freeAt(placed))
    }

    func testATakenTileWithAFreeTargetGoesToTheOriginalFrame() {
        let old = centered(from: tile)
        XCTAssertEqual(CenterEviction.action(for: old, targetWasTiled: false, canSwap: true,
                                             occupiedTiles: [tile]),
                       .freeAt(placed))
    }

    func testOnlyOneOldCentreMayTakeTheTargetPlace() {
        let old = centered(from: nil)
        XCTAssertEqual(CenterEviction.action(for: old, targetWasTiled: true, canSwap: false,
                                             occupiedTiles: []),
                       .freeAt(placed))
    }
}
