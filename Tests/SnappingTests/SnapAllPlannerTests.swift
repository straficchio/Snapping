import CoreGraphics
import XCTest
@testable import Snapping

final class SnapAllPlannerTests: XCTestCase {
    typealias Window = SnapAllPlanner.Window
    private let work = CGRect(x: 8, y: 33, width: 1424, height: 859)
    private let gap: CGFloat = 8
    private var zones: [CGRect] { Zones.gridZones(work: work, gap: gap) }
    private var store: TestDefaults!
    private var settings: Settings { store.settings }

    override func setUp() {
        store = TestDefaults()
        settings.gap = gap
    }

    override func tearDown() { store = nil }

    private func window(_ id: CGWindowID, _ frame: CGRect, screen: CGDirectDisplayID = 1) -> Window {
        Window(id: id, frame: frame, screenID: screen, work: work)
    }

    private func assign(_ windows: [Window]) -> [CGWindowID: CGRect] {
        let result = SnapAllPlanner.assign(windows, gap: gap, settings: settings)
        XCTAssertEqual(Set(result.map(\.id)).count, result.count)
        return Dictionary(uniqueKeysWithValues: result.map { ($0.id, $0.frame) })
    }

    func testOverlapQuality() {
        let a = CGRect(x: 0, y: 0, width: 100, height: 100)
        XCTAssertEqual(SnapAllPlanner.overlapQuality(a, a), 1)
        XCTAssertEqual(SnapAllPlanner.overlapQuality(a, CGRect(x: 200, y: 0, width: 100, height: 100)), 0)
        XCTAssertEqual(SnapAllPlanner.overlapQuality(a, CGRect(x: 50, y: 0, width: 100, height: 100)), 1.0 / 3.0, accuracy: 1e-9)
        XCTAssertEqual(SnapAllPlanner.overlapQuality(.zero, .zero), 0)
    }

    func testNoWindows() {
        XCTAssertTrue(SnapAllPlanner.assign([], gap: gap, settings: settings).isEmpty)
    }

    func testAWindowTakesTheZoneItOverlapsBest() {
        let nearLeftHalf = CGRect(x: 20, y: 50, width: 680, height: 820)
        let nearTopRightThird = CGRect(x: 980, y: 40, width: 440, height: 400)
        let result = assign([window(1, nearLeftHalf), window(2, nearTopRightThird)])
        assertRect(result[1], zones[6])    // left half, full height
        assertRect(result[2], zones[4])    // right third, top
    }

    /// Two top thirds leave the centre third free. Snap All used to give the
    /// middle window an arbitrary lower zone when both top thirds were taken.
    func testCentreWindowTakesTheCentreBetweenTwoTopThirds() {
        let leftTop = zones[1]
        let rightTop = zones[4]
        let centreWindow = CGRect(x: work.minX + work.width / 3 + gap / 2 + 20,
                                  y: work.minY + 20,
                                  width: work.width / 3 - gap - 40,
                                  height: work.height / 2 - gap / 2 - 40)
        let result = assign([window(1, leftTop), window(2, rightTop), window(3, centreWindow)])
        assertRect(result[1], leftTop)
        assertRect(result[2], rightTop)
        let centre = CGRect(x: work.minX + work.width / 3 + gap / 2,
                            y: work.minY,
                            width: work.width / 3 - gap,
                            height: work.height / 2 - gap / 2)
        assertRect(result[3], centre)
    }

    func testTheBetterMatchChoosesFirst() {
        let exact = zones[6]
        let rough = CGRect(x: 760, y: 120, width: 620, height: 640)
        for windows in [[window(1, rough), window(2, exact)], [window(2, exact), window(1, rough)]] {
            let result = assign(windows)
            assertRect(result[2], zones[6])
            let other = try? XCTUnwrap(result[1])
            XCTAssertNotNil(other)
            if let other { XCTAssertFalse(other.intersects(zones[6].insetBy(dx: 0.5, dy: 0.5))) }
        }
    }

    /// The result order is the order in which windows are moved.
    func testAssignmentsAreInOrderOfMatchQuality() {
        let exact = zones[4]                                   // right third, top
        let close = zones[1].insetBy(dx: 10, dy: 10)           // near the left third, top
        let rough = CGRect(x: 60, y: 520, width: 300, height: 300)   // loosely the left third, bottom
        let result = SnapAllPlanner.assign([window(1, rough), window(2, close), window(3, exact)],
                                           gap: gap, settings: settings)
        XCTAssertEqual(result.map(\.id), [3, 2, 1])
        assertRect(result.last?.frame, zones[2])
    }

    /// Equal matches are ordered by window ID, not by the order the window
    /// list happened to have, so a contested zone is stable. After the first
    /// window takes the zone, the second has no free zone it overlaps and
    /// stays free.
    func testEqualMatchesAreOrderedByWindowID() {
        let frame = CGRect(x: 300, y: 240, width: 600, height: 460)
        for windows in [[window(9, frame), window(3, frame)], [window(3, frame), window(9, frame)]] {
            let result = SnapAllPlanner.assign(windows, gap: gap, settings: settings)
            XCTAssertEqual(result.map(\.id), [3])
        }
    }

    func testAssignedZonesNeverOverlapAndSomeWindowsStayFree() {
        let big = work.insetBy(dx: 20, dy: 20)
        let result = assign((1...6).map { window(CGWindowID($0), big.offsetBy(dx: CGFloat($0), dy: 0)) })
        XCTAssertLessThan(result.count, 6)
        XCTAssertGreaterThan(result.count, 0)
        let frames = Array(result.values)
        for (i, a) in frames.enumerated() {
            XCTAssertTrue(work.insetBy(dx: -0.5, dy: -0.5).contains(a))
            for b in frames[(i + 1)...] {
                XCTAssertFalse(a.intersects(b.insetBy(dx: 0.5, dy: 0.5)))
            }
        }
    }

    func testOnlyALoneLargeWindowTakesTheWholeScreen() {
        let large = work.insetBy(dx: 10, dy: 10)
        assertRect(assign([window(1, large)])[1], work)
        // A normal-sized lone window is tiled.
        let normal = CGRect(x: 200, y: 200, width: 700, height: 500)
        let tiled = assign([window(1, normal)])[1]
        XCTAssertNotNil(tiled)
        XCTAssertNotEqual(tiled, work)
        // With company on the same screen the whole screen is not offered.
        let both = assign([window(1, large), window(2, normal)])
        XCTAssertNotEqual(both[1], work)
        // Another screen does not count as company.
        let separate = assign([window(1, large), window(2, large, screen: 2)])
        assertRect(separate[1], work)
        assertRect(separate[2], work)
    }
}
