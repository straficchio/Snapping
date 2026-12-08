import AppKit
import Carbon.HIToolbox
import XCTest
@testable import Snapping

final class DragModifierTests: XCTestCase {
    func testHeldRequiresAllFlagsAndAllowsExtras() {
        let m = DragModifier(flags: [.maskControl, .maskAlternate])!
        XCTAssertTrue(m.isHeld(in: [.maskControl, .maskAlternate]))
        XCTAssertTrue(m.isHeld(in: [.maskControl, .maskAlternate, .maskShift, .maskAlphaShift]))
        XCTAssertFalse(m.isHeld(in: [.maskControl]))
        XCTAssertFalse(m.isHeld(in: []))
    }

    func testStrictHeldRequiresExactlyTheSupportedFlags() {
        let m = DragModifier(flags: [.maskControl, .maskAlternate])!
        XCTAssertTrue(m.isHeld(in: [.maskControl, .maskAlternate], strict: true))
        // Unrelated bits such as Caps Lock and the non-coalesced marker do not
        // count against a strict match.
        XCTAssertTrue(m.isHeld(in: [.maskControl, .maskAlternate, .maskAlphaShift], strict: true))
        XCTAssertTrue(m.isHeld(in: [.maskControl, .maskAlternate, .maskNonCoalesced], strict: true))
        XCTAssertFalse(m.isHeld(in: [.maskControl, .maskAlternate, .maskShift], strict: true))
        XCTAssertFalse(m.isHeld(in: [.maskControl, .maskAlternate, .maskCommand], strict: true))
        XCTAssertFalse(m.isHeld(in: [.maskControl], strict: true))
        XCTAssertFalse(m.isHeld(in: [.maskControl, .maskAlternate, .maskCommand, .maskShift], strict: true))
    }

    func testNonStrictMatchingIsTheDefault() {
        let m = DragModifier(flags: .maskCommand)!
        XCTAssertTrue(m.isHeld(in: [.maskCommand, .maskShift]))
        XCTAssertTrue(m.isHeld(in: [.maskCommand, .maskShift], strict: false))
    }

    func testAnyNonEmptySupportedCombinationIsValid() {
        let all: [CGEventFlags] = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
        for mask in 1...15 {
            var flags: CGEventFlags = []
            for (index, flag) in all.enumerated() where mask & (1 << index) != 0 {
                flags.insert(flag)
            }
            XCTAssertNotNil(DragModifier(flags: flags), "\(flags)")
        }
        XCTAssertNil(DragModifier(flags: []))
        XCTAssertNil(DragModifier(flags: .maskAlphaShift))
        XCTAssertNil(DragModifier(flags: [.maskAlphaShift, .maskSecondaryFn]))
    }

    func testSymbols() {
        XCTAssertEqual(DragModifier.defaultValue.symbols, "⌘")
        let controlOption = DragModifier(flags: [.maskControl, .maskAlternate])!
        XCTAssertEqual(controlOption.symbols, "⌃⌥")
        XCTAssertTrue(controlOption.includesOption)
        XCTAssertFalse(DragModifier.defaultValue.includesOption)
        XCTAssertEqual(DragModifier(flags: [.maskCommand, .maskShift])!.symbols, "⇧⌘")
    }

    func testAnyOptionCombinationConflictsWithTheTilingAccelerator() {
        for flags: CGEventFlags in [[.maskAlternate],
                                    [.maskControl, .maskAlternate],
                                    [.maskCommand, .maskAlternate],
                                    [.maskShift, .maskAlternate],
                                    [.maskControl, .maskCommand, .maskAlternate]] {
            XCTAssertTrue(DragModifier(flags: flags)!.includesOption, "\(flags)")
        }
        XCTAssertFalse(DragModifier.defaultValue.includesOption)
    }

