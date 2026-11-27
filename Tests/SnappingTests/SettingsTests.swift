import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Snapping

final class DragModifierTests: XCTestCase {
    func testHeldRequiresAllFlagsAndAllowsExtras() {
        let m = DragModifier.controlOption
        XCTAssertTrue(m.isHeld(in: [.maskControl, .maskAlternate]))
        XCTAssertTrue(m.isHeld(in: [.maskControl, .maskAlternate, .maskShift, .maskAlphaShift]))
        XCTAssertFalse(m.isHeld(in: [.maskControl]))
        XCTAssertFalse(m.isHeld(in: []))
    }

    func testEveryCaseHasDistinctFlagsAndLabel() {
        XCTAssertEqual(DragModifier.allCases.count, 8)
        XCTAssertEqual(Set(DragModifier.allCases.map(\.requiredFlags.rawValue)).count, 8)
        XCTAssertEqual(Set(DragModifier.allCases.map(\.label)).count, 8)
        for m in DragModifier.allCases { XCTAssertEqual(DragModifier(rawValue: m.rawValue), m) }
    }
}

final class ShortcutTests: XCTestCase {
    func testDefaults() {
        XCTAssertEqual(Shortcut.defaultSnapAll.keyCode, kVK_ANSI_S)
        XCTAssertEqual(Shortcut.defaultBringToCenter.keyCode, kVK_ANSI_T)
        XCTAssertEqual(Shortcut.defaultSnapAll.displayText, "⌃⌥⇧⌘S")
        XCTAssertEqual(Shortcut.defaultSnapAll.carbonModifiers,
                       UInt32(cmdKey | controlKey | optionKey | shiftKey))
    }

    func testCarbonModifiersFollowTheFlags() {
        let flags: NSEvent.ModifierFlags = [.command, .shift]
        let s = Shortcut(keyCode: kVK_ANSI_A, modifiers: flags.rawValue, display: "A")
        XCTAssertEqual(s.carbonModifiers, UInt32(cmdKey | shiftKey))
        XCTAssertEqual(s.displayText, "⇧⌘A")
    }
}

final class SettingsTests: XCTestCase {
    private let shortcutKeys = ["snapAll", "bringToCenter"].flatMap {
        [$0 + "KeyCode", $0 + "Modifiers", $0 + "Display"]
    }

    override func tearDown() {
        shortcutKeys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        super.tearDown()
    }

    func testFixedTuning() {
        let s = Settings()
        XCTAssertEqual(s.topEdgeBand, 50)
        XCTAssertEqual(s.splitBandFraction, 0.25)
        XCTAssertEqual(s.minWindowWidth, 200)
        XCTAssertEqual(s.minWindowHeight, 120)
        XCTAssertEqual(s.edgeBand, 5)
        XCTAssertEqual(s.snapTolerance, 10)
        XCTAssertEqual(s.titleBarBand, 30)
        XCTAssertEqual(s.centerFraction, 0.80)
    }

    func testShortcutFallsBackToTheDefaultWhenUnset() {
        shortcutKeys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        let s = Settings()
        XCTAssertEqual(s.snapAllShortcut, .defaultSnapAll)
        XCTAssertEqual(s.bringToCenterShortcut, .defaultBringToCenter)
    }

    func testShortcutRoundTripAndClear() {
        let s = Settings()
        let flags: NSEvent.ModifierFlags = [.control, .option]
        let custom = Shortcut(keyCode: kVK_ANSI_K, modifiers: flags.rawValue, display: "K")
        s.snapAllShortcut = custom
        XCTAssertEqual(s.snapAllShortcut, custom)
        s.snapAllShortcut = nil
        XCTAssertNil(s.snapAllShortcut)
        XCTAssertEqual(s.bringToCenterShortcut, .defaultBringToCenter)
    }
}
