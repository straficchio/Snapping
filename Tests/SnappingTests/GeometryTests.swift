import AppKit
import XCTest
@testable import Snapping

final class GeometryTests: XCTestCase {
    func testConversionsAreInverse() {
        let r = CGRect(x: -120, y: 37, width: 640, height: 480)
        assertRect(Geometry.toCG(Geometry.toNS(r)), r)
        assertRect(Geometry.toNS(Geometry.toCG(r)), r)
    }

    func testFlipIsAboutThePrimaryScreenHeight() {
        let h = Geometry.primaryHeight
        let r = CGRect(x: 10, y: 20, width: 300, height: 200)
        assertRect(Geometry.toNS(r), CGRect(x: 10, y: h - 220, width: 300, height: 200))
        assertRect(Geometry.toCG(r), CGRect(x: 10, y: h - 220, width: 300, height: 200))
    }

    func testPrimaryScreenMapsToCGOrigin() throws {
        guard let primary = NSScreen.screens.first else { throw XCTSkip("no screen attached") }
        let cg = Geometry.toCG(primary.frame)
        XCTAssertEqual(cg.minX, 0, accuracy: 0.001)
        XCTAssertEqual(cg.minY, 0, accuracy: 0.001)
    }

    func testScreenLookupFallsBackToNearestScreen() throws {
        guard let primary = NSScreen.screens.first else { throw XCTSkip("no screen attached") }
        let inside = Geometry.toCG(primary.frame)
        XCTAssertEqual(Geometry.screen(containing: CGPoint(x: inside.midX, y: inside.midY)), primary)
        XCTAssertNotNil(Geometry.screen(containing: CGPoint(x: 1_000_000, y: 1_000_000)))
        XCTAssertNotNil(Geometry.screen(containing: CGPoint(x: -1_000_000, y: -1_000_000)))
    }
}