    func testLegacyRawValuesMapToTheSameCombination() {
        XCTAssertEqual(DragModifier(legacy: "command"), .defaultValue)
        XCTAssertEqual(DragModifier(legacy: "commandOption"),
                       DragModifier(flags: [.maskCommand, .maskAlternate]))
        XCTAssertEqual(DragModifier(legacy: "controlShift"),
                       DragModifier(flags: [.maskControl, .maskShift]))
        XCTAssertNil(DragModifier(legacy: "hyper"))
    }
}

final class SpaceIndicatorSettingsTests: XCTestCase {
    func testStyleDefaultsToIconAndPersists() {
        let store = TestDefaults()
        XCTAssertEqual(store.settings.spaceIndicatorStyle, .icon)
        store.settings.spaceIndicatorStyle = .active
        XCTAssertEqual(store.settings.spaceIndicatorStyle, .active)
        store.settings.spaceIndicatorStyle = .all
        XCTAssertEqual(store.settings.spaceIndicatorStyle, .all)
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

    func testSpecialKeysGetReadableNames() {
        XCTAssertEqual(Shortcut.displayName(for: kVK_Tab, characters: "\t"), "⇥")
        XCTAssertEqual(Shortcut.displayName(for: kVK_Tab, characters: ""), "⇥")
        XCTAssertEqual(Shortcut.displayName(for: kVK_Return, characters: "\r"), "↩")
        XCTAssertEqual(Shortcut.displayName(for: kVK_Space, characters: " "), "Space")
        XCTAssertEqual(Shortcut.displayName(for: kVK_RightArrow, characters: ""), "→")
        XCTAssertEqual(Shortcut.displayName(for: kVK_F13, characters: ""), "F13")
        XCTAssertEqual(Shortcut.displayName(for: kVK_ANSI_S, characters: "s"), "S")

        let capsTab = Shortcut(keyCode: kVK_Tab, modifiers: 0, display: "⇥", capsLock: true)
        XCTAssertEqual(capsTab.displayText, "⇪⇥")
    }

    func testModifierOnlyShortcutShowsNoKey() {
        let control = Shortcut(keyCode: Shortcut.modifierOnlyKeyCode,
                               modifiers: NSEvent.ModifierFlags.control.rawValue,
                               display: "", modifierOnly: true)
        XCTAssertEqual(control.displayText, "⌃")
        let caps = Shortcut(keyCode: Shortcut.modifierOnlyKeyCode,
                            modifiers: 0, display: "", capsLock: true,
                            modifierOnly: true)
        XCTAssertEqual(caps.displayText, "⇪")
    }

    func testCapsLockCanBeTheModifierOfAShortcut() {
        let capsOnly = Shortcut(keyCode: kVK_ANSI_S, modifiers: 0, display: "S", capsLock: true)
        XCTAssertEqual(capsOnly.displayText, "⇪S")
        XCTAssertTrue(Shortcut.isRecordable(keyCode: kVK_ANSI_S, modifiers: [], capsLock: true))
        XCTAssertFalse(Shortcut.isRecordable(keyCode: kVK_ANSI_S, modifiers: [], capsLock: false))

        let capsCommand = Shortcut(keyCode: kVK_ANSI_S,
                                   modifiers: NSEvent.ModifierFlags.command.rawValue,
                                   display: "S", capsLock: true)
        XCTAssertEqual(capsCommand.displayText, "⇪⌘S")
        XCTAssertEqual(capsCommand.carbonModifiers, UInt32(cmdKey))
    }
}

final class SettingsTests: XCTestCase {
    func testModifierOnlyNextSpaceShortcutRoundTrip() {
        let shortcut = Shortcut(keyCode: Shortcut.modifierOnlyKeyCode,
                                modifiers: NSEvent.ModifierFlags.control.rawValue,
                                display: "", modifierOnly: true)
        settings.nextSpaceShortcut = shortcut
        XCTAssertEqual(settings.nextSpaceShortcut, shortcut)
    }

