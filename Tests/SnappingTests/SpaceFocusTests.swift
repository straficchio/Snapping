import CoreGraphics
import XCTest
@testable import Snapping

final class SpaceFocusTests: XCTestCase {
    private func window(_ id: CGWindowID, pid: pid_t) -> WindowInfo {
        WindowInfo(pid: pid, windowID: id,
                   frame: CGRect(x: 0, y: 0, width: 100, height: 100),
                   ownerName: "app\(pid)")
    }

    func testRememberedWindowWins() {
        let windows = [window(1, pid: 10), window(2, pid: 20), window(3, pid: 30)]
        let target = SpaceFocus.target(onSpace: windows, remembered: 3, frontPID: 10)
        XCTAssertEqual(target?.windowID, 3)
    }

    func testRememberedWindowOnTopIsStillUsed() {
        let windows = [window(1, pid: 10), window(2, pid: 20)]
        let target = SpaceFocus.target(onSpace: windows, remembered: 1, frontPID: 10)
        XCTAssertEqual(target?.windowID, 1)
    }

    func testMissingRememberedWindowFallsBackToFrontmostOtherApp() {
        let windows = [window(1, pid: 10), window(2, pid: 20), window(3, pid: 30)]
        let target = SpaceFocus.target(onSpace: windows, remembered: 99, frontPID: 20)
        XCTAssertEqual(target?.windowID, 1)
    }

    func testAllWindowsBelongToTheFrontApp() {
        let windows = [window(1, pid: 10), window(2, pid: 10)]
        let target = SpaceFocus.target(onSpace: windows, remembered: nil, frontPID: 10)
        XCTAssertEqual(target?.windowID, 1)
    }

    func testNoWindows() {
        XCTAssertNil(SpaceFocus.target(onSpace: [], remembered: 1, frontPID: nil))
    }
}
