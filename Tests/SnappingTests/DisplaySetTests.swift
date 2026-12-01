import AppKit
import XCTest
@testable import Snapping

final class DisplaySetTests: XCTestCase {
    private func identity(
        name: String = "Built-in",
        pointSize: CGSize = CGSize(width: 1440, height: 900),
        pixelSize: CGSize = CGSize(width: 2880, height: 1800),
        vendor: UInt32 = 0x10AC,
        model: UInt32 = 0xA0A0,
        serial: UInt32 = 0,
        unit: UInt32 = 0,
        origin: CGPoint = .zero,
        isMain: Bool = true,
        rotation: Double = 0,
        mirrored: Bool = false,
        uuid: String? = nil
    ) -> DisplayIdentity {
        DisplayIdentity(name: name, pointSize: pointSize, pixelSize: pixelSize,
                        vendor: vendor, model: model, serial: serial, unit: unit,
                        origin: origin, isMain: isMain, rotation: rotation,
                        mirrored: mirrored, uuid: uuid)
    }

    func testDisplaySetKeyIgnoresEnumerationOrder() {
        let a = identity(unit: 1)
        let b = identity(name: "External", unit: 2,
                         origin: CGPoint(x: 1440, y: 0), isMain: false)
        XCTAssertEqual(DisplaySetKey([a, b]), DisplaySetKey([b, a]))
        XCTAssertEqual(DisplaySetKey([a, b]).displays, DisplaySetKey([b, a]).displays)
    }

    func testDifferentArrangementIsADifferentSet() {
        let a = identity()
        let b = identity(name: "External", unit: 2,
                         origin: CGPoint(x: 1440, y: 0), isMain: false)
        let left = identity(name: "External", unit: 2,
                            origin: CGPoint(x: -1440, y: 0), isMain: false)
        XCTAssertNotEqual(DisplaySetKey([a, b]), DisplaySetKey([a, left]))
    }

    func testDifferentNameSizeRotationOrMirroringIsADifferentSet() {
        let base = identity()
        XCTAssertNotEqual(DisplaySetKey([base]), DisplaySetKey([identity(name: "Other")]))
        XCTAssertNotEqual(DisplaySetKey([base]),
                          DisplaySetKey([identity(pointSize: CGSize(width: 1680, height: 1050))]))
        XCTAssertNotEqual(DisplaySetKey([base]), DisplaySetKey([identity(pixelSize: .zero)]))
        XCTAssertNotEqual(DisplaySetKey([base]), DisplaySetKey([identity(rotation: 90)]))
        XCTAssertNotEqual(DisplaySetKey([base]), DisplaySetKey([identity(mirrored: true)]))
    }

    func testIdenticalMonitorsWithoutSerialsAreOrderedDeterministically() {
        // Two identical monitors, no serial numbers: unit then origin decide,
        // so the key does not depend on the order NSScreen reports them in.
        let one = identity(name: "Studio Display", serial: 0, unit: 3,
                           origin: CGPoint(x: 0, y: 0), isMain: true)
        let two = identity(name: "Studio Display", serial: 0, unit: 4,
                           origin: CGPoint(x: 2560, y: 0), isMain: false)
        let keyA = DisplaySetKey([one, two])
        let keyB = DisplaySetKey([two, one])
        XCTAssertEqual(keyA, keyB)
        XCTAssertEqual(keyA.displays.map(\.unit), [3, 4])
    }

    func testDisplayLocalFrameRoundTrip() {
        let visible = CGRect(x: 100, y: 50, width: 800, height: 600)
        let global = CGRect(x: 140, y: 90, width: 300, height: 200)
        let local = DisplaySet.localFrame(global, in: visible)
        XCTAssertEqual(local, CGRect(x: 40, y: 40, width: 300, height: 200))
        XCTAssertEqual(DisplaySet.globalFrame(local, in: visible), global)
    }

    func testClampKeepsAFrameInsideTheVisibleArea() {
        let size = CGSize(width: 1000, height: 800)
        XCTAssertEqual(DisplaySet.clamped(CGRect(x: -50, y: -20, width: 500, height: 400),
                                          to: size),
                       CGRect(x: 0, y: 0, width: 500, height: 400))
        XCTAssertEqual(DisplaySet.clamped(CGRect(x: 900, y: 700, width: 400, height: 300),
                                          to: size),
                       CGRect(x: 600, y: 500, width: 400, height: 300))
        XCTAssertEqual(DisplaySet.clamped(CGRect(x: 0, y: 0, width: 1200, height: 1000),
                                          to: size),
                       CGRect(x: 0, y: 0, width: 1000, height: 800))
    }

    func testClampHandlesAnEmptyVisibleArea() {
        XCTAssertEqual(DisplaySet.clamped(CGRect(x: 10, y: 10, width: 100, height: 100),
                                          to: .zero),
                       .zero)
    }

    func testCurrentDisplaySetIsStable() {
        let first = DisplaySet.current()
        let second = DisplaySet.current()
        XCTAssertEqual(first.key, second.key)
        XCTAssertEqual(first.displays.map(\.displayID),
                       second.displays.map(\.displayID))
        for display in first.displays {
            XCTAssertEqual(DisplaySet.geometry(for: display.identity,
                                               in: second.displays)?.displayID,
                           display.displayID)
        }
    }

    func testGeometryMatchesByUUIDThenHardware() {
        let stored = identity(name: "Old name", uuid: "DISPLAY-1")
        let current = identity(name: "New name", pointSize: CGSize(width: 1920, height: 1080),
                               uuid: "DISPLAY-1")
        let display = DisplayGeometry(identity: current, displayID: 7,
                                      visible: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        XCTAssertEqual(DisplaySet.geometry(for: stored, in: [display])?.displayID, 7)

        let noUUID = identity(name: "Same", uuid: nil)
        let sameHardware = identity(name: "Same",
                                    pointSize: CGSize(width: 1920, height: 1080),
                                    uuid: "REPLACED")
        let second = DisplayGeometry(identity: sameHardware, displayID: 8,
                                     visible: CGRect(x: 0, y: 0, width: 1920, height: 1080))
        XCTAssertEqual(DisplaySet.geometry(for: noUUID, in: [second])?.displayID, 8)
        XCTAssertNil(DisplaySet.geometry(for: identity(name: "Gone"), in: [display]))
    }
}