    func testCapsOnlyNextSpaceShortcutRoundTrip() {
        let shortcut = Shortcut(keyCode: Shortcut.modifierOnlyKeyCode,
                                modifiers: 0, display: "", capsLock: true,
                                modifierOnly: true)
        settings.nextSpaceShortcut = shortcut
        XCTAssertEqual(settings.nextSpaceShortcut, shortcut)
    }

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
        XCTAssertEqual(settings.modifier, .defaultValue)
        XCTAssertFalse(settings.strictModifierMatching)
        XCTAssertTrue(settings.constrainTileResizeWithoutModifier)
        XCTAssertTrue(settings.snapSharedResizeToZones)
        XCTAssertTrue(settings.restoreOnUnsnap)
        XCTAssertEqual(settings.gap, 8)
        XCTAssertTrue(settings.snappingEnabled)
        XCTAssertTrue(settings.adoptWindows)
        XCTAssertEqual(settings.adoptTolerance, 4)
        XCTAssertFalse(settings.debugLogging)
        XCTAssertEqual(settings.windowMarks, .tilesAndCenter)
        XCTAssertTrue(settings.restoreDisplayLayouts)
        XCTAssertNil(settings.nextSpaceShortcut)
        XCTAssertFalse(settings.usesCapsLockModifier)
    }

    func testCapsLockCanBePartOfTheDragModifier() {
        let capsOnly = DragModifier(flags: [], capsLock: true)!
        XCTAssertTrue(capsOnly.isHeld(in: [], capsLockHeld: true))
        XCTAssertFalse(capsOnly.isHeld(in: [], capsLockHeld: false))
        XCTAssertEqual(capsOnly.symbols, "⇪")

        let capsCommand = DragModifier(flags: .maskCommand, capsLock: true)!
        XCTAssertTrue(capsCommand.isHeld(in: [.maskCommand], capsLockHeld: true))
        XCTAssertFalse(capsCommand.isHeld(in: [.maskCommand], capsLockHeld: false))
        XCTAssertFalse(capsCommand.isHeld(in: [], capsLockHeld: true))

        let command = DragModifier(flags: .maskCommand)!
        XCTAssertTrue(command.isHeld(in: [.maskCommand], capsLockHeld: true))

        settings.modifier = capsOnly
        XCTAssertEqual(settings.modifier, capsOnly)
        XCTAssertTrue(settings.usesCapsLockModifier)
        XCTAssertEqual(settings.activeModifierSymbols, "⇪")
        XCTAssertTrue(settings.isDragModifierHeld(in: [], capsLockHeld: true))
        XCTAssertFalse(settings.isDragModifierHeld(in: [], capsLockHeld: false))

        settings.modifier = .defaultValue
        XCTAssertFalse(settings.usesCapsLockModifier)
        XCTAssertTrue(settings.isDragModifierHeld(in: [.maskCommand], capsLockHeld: true))
    }

    func testNextSpaceShortcutIsOptionalAndRoundTrips() {
        let next = Shortcut(keyCode: kVK_RightArrow, modifiers: Shortcut.allModifiers, display: "→")
        settings.nextSpaceShortcut = next
        XCTAssertEqual(settings.nextSpaceShortcut, next)

        settings.nextSpaceShortcut = nil
        XCTAssertNil(settings.nextSpaceShortcut)
    }

    func testSpaceChooserDefaultsOffAndRoundTrips() {
        XCTAssertFalse(settings.spaceChooserEnabled)
        settings.spaceChooserEnabled = true
        XCTAssertTrue(settings.spaceChooserEnabled)
        settings.spaceChooserEnabled = false
        XCTAssertFalse(settings.spaceChooserEnabled)
    }

    func testWindowActionShortcutsCanBeCleared() {
        settings.snapAllShortcut = nil
        XCTAssertNil(settings.snapAllShortcut)
        settings.bringToCenterShortcut = nil
        XCTAssertNil(settings.bringToCenterShortcut)
    }

