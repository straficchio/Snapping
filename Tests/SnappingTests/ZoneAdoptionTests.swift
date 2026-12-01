import CoreGraphics
import XCTest
@testable import Snapping

final class ZoneAdoptionTests: XCTestCase {
    private let work = CGRect(x: 8, y: 33, width: 1424, height: 859)
    private var zones: [CGRect] { Zones.gridZones(work: work, gap: 8) }

    private func window(_ id: CGWindowID, _ frame: CGRect,
                        screen: CGDirectDisplayID = 1) -> ZoneAdoption.Window {
        ZoneAdoption.Window(id: id, frame: frame, screenID: screen, zones: zones)
    }

    func testAnExactZoneMatches() {
        let leftHalf = zones[6]
        XCTAssertEqual(ZoneAdoption.zone(for: leftHalf, zones: zones, tolerance: 0)?.zone, leftHalf)
    }

    func testWithinTheMarginMatchesAndOutsideDoesNot() {
        let zone = zones[6]
        let nudged = zone.insetBy(dx: 3, dy: 3)      // 3 pt in from every edge
        XCTAssertEqual(ZoneAdoption.zone(for: nudged, zones: zones, tolerance: 8)?.zone, zone)
        XCTAssertNil(ZoneAdoption.zone(for: nudged, zones: zones, tolerance: 2))
        // A shift moves two edges out, both count.
        let shifted = zone.offsetBy(dx: 9, dy: 0)
        XCTAssertNil(ZoneAdoption.zone(for: shifted, zones: zones, tolerance: 8))
    }

    /// Inside a zone is not on it: changing the size is not snapping.
    func testAWindowInsideAZoneIsNotOnIt() {
        let small = zones[6].insetBy(dx: 50, dy: 50)
        XCTAssertNil(ZoneAdoption.zone(for: small, zones: zones, tolerance: 8))
    }

    func testTheClosestZoneWins() {
        let a = CGRect(x: 0, y: 0, width: 100, height: 100)
        let b = a.offsetBy(dx: 6, dy: 0)
        let frame = a.offsetBy(dx: 2, dy: 0)   // 2 from a, 4 from b
        XCTAssertEqual(ZoneAdoption.zone(for: frame, zones: [b, a], tolerance: 8)?.zone, a)
    }

    func testEachWindowTakesItsOwnZone() {
        let result = ZoneAdoption.assign(
            [window(1, zones[0]), window(2, zones[9])], tolerance: 8)
        XCTAssertEqual(Set(result.map(\.id)), [1, 2])
        XCTAssertEqual(result.first(where: { $0.id == 1 })?.frame, zones[0])
        XCTAssertEqual(result.first(where: { $0.id == 2 })?.frame, zones[9])
    }

    /// One zone, two windows: only the closer one is adopted.
    func testAContestedZoneGoesToTheCloserWindow() {
        let zone = zones[6]
        let exact = window(1, zone)
        let near = window(2, zone.insetBy(dx: 3, dy: 3))
        for order in [[exact, near], [near, exact]] {
            let result = ZoneAdoption.assign(order, tolerance: 8)
            XCTAssertEqual(result.map(\.id), [1])
        }
    }

    func testWindowsOffAnyZoneAreLeftAlone() {
        let loose = CGRect(x: 300, y: 200, width: 500, height: 400)
        XCTAssertTrue(ZoneAdoption.assign([window(1, loose)], tolerance: 8).isEmpty)
    }

    /// The fill-screen target counts as a zone: a maximized window is already
    /// where dropping it at the menu bar would put it.
    func testTheFillScreenZoneIsAZoneToo() {
        let frame = work.insetBy(dx: 2, dy: 2)
        XCTAssertEqual(ZoneAdoption.zone(for: frame, zones: zones + [work], tolerance: 8)?.zone, work)
        XCTAssertNil(ZoneAdoption.zone(for: frame, zones: zones, tolerance: 8))
    }

    func testTheSameZoneOnAnotherScreenIsNotContested() {
        let zone = zones[6]
        let result = ZoneAdoption.assign([window(1, zone, screen: 1),
                                          window(2, zone, screen: 2)], tolerance: 8)
        XCTAssertEqual(Set(result.map(\.id)), [1, 2])
    }

    func testAZoneOccupiedByATiledWindowIsNotAdopted() {
        let zone = zones[6]
        let near = window(1, zone.insetBy(dx: 2, dy: 2))
        XCTAssertTrue(ZoneAdoption.assign([near], tolerance: 8,
                                          occupied: [1: [zone]]).isEmpty)
        XCTAssertEqual(ZoneAdoption.assign([near], tolerance: 8,
                                           occupied: [2: [zone]]).map(\.id), [1])
    }
}
