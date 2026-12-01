import CoreGraphics
import XCTest
@testable import Snapping

final class DisplayLayoutMemoryTests: XCTestCase {
    private let identity = DisplayIdentity(
        name: "Built-in", pointSize: CGSize(width: 1440, height: 900),
        pixelSize: CGSize(width: 2880, height: 1800), vendor: 1, model: 2,
        serial: 3, unit: 0, origin: .zero, isMain: true, rotation: 0,
        mirrored: false, uuid: "DISPLAY-1")

    private func tile(_ id: CGWindowID, pid: pid_t = 1, x: CGFloat = 0,
                      display: DisplayIdentity? = nil) -> TileRecord {
        TileRecord(windowID: id, pid: pid, display: display ?? identity,
                   frame: CGRect(x: x, y: 0, width: 400, height: 300))
    }

    private var set: DisplaySetKey { DisplaySetKey([identity]) }

    func testRecordAndReplaceForTheCurrentSpace() {
        let memory = DisplayLayoutMemory()
        _ = memory.begin(set: set, space: SpaceID(raw: 1))
        memory.record([tile(2), tile(1)])
        XCTAssertEqual(memory.layout(space: SpaceID(raw: 1))?.tiles.map(\.windowID), [1, 2])

        memory.record([tile(3)])
        XCTAssertEqual(memory.layout(space: SpaceID(raw: 1))?.tiles.map(\.windowID), [3])
    }

    func testRecordOutsideADisplaySetIsIgnored() {
        let memory = DisplayLayoutMemory()
        memory.record([tile(1)])
        XCTAssertNil(memory.layout(space: SpaceID(raw: 1)))
    }

    func testClearingTheCurrentSpaceStopsRecordingUntilAnActivation() {
        let memory = DisplayLayoutMemory()
        let space = SpaceID(raw: 1)
        _ = memory.begin(set: set, space: space)
        memory.record([tile(1)])
        memory.clearCurrentSpace()
        memory.record([tile(2)])
        XCTAssertEqual(memory.layout(space: space)?.tiles.map(\.windowID), [1])

        XCTAssertEqual(memory.activate(space: space), space)
        memory.record([tile(3)])
        XCTAssertEqual(memory.layout(space: space)?.tiles.map(\.windowID), [3])
    }

    func testBeginMarksEveryOtherSpacePendingForTheNewSet() {
        let memory = DisplayLayoutMemory()
        let a = SpaceID(raw: 10)
        let b = SpaceID(raw: 20)
        _ = memory.begin(set: set, space: a)
        memory.record([tile(1)])
        _ = memory.activate(space: b)
        memory.record([tile(2)])
        _ = memory.activate(space: a)

        let result = memory.begin(set: set, space: b)
        XCTAssertEqual(result.space, b)
        XCTAssertEqual(result.layout?.tiles.map(\.windowID), [2])
        XCTAssertEqual(result.pending, [a])
        XCTAssertEqual(memory.pendingSpaces, [a])
    }

    func testAPendingLayoutIsRestoredOnlyOnce() {
        let memory = DisplayLayoutMemory()
        let a = SpaceID(raw: 10)
        let b = SpaceID(raw: 20)
        _ = memory.begin(set: set, space: a)
        memory.record([tile(1)])
        _ = memory.activate(space: b)
        memory.record([tile(2)])
        _ = memory.begin(set: set, space: b)

        XCTAssertEqual(memory.consumePending(space: a)?.tiles.map(\.windowID), [1])
        XCTAssertNil(memory.consumePending(space: a))
        XCTAssertTrue(memory.pendingSpaces.isEmpty)
    }

    func testAnEmptySpaceIsNotPending() {
        let memory = DisplayLayoutMemory()
        let a = SpaceID(raw: 10)
        let b = SpaceID(raw: 20)
        _ = memory.begin(set: set, space: a)
        memory.record([])
        _ = memory.activate(space: b)
        let result = memory.begin(set: set, space: b)
        XCTAssertTrue(result.pending.isEmpty)
    }