    func testStoredSpecialKeyDisplayIsRecovered() {
        defaults.set(kVK_Tab, forKey: "nextSpaceKeyCode")
        defaults.set(0, forKey: "nextSpaceModifiers")
        defaults.set("\t", forKey: "nextSpaceDisplay")
        defaults.set(true, forKey: "nextSpaceCapsLock")
        XCTAssertEqual(settings.nextSpaceShortcut?.display, "⇥")
        XCTAssertEqual(settings.nextSpaceShortcut?.displayText, "⇪⇥")
    }

    func testCapsLockShortcutRoundTripsAndMakesCapsLockNeeded() {
        let capsNext = Shortcut(keyCode: kVK_RightArrow, modifiers: 0, display: "→",
                                capsLock: true)
        settings.nextSpaceShortcut = capsNext
        XCTAssertEqual(settings.nextSpaceShortcut, capsNext)
        XCTAssertTrue(settings.hasCapsShortcut)
        XCTAssertTrue(settings.usesCapsLockModifier)

        settings.nextSpaceShortcut = nil
        XCTAssertFalse(settings.hasCapsShortcut)
        XCTAssertFalse(settings.usesCapsLockModifier)
    }

    func testDisplayLayoutSettingRoundTrip() {
        settings.restoreDisplayLayouts = false
        XCTAssertFalse(settings.restoreDisplayLayouts)
        settings.restoreDisplayLayouts = true
        XCTAssertTrue(settings.restoreDisplayLayouts)
    }

    func testWindowMarkSettingRoundTrip() {
        settings.windowMarks = .tiles
        XCTAssertEqual(settings.windowMarks, .tiles)
        settings.windowMarks = .off
        XCTAssertEqual(settings.windowMarks, .off)
        settings.windowMarks = .tilesAndCenter
        XCTAssertEqual(settings.windowMarks, .tilesAndCenter)
    }

    func testLegacyMarkerBoolMigrates() {
        let store = TestDefaults()
        store.defaults.set(false, forKey: "markTiledWindows")
        XCTAssertEqual(Settings(defaults: store.defaults).windowMarks, .off)
        store.defaults.set(true, forKey: "markTiledWindows")
        XCTAssertEqual(Settings(defaults: store.defaults).windowMarks, .tilesAndCenter)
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
        XCTAssertEqual(settings.modifier, .defaultValue)
    }

    func testSnapSharedResizeToZonesRoundTrip() {
        XCTAssertTrue(settings.snapSharedResizeToZones)
        settings.snapSharedResizeToZones = false
        XCTAssertFalse(settings.snapSharedResizeToZones)
        settings.snapSharedResizeToZones = true
        XCTAssertTrue(settings.snapSharedResizeToZones)
    }

    func testConstrainTileResizeWithoutModifierRoundTrip() {
        XCTAssertTrue(settings.constrainTileResizeWithoutModifier)
        settings.constrainTileResizeWithoutModifier = false
        XCTAssertFalse(settings.constrainTileResizeWithoutModifier)
        settings.constrainTileResizeWithoutModifier = true
        XCTAssertTrue(settings.constrainTileResizeWithoutModifier)
    }

    func testStrictModifierMatchingRoundTrip() {
        settings.modifier = DragModifier(flags: .maskCommand)!
        settings.strictModifierMatching = true
        XCTAssertTrue(settings.strictModifierMatching)
        XCTAssertTrue(settings.isDragModifierHeld(in: [.maskCommand]))
        XCTAssertFalse(settings.isDragModifierHeld(in: [.maskCommand, .maskShift]))
        settings.strictModifierMatching = false
        XCTAssertTrue(settings.isDragModifierHeld(in: [.maskCommand, .maskShift]))
    }

    func testModifierRoundTripAndLegacyStorage() {
        let custom = DragModifier(flags: [.maskControl, .maskCommand])!
        settings.modifier = custom
        XCTAssertEqual(settings.modifier, custom)
        // A value written by the old fixed list still reads.
        defaults.set("commandOption", forKey: "dragModifier")
        XCTAssertEqual(settings.modifier, DragModifier(flags: [.maskCommand, .maskAlternate]))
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
