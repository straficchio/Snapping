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

/// The primary screen and the geometry the zone code derives from it.
struct ScreenFixture {
    let screen: NSScreen
    let screenID: CGDirectDisplayID
    let visible: CGRect
    let gap: CGFloat
    let work: CGRect
    let zones: [CGRect]

    init(settings: Settings) throws {
        guard let screen = NSScreen.screens.first else { throw XCTSkip("no screen attached") }
        self.screen = screen
        screenID = Geometry.screenNumber(of: screen)
        visible = Geometry.toCG(screen.visibleFrame)
        gap = settings.gap
        work = visible.insetBy(dx: gap, dy: gap)
        guard work.width > 600, work.height > 400 else { throw XCTSkip("screen too small") }
        zones = Zones.gridZones(work: work, gap: gap)
    }

    /// Point at a fraction of the work area.
    func point(_ fx: CGFloat, _ fy: CGFloat) -> CGPoint {
        CGPoint(x: work.minX + fx * work.width, y: work.minY + fy * work.height)
    }

    /// Index into `Zones.gridZones`: width 0...2 (third, half, two thirds),
    /// side 0...1 (left, right), height 0...2 (full, top, bottom).
    func zone(width: Int, side: Int, height: Int) -> CGRect {
        zones[width * 6 + side * 3 + height]
    }

    func tile(_ id: CGWindowID, _ frame: CGRect, placement: Placement = .tiled) -> SnapEntry {
        SnapEntry(pid: 1, windowID: id, frame: frame, originalFrame: frame,
                  screenID: screenID, placement: placement)
    }
}