    func testGenerationAdvancesOnEveryDisplaySetAppearance() {
        let memory = DisplayLayoutMemory()
        let before = memory.generation
        _ = memory.begin(set: set, space: SpaceID(raw: 1))
        XCTAssertEqual(memory.generation, before + 1)
        _ = memory.begin(set: set, space: SpaceID(raw: 1))
        XCTAssertEqual(memory.generation, before + 2)
    }

    func testSpaceRenumberingIsReconciledByUUID() {
        let memory = DisplayLayoutMemory()
        let old = SpaceID(raw: 10)
        _ = memory.begin(set: set, space: old, uuid: "SPACE-1")
        memory.record([tile(1)])

        let new = SpaceID(raw: 42)
        XCTAssertEqual(memory.activate(space: new, uuid: "SPACE-1"), new)
        XCTAssertEqual(memory.currentSpace, new)
        XCTAssertNil(memory.layout(space: old))
        XCTAssertEqual(memory.layout(space: new)?.tiles.map(\.windowID), [1])
    }

    func testSpaceRenumberingIsReconciledByWindowOverlap() {
        let memory = DisplayLayoutMemory()
        let old = SpaceID(raw: 10)
        _ = memory.begin(set: set, space: old)
        memory.record([tile(1), tile(2)])

        let new = SpaceID(raw: 42)
        XCTAssertEqual(memory.activate(space: new, windowIDs: [1, 2]), new)
        XCTAssertEqual(memory.layout(space: new)?.tiles.map(\.windowID), [1, 2])
    }

    func testFingerprintUsesAllVisibleWindowsNotOnlyTiledOnes() {
        let memory = DisplayLayoutMemory()
        let old = SpaceID(raw: 10)
        _ = memory.begin(set: set, space: old)
        // One tiled window, four visible windows on the Space.
        memory.record([tile(1)], windowIDs: [1, 2, 3, 4])

        // The renumbered Space still shows three of the four windows.
        let new = SpaceID(raw: 42)
        XCTAssertEqual(memory.activate(space: new, windowIDs: [1, 2, 3, 5]), new)
        XCTAssertEqual(memory.layout(space: new)?.tiles.map(\.windowID), [1])
    }

    func testMergedTilesKeepSkippedWindowsThatStillExist() {
        let saved = SpaceLayout(tiles: [tile(1, x: 0), tile(2, x: 10)])
        let current = [tile(1, x: 50)]
        let merged = DisplayLayoutMemory.mergedTiles(current, with: saved,
                                                     liveWindowIDs: [1, 2])
        XCTAssertEqual(merged.map(\.windowID).sorted(), [1, 2])
        XCTAssertEqual(merged.first { $0.windowID == 1 }?.frame.minX, 50)
        XCTAssertEqual(merged.first { $0.windowID == 2 }?.frame.minX, 10)
    }

    func testMergedTilesDropWindowsThatAreGone() {
        let saved = SpaceLayout(tiles: [tile(1), tile(2)])
        let merged = DisplayLayoutMemory.mergedTiles([], with: saved, liveWindowIDs: [1])
        XCTAssertEqual(merged.map(\.windowID), [1])
    }

    func testMergedTilesWithoutSavedAreTheCurrentTiles() {
        let current = [tile(1)]
        XCTAssertEqual(DisplayLayoutMemory.mergedTiles(current, with: nil,
                                                       liveWindowIDs: [1, 2]), current)
    }

    func testAnUnrelatedSpaceIsNotReconciled() {
        let memory = DisplayLayoutMemory()
        let old = SpaceID(raw: 10)
        _ = memory.begin(set: set, space: old)
        memory.record([tile(1), tile(2)])

        let new = SpaceID(raw: 42)
        XCTAssertEqual(memory.activate(space: new, windowIDs: [8, 9]), new)
        XCTAssertNotNil(memory.layout(space: old))
        XCTAssertNil(memory.layout(space: new))
    }

