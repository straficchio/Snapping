import AppKit
import XCTest
@testable import Snapping

func assertRect(_ a: CGRect?, _ b: CGRect, accuracy: CGFloat = 0.001,
                file: StaticString = #filePath, line: UInt = #line) {
    guard let a else { return XCTFail("rect is nil", file: file, line: line) }
    XCTAssertEqual(a.minX, b.minX, accuracy: accuracy, "minX", file: file, line: line)
    XCTAssertEqual(a.minY, b.minY, accuracy: accuracy, "minY", file: file, line: line)
    XCTAssertEqual(a.width, b.width, accuracy: accuracy, "width", file: file, line: line)
    XCTAssertEqual(a.height, b.height, accuracy: accuracy, "height", file: file, line: line)
}

/// Settings backed by a defaults suite of their own, emptied before and after
/// each use, so tests never read or write a shared preferences domain. One
/// fixed name: the preferences daemon can leave an empty file behind, and a
/// name per run would leave one per run.
final class TestDefaults {
    static let name = "app.snapping.SnappingTests"
    let defaults: UserDefaults
    let settings: Settings

    init() {
        defaults = UserDefaults(suiteName: Self.name)!
        defaults.removePersistentDomain(forName: Self.name)
        settings = Settings(defaults: defaults)
    }

    deinit {
        defaults.removePersistentDomain(forName: Self.name)
    }
}

/// A synthetic screen and the geometry the zone code derives from it. The
/// zone logic is pure, so tests use a fixed size instead of whatever display
/// mode the machine happens to be in. Pass a larger frame to exercise the
/// dense grid.
struct ScreenFixture {
    let screenID: CGDirectDisplayID
    let visible: CGRect
    let gap: CGFloat
    let work: CGRect
    let zones: [CGRect]
    let heightCount: Int

    init(settings: Settings,
         visible: CGRect = CGRect(x: 0, y: 0, width: 1440, height: 900),
         screenID: CGDirectDisplayID = 1) throws {
        self.screenID = screenID
        self.visible = visible
        gap = settings.gap
        work = visible.insetBy(dx: gap, dy: gap)
        guard work.width > 600, work.height > 400 else { throw XCTSkip("fixture too small") }
        zones = Zones.gridZones(work: work, gap: gap)
        heightCount = Zones.heightKinds(work: work).count
    }

    /// Point at a fraction of the work area.
    func point(_ fx: CGFloat, _ fy: CGFloat) -> CGPoint {
        CGPoint(x: work.minX + fx * work.width, y: work.minY + fy * work.height)
    }

    /// Index into `Zones.gridZones`: width 0...2 (third, half, two thirds)
    /// and height 0...2 (full, top, bottom) are the standard grid; a dense
    /// fixture adds width 3...4 (quarter, three quarters) and height 3...4
    /// (top third, bottom third).
    func zone(width: Int, side: Int, height: Int) -> CGRect {
        zones[(width * 2 + side) * heightCount + height]
    }

    func tile(_ id: CGWindowID, _ frame: CGRect, placement: Placement = .tiled) -> SnapEntry {
        SnapEntry(pid: 1, windowID: id, frame: frame, originalFrame: frame,
                  screenID: screenID, placement: placement)
    }
}
