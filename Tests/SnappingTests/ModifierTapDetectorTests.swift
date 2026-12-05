import AppKit
import XCTest
@testable import Snapping

final class ModifierTapDetectorTests: XCTestCase {
    func testAModifierTapCompletesOnRelease() {
        var detector = ModifierTapDetector()
        XCTAssertNil(detector.update(flags: .control, capsLock: false))
        let tap = detector.update(flags: [], capsLock: false)
        XCTAssertEqual(tap?.modifiers, .control)
        XCTAssertEqual(tap?.capsLock, false)
    }

    func testAModifierTapCombinesWhatWasHeld() {
        var detector = ModifierTapDetector()
        _ = detector.update(flags: .control, capsLock: false)
        _ = detector.update(flags: [.control, .option], capsLock: false)
        let tap = detector.update(flags: [], capsLock: false)
        XCTAssertEqual(tap?.modifiers, [.control, .option])
    }

    func testCapsLockIsPartOfTheTap() {
        var detector = ModifierTapDetector()
        _ = detector.update(flags: [], capsLock: true)
        let tap = detector.update(flags: [], capsLock: false)
        XCTAssertEqual(tap?.modifiers, [])
        XCTAssertEqual(tap?.capsLock, true)
    }

    func testCapsAndAStandardModifierWaitForTheLastRelease() {
        var detector = ModifierTapDetector()
        _ = detector.update(flags: [], capsLock: true)
        _ = detector.update(flags: .control, capsLock: true)
        XCTAssertNil(detector.update(flags: .control, capsLock: false))
        let tap = detector.update(flags: [], capsLock: false)
        XCTAssertEqual(tap?.modifiers, .control)
        XCTAssertEqual(tap?.capsLock, true)
    }

    func testUsingTheModifierCancelsTheTap() {
        var detector = ModifierTapDetector()
        _ = detector.update(flags: .command, capsLock: false)
        detector.markUsed()
        XCTAssertNil(detector.update(flags: [], capsLock: false))
    }

    func testAHoldLongerThanHalfASecondIsIgnored() {
        var detector = ModifierTapDetector()
        XCTAssertNil(detector.update(flags: .control, capsLock: false, at: 10))
        XCTAssertNil(detector.update(flags: [], capsLock: false, at: 10.6))
    }

    func testExactlyHalfASecondIsAccepted() {
        var detector = ModifierTapDetector()
        _ = detector.update(flags: .control, capsLock: false, at: 10)
        let tap = detector.update(flags: [], capsLock: false, at: 10.5)
        XCTAssertEqual(tap?.modifiers, .control)
    }

    func testANewTapWorksAfterALongHold() {
        var detector = ModifierTapDetector()
        _ = detector.update(flags: .control, capsLock: false, at: 10)
        XCTAssertNil(detector.update(flags: [], capsLock: false, at: 11))
        _ = detector.update(flags: .control, capsLock: false, at: 12)
        let tap = detector.update(flags: [], capsLock: false, at: 12.2)
        XCTAssertEqual(tap?.modifiers, .control)
    }

    func testResetDropsAPartialTap() {
        var detector = ModifierTapDetector()
        _ = detector.update(flags: .shift, capsLock: false)
        detector.reset()
        XCTAssertNil(detector.update(flags: [], capsLock: false))
    }

    func testMatchesOnlyTheRecordedModifierOnlyShortcut() {
        let tap = ModifierTapDetector.Tap(modifiers: [.control, .option], capsLock: false)
        let shortcut = Shortcut(keyCode: Shortcut.modifierOnlyKeyCode,
                                modifiers: NSEvent.ModifierFlags([.control, .option]).rawValue,
                                display: "", modifierOnly: true)
        XCTAssertTrue(ModifierTapDetector.matches(shortcut, tap: tap))
        XCTAssertFalse(ModifierTapDetector.matches(nil, tap: tap))
        XCTAssertFalse(ModifierTapDetector.matches(
            Shortcut(keyCode: 1, modifiers: NSEvent.ModifierFlags.control.rawValue,
                     display: "S"), tap: tap))
    }
}