    func testPendingMarkerFollowsARenumberedSpace() {
        let memory = DisplayLayoutMemory()
        let a = SpaceID(raw: 10)
        let b = SpaceID(raw: 20)
        _ = memory.begin(set: set, space: a)
        memory.record([tile(1)])
        _ = memory.activate(space: b)
        memory.record([tile(2)])
        _ = memory.begin(set: set, space: b)
        XCTAssertEqual(memory.pendingSpaces, [a])

        let renumbered = SpaceID(raw: 77)
        XCTAssertEqual(memory.activate(space: renumbered, windowIDs: [1]), renumbered)
        XCTAssertEqual(memory.consumePending(space: renumbered)?.tiles.map(\.windowID), [1])
    }

    // MARK: Restore plan

    private var display: DisplayGeometry {
        DisplayGeometry(identity: identity, displayID: 7,
                        visible: CGRect(x: 0, y: 100, width: 1000, height: 800))
    }

    func testRestoreMovesOnlyMatchingLiveWindowsOnTheVisibleDesktop() {
        let otherDisplay = DisplayIdentity(
            name: "External", pointSize: CGSize(width: 1000, height: 800),
            pixelSize: CGSize(width: 1000, height: 800), vendor: 1, model: 2,
            serial: 4, unit: 1, origin: CGPoint(x: 1000, y: 0), isMain: false,
            rotation: 0, mirrored: false, uuid: "DISPLAY-2")
        let layout = SpaceLayout(tiles: [
            tile(1),
            tile(2, pid: 99),                       // the owner changed
            tile(3),                                // no longer alive
            tile(4, display: otherDisplay),         // display not in the set
            tile(5),                                // on another Space
        ])
        let moves = LayoutRestore.moves(
            for: layout,
            displays: [display],
            live: [1: 1, 2: 1, 4: 1, 5: 1],
            visibleSpaces: [SpaceID(raw: 1)],
            spaceOf: { [1: SpaceID(raw: 1), 4: SpaceID(raw: 1),
                        5: SpaceID(raw: 2)][$0] })
        XCTAssertEqual(moves.map(\.windowID), [1])
        XCTAssertEqual(moves.first?.displayID, 7)
        XCTAssertEqual(moves.first?.frame, CGRect(x: 0, y: 100, width: 400, height: 300))
    }

    func testRestoreAcceptsWindowsVisibleOnSeparateSpaces() {
        // With displays that have separate Spaces, each display's visible
        // Space is part of the visible desktop; one hidden Space is not.
        let layout = SpaceLayout(tiles: [tile(1), tile(2), tile(3)])
        let moves = LayoutRestore.moves(
            for: layout, displays: [display], live: [1: 1, 2: 1, 3: 1],
            visibleSpaces: [SpaceID(raw: 4), SpaceID(raw: 55)],
            spaceOf: { [1: SpaceID(raw: 4), 2: SpaceID(raw: 55),
                        3: SpaceID(raw: 6)][$0] })
        XCTAssertEqual(moves.map(\.windowID), [1, 2])
    }

    func testRestoreWithoutABridgeDoesNotFilterBySpace() {
        let layout = SpaceLayout(tiles: [tile(1), tile(2)])
        let moves = LayoutRestore.moves(for: layout, displays: [display],
                                        live: [1: 1, 2: 1], visibleSpaces: nil,
                                        spaceOf: { _ in nil })
        XCTAssertEqual(moves.map(\.windowID), [1, 2])
    }

    func testRestoreClampsAFrameThatNoLongerFits() {
        let layout = SpaceLayout(tiles: [
            TileRecord(windowID: 1, pid: 1, display: identity,
                       frame: CGRect(x: 900, y: 700, width: 400, height: 300)),
        ])
        let moves = LayoutRestore.moves(for: layout, displays: [display],
                                        live: [1: 1], visibleSpaces: nil,
                                        spaceOf: { _ in nil })
        XCTAssertEqual(moves.first?.frame,
                       CGRect(x: 600, y: 600, width: 400, height: 300))
    }

    func testRestoreSkippedWindowLeavesNoMove() {
        let layout = SpaceLayout(tiles: [tile(1)])
        let moves = LayoutRestore.moves(for: layout, displays: [display], live: [:],
                                        visibleSpaces: nil, spaceOf: { _ in nil })
        XCTAssertTrue(moves.isEmpty)
    }
}
