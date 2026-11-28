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

    func testRecordableCombinations() {
        XCTAssertFalse(Shortcut.isRecordable(keyCode: kVK_ANSI_A, modifiers: []))
        XCTAssertFalse(Shortcut.isRecordable(keyCode: kVK_ANSI_A, modifiers: .shift))
        XCTAssertFalse(Shortcut.isRecordable(keyCode: kVK_LeftArrow, modifiers: [.shift, .function]))
        XCTAssertFalse(Shortcut.isRecordable(keyCode: kVK_Space, modifiers: [.shift, .capsLock]))
        XCTAssertTrue(Shortcut.isRecordable(keyCode: kVK_F5, modifiers: .shift))
        XCTAssertTrue(Shortcut.isRecordable(keyCode: kVK_F13, modifiers: [.shift, .function]))
        XCTAssertTrue(Shortcut.isRecordable(keyCode: kVK_ANSI_A, modifiers: .option))
        XCTAssertTrue(Shortcut.isRecordable(keyCode: kVK_ANSI_A, modifiers: [.shift, .control]))
        XCTAssertTrue(Shortcut.isRecordable(keyCode: kVK_ANSI_S, modifiers: Shortcut.supportedModifiers))
    }

    func testCarbonModifiersFollowTheFlags() {
        let flags: NSEvent.ModifierFlags = [.command, .shift]
        let s = Shortcut(keyCode: kVK_ANSI_A, modifiers: flags.rawValue, display: "A")
        XCTAssertEqual(s.carbonModifiers, UInt32(cmdKey | shiftKey))
        XCTAssertEqual(s.displayText, "⇧⌘A")
    }
}

final class SettingsTests: XCTestCase {
    private var store: TestDefaults!
    private var settings: Settings { store.settings }
    private var defaults: UserDefaults { store.defaults }

    override func setUp() { store = TestDefaults() }
    override func tearDown() { store = nil }

    func testFixedTuning() {
        XCTAssertEqual(settings.topEdgeBand, 50)
        XCTAssertEqual(settings.splitBandFraction, 0.25)
        XCTAssertEqual(settings.minWindowWidth, 200)
        XCTAssertEqual(settings.minWindowHeight, 120)
        XCTAssertEqual(settings.edgeBand, 5)
        XCTAssertEqual(settings.snapTolerance, 10)
        XCTAssertEqual(settings.titleBarBand, 30)
        XCTAssertEqual(settings.centerFraction, 0.80)
    }

    func testRegisteredDefaults() {
        XCTAssertEqual(settings.modifier, .command)
        XCTAssertTrue(settings.restoreOnUnsnap)
        XCTAssertEqual(settings.gap, 8)
        XCTAssertFalse(settings.showZoneMap)
        XCTAssertTrue(settings.snappingEnabled)
        XCTAssertFalse(settings.snapEdgeToZones)
        XCTAssertTrue(settings.adoptWindows)
        XCTAssertEqual(settings.adoptTolerance, 4)
        XCTAssertFalse(settings.debugLogging)
        XCTAssertTrue(settings.markTiledWindows)
    }

    func testTiledMarkerSettingRoundTrip() {
        settings.markTiledWindows = false
        XCTAssertFalse(settings.markTiledWindows)
        settings.markTiledWindows = true
        XCTAssertTrue(settings.markTiledWindows)
    }

    func testDebugLoggingRoundTrip() {
        settings.debugLogging = true
        XCTAssertTrue(settings.debugLogging)
        settings.debugLogging = false
        XCTAssertFalse(settings.debugLogging)
    }

    func testAdoptionSettingsRoundTrip() {
        settings.adoptWindows = false
        XCTAssertFalse(settings.adoptWindows)
        for tolerance in [2.0, 4.0, 8.0, 12.0, 20.0] {
            settings.adoptTolerance = tolerance
            XCTAssertEqual(settings.adoptTolerance, tolerance)
        }
        defaults.set(Double.nan, forKey: "adoptTolerance")
        XCTAssertEqual(settings.adoptTolerance, 4)
    }

