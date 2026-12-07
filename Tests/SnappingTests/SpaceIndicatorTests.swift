import AppKit
import XCTest
@testable import Snapping

final class SpaceIndicatorTests: XCTestCase {
    private func space(_ id: UInt64, type: Int = 0) -> [String: Any] {
        ["id64": NSNumber(value: id),
         "ManagedSpaceID": NSNumber(value: id),
         "type": NSNumber(value: type)]
    }

    private func display(_ spaces: [[String: Any]],
                         current: UInt64?) -> [String: Any] {
        var display: [String: Any] = [
            "Spaces": spaces,
            "Display Identifier": "D",
        ]
        if let current {
            display["Current Space"] = ["id64": NSNumber(value: current)]
        }
        return display
    }

    func testNumbersDesktopsAndSkipsFullScreenSpaces() {
        let groups = SpaceOverview.groups(from: [
            display([space(10), space(11, type: 4), space(12)], current: 12),
        ])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].spaces.map(\.id), [10, 12])
        XCTAssertEqual(groups[0].spaces.map(\.number), [1, 2])
        XCTAssertEqual(groups[0].spaces.map(\.isCurrent), [false, true])
    }

    func testNumbersContinueAcrossDisplays() {
        let groups = SpaceOverview.groups(from: [
            display([space(10), space(11)], current: 10),
            display([space(20), space(21)], current: 21),
        ])
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups[0].spaces.map(\.number), [1, 2])
        XCTAssertEqual(groups[0].spaces.map(\.isCurrent), [true, false])
        XCTAssertEqual(groups[1].spaces.map(\.number), [3, 4])
        XCTAssertEqual(groups[1].spaces.map(\.isCurrent), [false, true])
    }

    func testCurrentFullScreenSpaceLeavesNoDesktopMarked() {
        let groups = SpaceOverview.groups(from: [
            display([space(10), space(11)], current: 99),
        ])
        XCTAssertEqual(groups[0].spaces.map(\.isCurrent), [false, false])
    }

    func testDisplayWithoutDesktopsIsOmitted() {
        let groups = SpaceOverview.groups(from: [
            display([space(10, type: 4)], current: 10),
            display([space(20)], current: 20),
        ])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].spaces.map(\.number), [1])
    }

    func testNoDisplaysHasNoGroups() {
        XCTAssertTrue(SpaceOverview.groups(from: []).isEmpty)
    }

    func testActiveStyleKeepsOneCurrentDesktopPerDisplay() {
        let groups = [
            MenuBarSpaceGroup(displayUUID: "A", spaces: [
                MenuBarSpace(id: 1, number: 1, isCurrent: true),
                MenuBarSpace(id: 2, number: 2, isCurrent: false),
            ]),
            MenuBarSpaceGroup(displayUUID: "B", spaces: [
                MenuBarSpace(id: 3, number: 3, isCurrent: false),
                MenuBarSpace(id: 4, number: 4, isCurrent: true),
            ]),
        ]
        let active = SpaceIndicatorImage.visibleGroups(groups, style: .active)
        XCTAssertEqual(active.count, 2)
        XCTAssertEqual(active[0].spaces.map(\.number), [1])
        XCTAssertEqual(active[1].spaces.map(\.number), [4])
        XCTAssertTrue(active.flatMap(\.spaces).allSatisfy(\.isCurrent))
    }

    func testActiveStyleOmitsADisplayWithNoCurrentDesktop() {
        let groups = [
            MenuBarSpaceGroup(displayUUID: "A", spaces: [
                MenuBarSpace(id: 1, number: 1, isCurrent: false),
            ]),
        ]
        XCTAssertTrue(SpaceIndicatorImage.visibleGroups(groups, style: .active).isEmpty)
    }

    func testIconStyleHasNoSquares() {
        let groups = [
            MenuBarSpaceGroup(displayUUID: "A", spaces: [
                MenuBarSpace(id: 1, number: 1, isCurrent: true),
            ]),
        ]
        XCTAssertTrue(SpaceIndicatorImage.visibleGroups(groups, style: .icon).isEmpty)
        XCTAssertNil(SpaceIndicatorImage.make(groups: groups, style: .icon))
    }

    private func displayGeometry(
        _ uuid: String, origin: CGPoint,
        size: CGSize = CGSize(width: 1000, height: 800)
    ) -> DisplayGeometry {
        DisplayGeometry(
            identity: DisplayIdentity(
                name: uuid, pointSize: size, pixelSize: size,
                vendor: 0, model: 0, serial: 0, unit: 0,
                origin: origin, isMain: false, rotation: 0,
                mirrored: false, uuid: uuid),
            displayID: 1, visible: .zero)
    }

    private func group(_ uuid: String, number: Int) -> MenuBarSpaceGroup {
        MenuBarSpaceGroup(displayUUID: uuid, spaces: [
            MenuBarSpace(id: UInt64(number), number: number, isCurrent: false),
        ])
    }

    func testHorizontalDisplaysReadLeftToRight() {
        let frames = [
            CGRect(x: 0, y: 0, width: 1000, height: 800),     // middle
            CGRect(x: 1000, y: 0, width: 1000, height: 800),  // right
            CGRect(x: -1000, y: 40, width: 1000, height: 800), // left, slightly lower
        ]
        XCTAssertEqual(SpaceIndicatorOrder.order(frames: frames), [2, 0, 1])
    }

    func testVerticalDisplaysReadTopToBottom() {
        let frames = [
            CGRect(x: 0, y: 1600, width: 1000, height: 800),
            CGRect(x: 0, y: 0, width: 1000, height: 800),
            CGRect(x: 40, y: 800, width: 1000, height: 800),
        ]
        XCTAssertEqual(SpaceIndicatorOrder.order(frames: frames), [1, 2, 0])
    }

    func testMixedDisplaysReadByRows() {
        let frames = [
            CGRect(x: 0, y: 800, width: 1000, height: 800),   // bottom
            CGRect(x: 1000, y: 0, width: 1000, height: 800),  // top right
            CGRect(x: 0, y: 0, width: 1000, height: 800),     // top left
        ]
        XCTAssertEqual(SpaceIndicatorOrder.order(frames: frames), [2, 1, 0])
    }

    func testDiagonalDisplaysReadTopToBottom() {
        let frames = [
            CGRect(x: 1000, y: 800, width: 1000, height: 800), // lower right
            CGRect(x: 0, y: 0, width: 1000, height: 800),      // upper left
        ]
        XCTAssertEqual(SpaceIndicatorOrder.order(frames: frames), [1, 0])
    }

    func testGroupsFollowTheDisplayArrangement() {
        let left = displayGeometry("left", origin: CGPoint(x: -1000, y: 0))
        let right = displayGeometry("right", origin: CGPoint(x: 1000, y: 0))
        let arranged = SpaceIndicatorOrder.arranged(
            [group("right", number: 3), group("left", number: 1)],
            displays: [right, left])
        XCTAssertEqual(arranged.map(\.displayUUID), ["left", "right"])
        XCTAssertEqual(arranged.flatMap(\.spaces).map(\.number), [1, 3])
    }

    func testImageAddsADisplayGapBetweenGroups() {
        let one = [MenuBarSpaceGroup(displayUUID: "A", spaces: [
            MenuBarSpace(id: 1, number: 1, isCurrent: true),
            MenuBarSpace(id: 2, number: 2, isCurrent: false),
        ])]
        let two = one + [MenuBarSpaceGroup(displayUUID: "B", spaces: [
            MenuBarSpace(id: 3, number: 3, isCurrent: true),
            MenuBarSpace(id: 4, number: 4, isCurrent: false),
        ])]
        let oneImage = SpaceIndicatorImage.make(groups: one, style: .all)
        let twoImage = SpaceIndicatorImage.make(groups: two, style: .all)
        XCTAssertNotNil(oneImage)
        XCTAssertNotNil(twoImage)
        let expected = SpaceIndicatorImage.squareSide * 2
            + SpaceIndicatorImage.squareGap
            + SpaceIndicatorImage.displayGap
        XCTAssertEqual((twoImage?.size.width ?? 0) - (oneImage?.size.width ?? 0),
                       expected, accuracy: 0.5)
    }
}
