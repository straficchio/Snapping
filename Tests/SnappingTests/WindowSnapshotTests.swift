import AppKit
import XCTest
@testable import Snapping

final class WindowSnapshotTests: XCTestCase {
    private func info(_ id: CGWindowID, _ frame: CGRect, alpha: Double = 1) -> WindowInfo {
        WindowInfo(pid: 1, windowID: id, frame: frame, ownerName: "App", alpha: alpha)
    }

    private let front = CGRect(x: 0, y: 0, width: 400, height: 300)
    private let back = CGRect(x: 200, y: 100, width: 600, height: 400)

    func testHitIsTheFrontmostVisibleWindow() {
        let snapshot = WindowSnapshot(windows: [info(1, front), info(2, back)], liveIDs: [1, 2], ownWindows: [])
        XCTAssertEqual(snapshot.window(at: CGPoint(x: 300, y: 200))?.windowID, 1)
        XCTAssertEqual(snapshot.window(at: CGPoint(x: 700, y: 400))?.windowID, 2)
        XCTAssertNil(snapshot.window(at: CGPoint(x: 900, y: 900)))
    }

    func testInvisibleWindowsAreSkipped() {
        let snapshot = WindowSnapshot(windows: [info(1, front, alpha: 0.01), info(2, back)],
                                      liveIDs: [1, 2], ownWindows: [])
        XCTAssertEqual(snapshot.window(at: CGPoint(x: 300, y: 200))?.windowID, 2)
        XCTAssertNil(snapshot.window(at: CGPoint(x: 50, y: 50)))
    }

    func testOwnWindowCoversOnlyWhatIsBehindIt() {
        let own = CGRect(x: 250, y: 150, width: 100, height: 100)
        let p = CGPoint(x: 300, y: 200)
        // Own window in front of everything.
        var snapshot = WindowSnapshot(windows: [info(1, front), info(2, back)], liveIDs: [], ownWindows: [(0, own)])
        XCTAssertTrue(snapshot.isCoveredByOwnWindow(p))
        XCTAssertFalse(snapshot.isCoveredByOwnWindow(CGPoint(x: 10, y: 10)))
        // Own window between the two: window 1 is in front of it at p.
        snapshot = WindowSnapshot(windows: [info(1, front), info(2, back)], liveIDs: [], ownWindows: [(1, own)])
        XCTAssertFalse(snapshot.isCoveredByOwnWindow(p))
        // Same order, but only window 2 is under the point: own window is on top there.
        let own2 = CGRect(x: 500, y: 350, width: 100, height: 100)
        snapshot = WindowSnapshot(windows: [info(1, front), info(2, back)], liveIDs: [], ownWindows: [(1, own2)])
        XCTAssertTrue(snapshot.isCoveredByOwnWindow(CGPoint(x: 550, y: 400)))
        // Own window over the desktop.
        snapshot = WindowSnapshot(windows: [], liveIDs: [], ownWindows: [(0, own)])
        XCTAssertTrue(snapshot.isCoveredByOwnWindow(p))
    }

    func testLiveFrameOfAnUnknownWindowIsNil() {
        XCTAssertNil(WindowSystem().liveFrame(of: CGWindowID.max - 7))
    }

    func testSnapshotListsOnlyNormalWindowsOfOtherApps() {
        let snapshot = WindowSystem().snapshot()
        let own = ProcessInfo.processInfo.processIdentifier
        XCTAssertFalse(snapshot.windows.contains { $0.pid == own })
        XCTAssertTrue(snapshot.windows.allSatisfy { snapshot.liveIDs.contains($0.windowID) })
    }

    func testIsCoveredDetectsForegroundAndOwnWindows() {
        let own = CGRect(x: 250, y: 150, width: 100, height: 100)
        // Window 1 in front overlaps window 2; window 1 itself is uncovered.
        let s1 = WindowSnapshot(windows: [info(1, front), info(2, back)], liveIDs: [1, 2], ownWindows: [])
        XCTAssertFalse(s1.isCovered(front, windowID: 1))
        XCTAssertTrue(s1.isCovered(back, windowID: 2))
        // Transparent foreground window does not cover window 2.
        let s2 = WindowSnapshot(windows: [info(1, front, alpha: 0.01), info(2, back)], liveIDs: [1, 2], ownWindows: [])
        XCTAssertFalse(s2.isCovered(back, windowID: 2))
        // Own window in front covers window 1.
        let s3 = WindowSnapshot(windows: [info(1, front)], liveIDs: [1], ownWindows: [(0, own)])
        XCTAssertTrue(s3.isCovered(front, windowID: 1))
    }
}