    func testEveryGapTheSettingsWindowOffersIsKept() {
        for gap in [0.0, 4.0, 8.0, 12.0, 16.0, 24.0] {
            settings.gap = gap
            XCTAssertEqual(settings.gap, gap)
        }
    }

    func testMalformedLengthsAreSanitised() {
        defaults.set(Double.nan, forKey: "gap")
        XCTAssertEqual(settings.gap, 8)
        defaults.set(Double.infinity, forKey: "gap")
        XCTAssertEqual(settings.gap, 8)
        defaults.set(-20.0, forKey: "gap")
        XCTAssertEqual(settings.gap, 0)
        defaults.set(1e12, forKey: "gap")
        XCTAssertEqual(settings.gap, 64)
        defaults.set("wide", forKey: "gap")
        XCTAssertEqual(settings.gap, 0)
    }

    func testUnknownModifierFallsBackToTheDefault() {
        defaults.set("hyper", forKey: "dragModifier")
        XCTAssertEqual(settings.modifier, .command)
    }

    func testShortcutFallsBackToTheDefaultWhenUnset() {
        XCTAssertEqual(settings.snapAllShortcut, .defaultSnapAll)
        XCTAssertEqual(settings.bringToCenterShortcut, .defaultBringToCenter)
    }

    func testShortcutRoundTripAndClear() {
        let flags: NSEvent.ModifierFlags = [.control, .option]
        let custom = Shortcut(keyCode: kVK_ANSI_K, modifiers: flags.rawValue, display: "K")
        settings.snapAllShortcut = custom
        XCTAssertEqual(settings.snapAllShortcut, custom)
        settings.snapAllShortcut = nil
        XCTAssertNil(settings.snapAllShortcut)
        XCTAssertEqual(settings.bringToCenterShortcut, .defaultBringToCenter)
    }

    func testMalformedShortcutsCountAsUnset() {
        func store(keyCode: Any, modifiers: Any) {
            defaults.set(keyCode, forKey: "snapAllKeyCode")
            defaults.set(modifiers, forKey: "snapAllModifiers")
            defaults.set("X", forKey: "snapAllDisplay")
        }
        let control = Int(NSEvent.ModifierFlags.control.rawValue)
        store(keyCode: kVK_ANSI_X, modifiers: -1)   // every bit set: masked to the four flags
        XCTAssertEqual(settings.snapAllShortcut?.modifiers, Shortcut.allModifiers)
        store(keyCode: kVK_ANSI_X, modifiers: 0)    // a bare key would swallow typing
        XCTAssertEqual(settings.snapAllShortcut, .defaultSnapAll)
        store(keyCode: Int.max, modifiers: control)
        XCTAssertEqual(settings.snapAllShortcut, .defaultSnapAll)
        store(keyCode: "S", modifiers: control)
        XCTAssertEqual(settings.snapAllShortcut, .defaultSnapAll)
        store(keyCode: kVK_ANSI_X, modifiers: control | (1 << 30))   // unknown bits are dropped
        XCTAssertEqual(settings.snapAllShortcut?.modifiers, NSEvent.ModifierFlags.control.rawValue)
    }

    func testStoredShortcutDisplayIsSanitised() {
        let control = Int(NSEvent.ModifierFlags.control.rawValue)
        defaults.set(kVK_ANSI_K, forKey: "snapAllKeyCode")
        defaults.set(control, forKey: "snapAllModifiers")
        defaults.set(String(repeating: "S", count: 40), forKey: "snapAllDisplay")
        XCTAssertEqual(settings.snapAllShortcut?.display, "S")        // the fallback
        defaults.set("line\nbreak", forKey: "snapAllDisplay")
        XCTAssertEqual(settings.snapAllShortcut?.display, "S")
        defaults.set("F13", forKey: "snapAllDisplay")
        XCTAssertEqual(settings.snapAllShortcut?.display, "S")
        defaults.set("Key42", forKey: "snapAllDisplay")
        XCTAssertEqual(settings.snapAllShortcut?.display, "Key42")
    }
}
