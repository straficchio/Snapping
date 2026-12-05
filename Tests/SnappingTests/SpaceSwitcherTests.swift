import XCTest
@testable import Snapping

final class SpaceSwitcherTests: XCTestCase {
    private func slots(_ desktops: [Bool]) -> [SpaceSwitcher.SpaceSlot] {
        desktops.enumerated().map {
            SpaceSwitcher.SpaceSlot(id: UInt64($0.offset + 1), isDesktop: $0.element)
        }
    }

    func testNextDesktopWrapsAndSkipsFullScreenSpaces() {
        // desktop, desktop, full-screen, desktop
        let all = slots([true, true, false, true])
        XCTAssertEqual(SpaceSwitcher.nextDesktopSlot(after: 0, slots: all), 1)
        XCTAssertEqual(SpaceSwitcher.nextDesktopSlot(after: 1, slots: all), 3)
        XCTAssertEqual(SpaceSwitcher.nextDesktopSlot(after: 3, slots: all), 0)
        // Leaving a full-screen Space goes to the next desktop after it.
        XCTAssertEqual(SpaceSwitcher.nextDesktopSlot(after: 2, slots: all), 3)
    }

    func testNextDesktopFromAFullScreenSpaceAtTheEndWraps() {
        let all = slots([true, true, false])
        XCTAssertEqual(SpaceSwitcher.nextDesktopSlot(after: 2, slots: all), 0)
        XCTAssertEqual(SpaceSwitcher.nextDesktopSlot(after: 1, slots: all), 0)
    }

    func testUnknownOrNilCurrentStartsAtTheFirstDesktop() {
        let all = slots([false, true, true])
        XCTAssertEqual(SpaceSwitcher.nextDesktopSlot(after: nil, slots: all), 1)
        XCTAssertEqual(SpaceSwitcher.nextDesktopSlot(after: 99, slots: all), 1)
    }

    func testNoDesktopsDoesNothing() {
        XCTAssertNil(SpaceSwitcher.nextDesktopSlot(after: 0, slots: []))
        XCTAssertNil(SpaceSwitcher.nextDesktopSlot(after: 0, slots: slots([false, false])))
    }
}
