import CoreGraphics
import XCTest
@testable import Snapping

final class CenteredBorderTests: XCTestCase {
    private let frame = CGRect(x: 100, y: 200, width: 400, height: 300)

    func testFourStripsCoverTheOutline() {
        let segments = CenteredBorder.segmentFrames(for: frame)
        XCTAssertEqual(segments.count, 4)
        // Top and bottom strips include the corner arcs.
        XCTAssertTrue(segments[0].contains(CGPoint(x: frame.minX, y: frame.minY)))
        XCTAssertTrue(segments[0].contains(CGPoint(x: frame.maxX, y: frame.minY)))
        XCTAssertTrue(segments[1].contains(CGPoint(x: frame.minX, y: frame.maxY)))
        XCTAssertTrue(segments[1].contains(CGPoint(x: frame.maxX, y: frame.maxY)))
        // Left and right strips cover the straight edges.
        XCTAssertTrue(segments[2].contains(CGPoint(x: frame.minX, y: frame.midY)))
        XCTAssertTrue(segments[3].contains(CGPoint(x: frame.maxX, y: frame.midY)))
        // The middle of the window is not covered: only the border is drawn.
        for segment in segments {
            XCTAssertFalse(segment.contains(CGPoint(x: frame.midX, y: frame.midY)))
        }
    }

    func testTheOutlineIsTwoPointsClearOfTheWindow() {
        XCTAssertEqual(CenteredBorder.outlineWidth, 2)
        // Centreline 3 pt out, 2 pt line: the gap is 2 pt.
        XCTAssertEqual(CenteredBorder.outlineOffset - CenteredBorder.outlineWidth / 2, 2)
    }

    func testTheStripsIncludeTheStrokeOutsideTheFrame() {
        let segments = CenteredBorder.segmentFrames(for: frame)
        // The 2 pt stroke sits outside the frame; the strips reach past it.
        XCTAssertLessThanOrEqual(segments[2].minX, frame.minX - 2)
        XCTAssertGreaterThanOrEqual(segments[2].maxX, frame.minX + 1)
        XCTAssertGreaterThanOrEqual(segments[3].maxX, frame.maxX + 2)
        XCTAssertLessThanOrEqual(segments[0].minY, frame.minY - 2)
        XCTAssertGreaterThanOrEqual(segments[1].maxY, frame.maxY + 2)
    }
}
