import CoreGraphics
import XCTest
@testable import Snapping

final class SpaceBridgeTests: XCTestCase {
    func testFingerprintSpaceSurvivesAWindowOpeningOrClosing() {
        var visible: Set<CGWindowID> = [1, 2, 3, 4]
        let bridge = FingerprintSpaceBridge { visible }
        let first = bridge.currentSpace()
        XCTAssertNotNil(first)

        visible.insert(5)   // 4/5 overlap
        XCTAssertEqual(bridge.currentSpace(), first)
        visible.remove(1)   // 4/5 overlap again
        XCTAssertEqual(bridge.currentSpace(), first)
    }

    func testFingerprintSpaceAllocatesANewIdentityForADifferentWindowSet() {
        var visible: Set<CGWindowID> = [1, 2, 3]
        let bridge = FingerprintSpaceBridge { visible }
        let first = bridge.currentSpace()

        visible = [10, 11, 12]
        let second = bridge.currentSpace()
        XCTAssertNotNil(second)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(bridge.space(for: 10), second)
        XCTAssertNil(bridge.space(for: 1))
    }

    func testFingerprintSpaceReturnsNilUntilThereAreWindows() {
        var visible: Set<CGWindowID> = []
        let bridge = FingerprintSpaceBridge { visible }
        XCTAssertNil(bridge.currentSpace())
        XCTAssertTrue(bridge.spaces().isEmpty)

        visible = [7]
        XCTAssertNotNil(bridge.currentSpace())
        XCTAssertEqual(bridge.spaces().first?.isCurrent, true)

        // An empty Space has no fingerprint; it must not be attributed to the
        // Space that was just left.
        visible = []
        XCTAssertNil(bridge.currentSpace())
        XCTAssertTrue(bridge.spaces().isEmpty)

        visible = [7]
        XCTAssertNotNil(bridge.currentSpace())
    }

    func testFallbackIsNotACrossSpaceBridge() {
        let bridge = FingerprintSpaceBridge { [1] }
        XCTAssertFalse(bridge.isAvailable)
        _ = bridge.currentSpace()
        XCTAssertEqual(bridge.spaces().count, 1)
    }

    func testSimilarityIsJaccard() {
        XCTAssertEqual(FingerprintSpaceBridge.similarity([1, 2], [2, 3]), 1.0 / 3.0, accuracy: 1e-9)
        XCTAssertEqual(FingerprintSpaceBridge.similarity([1, 2], [1, 2]), 1)
        XCTAssertEqual(FingerprintSpaceBridge.similarity([], []), 0)
    }

    func testPrivateBridgeReportsTheCurrentSpaceWhenAvailable() throws {
        guard let bridge = PrivateSpaceBridge() else {
            throw XCTSkip("private Space symbols unavailable on this macOS")
        }
        guard let current = bridge.currentSpace() else {
            throw XCTSkip("no active Space reported in this environment")
        }
        let spaces = bridge.spaces()
        try XCTSkipIf(spaces.isEmpty, "no Spaces reported in this environment")
        XCTAssertTrue(spaces.contains { $0.id == current })
        XCTAssertTrue(bridge.isAvailable)
    }
}
