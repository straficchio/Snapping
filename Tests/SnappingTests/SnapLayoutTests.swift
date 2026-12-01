import AppKit
import XCTest
@testable import Snapping

final class SnapLayoutTests: XCTestCase {
    private func entry(_ id: CGWindowID, screen: CGDirectDisplayID = 1,
                       placement: Placement = .tiled) -> SnapEntry {
        SnapEntry(pid: 42, windowID: id, frame: CGRect(x: 0, y: 0, width: 100, height: 100),
                  originalFrame: CGRect(x: 5, y: 5, width: 50, height: 50),
                  screenID: screen, placement: placement)
    }

    func testRegisterReplacesAndRemoveDeletes() {
        let layout = SnapLayout()
        layout.register(entry(1))
        var changed = entry(1)
        changed.frame = CGRect(x: 9, y: 9, width: 9, height: 9)
        layout.register(changed)
        XCTAssertEqual(layout.entries.count, 1)
        XCTAssertEqual(layout.entries[1]?.frame, changed.frame)
        layout.remove(1)
        XCTAssertTrue(layout.entries.isEmpty)
    }

    func testUpdateFrameOnlyTouchesKnownWindows() {
        let layout = SnapLayout()
        layout.register(entry(1))
        let f = CGRect(x: 1, y: 2, width: 3, height: 4)
        layout.updateFrame(1, frame: f)
        layout.updateFrame(2, frame: f)
        XCTAssertEqual(layout.entries[1]?.frame, f)
        XCTAssertEqual(layout.entries[1]?.originalFrame, CGRect(x: 5, y: 5, width: 50, height: 50))
        XCTAssertNil(layout.entries[2])
    }

    func testEntriesOnScreenAreTiledOnly() {
        let layout = SnapLayout()
        layout.register(entry(1, screen: 1))
        layout.register(entry(2, screen: 1, placement: .centered))
        layout.register(entry(3, screen: 2))
        XCTAssertEqual(layout.entries(on: 1).map(\.windowID), [1])
        XCTAssertEqual(layout.entries(on: 2).map(\.windowID), [3])
        XCTAssertTrue(layout.entries(on: 3).isEmpty)
    }

    func testIsTiled() {
        let layout = SnapLayout()
        layout.register(entry(1))
        layout.register(entry(2, placement: .centered))
        XCTAssertTrue(layout.isTiled(1))
        XCTAssertFalse(layout.isTiled(2))
        XCTAssertFalse(layout.isTiled(3))
    }

    func testPruneKeepsOnlyLiveWindows() {
        let layout = SnapLayout()
        [1, 2, 3].forEach { layout.register(entry($0)) }
        layout.prune(liveIDs: [2, 9])
        XCTAssertEqual(Array(layout.entries.keys), [2])
    }

    func testReplaceAllReplacesTheLayout() {
        let layout = SnapLayout()
        layout.register(entry(1))
        layout.replaceAll([2: entry(2)])
        XCTAssertEqual(Array(layout.entries.keys), [2])
    }

    func testEveryRegistryChangeCallsTheHook() {
        let layout = SnapLayout()
        var changes = 0
        layout.onChange = { changes += 1 }
        layout.register(entry(1))
        XCTAssertEqual(changes, 1)
        layout.updateFrame(1, frame: CGRect(x: 1, y: 1, width: 10, height: 10))
        XCTAssertEqual(changes, 2)
        layout.remove(1)
        XCTAssertEqual(changes, 3)
        layout.replaceAll([2: entry(2)])
        XCTAssertEqual(changes, 4)
        layout.prune(liveIDs: [])
        XCTAssertEqual(changes, 5)
    }

    /// A saved tile is restored only while its window is still there and still
    /// where the tile was; the registry keeps the live frame.
    func testRestorableKeepsOnlyWindowsStillOnTheirTile() {
        let saved: [CGWindowID: SnapEntry] = [1: entry(1)]   // frame 0,0 100x100
        let exact = CGRect(x: 0, y: 0, width: 100, height: 100)
        XCTAssertEqual(SnapLayout.restorable(saved, liveFrames: [1: exact]).count, 1)
        let nudge = CGRect(x: 1, y: 1, width: 99, height: 99)
        XCTAssertEqual(SnapLayout.restorable(saved, liveFrames: [1: nudge])[1]?.frame, nudge)
        // Moved or resized beyond the tolerance: no longer that tile.
        XCTAssertTrue(SnapLayout.restorable(saved, liveFrames: [1: exact.offsetBy(dx: 5, dy: 0)]).isEmpty)
        XCTAssertTrue(SnapLayout.restorable(saved, liveFrames: [1: CGRect(x: 0, y: 0, width: 120, height: 100)]).isEmpty)
        // Gone while the Space was away.
        XCTAssertTrue(SnapLayout.restorable(saved, liveFrames: [:]).isEmpty)
    }

    func testRefreshFramesTakesWhatTheWindowServerSays() {
        let layout = SnapLayout()
        layout.register(entry(1))
        layout.register(entry(2))
        let moved = CGRect(x: 400, y: 300, width: 500, height: 400)
        layout.refreshFrames { $0 == 1 ? moved : nil }
        XCTAssertEqual(layout.entries[1]?.frame, moved)
        XCTAssertEqual(layout.entries[2]?.frame, entry(2).frame)   // no answer: kept
    }
}
