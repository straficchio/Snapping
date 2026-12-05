import XCTest
@testable import Snapping

final class CapsLockRemapTests: XCTestCase {
    func testParsesTheHidutilOutputAndDeduplicatesDevices() {
        let output = """
        RegistryID  Key                   Value
        100000916   UserKeyMapping   (null)
        100000a82   UserKeyMapping   (
                {
                HIDKeyboardModifierMappingDst = 30064771299;
                HIDKeyboardModifierMappingSrc = 30064771129;
            }
        )
        100000a83   UserKeyMapping   (
                {
                HIDKeyboardModifierMappingDst = 30064771299;
                HIDKeyboardModifierMappingSrc = 30064771129;
            }
        )
        """
        XCTAssertEqual(CapsLockRemap.parseMappings(output), [
            CapsLockRemap.Mapping(source: 0x700000039, destination: 0x7000000E3),
        ])
    }

    func testParsesSeveralMappingsAndHexNumbers() {
        let output = """
        1   UserKeyMapping   (
                {
                HIDKeyboardModifierMappingDst = 0x7000000E3;
                HIDKeyboardModifierMappingSrc = 0x700000039;
            }
                {
                HIDKeyboardModifierMappingDst = 30064771299;
                HIDKeyboardModifierMappingSrc = 30064771129;
            }
                {
                HIDKeyboardModifierMappingDst = 0x70000006D;
                HIDKeyboardModifierMappingSrc = 30064771078;
            }
        )
        """
        XCTAssertEqual(CapsLockRemap.parseMappings(output), [
            CapsLockRemap.Mapping(source: 0x700000039, destination: 0x7000000E3),
            CapsLockRemap.Mapping(source: 0x700000006, destination: 0x70000006D),
        ])
    }

    func testNoMappings() {
        XCTAssertTrue(CapsLockRemap.parseMappings("""
        RegistryID  Key                   Value
        100000916   UserKeyMapping   (null)
        """).isEmpty)
    }
}
