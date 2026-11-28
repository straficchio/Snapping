import XCTest
@testable import Snapping

final class LogFileTests: XCTestCase {
    private var directory: URL!
    private var path: String { directory.appendingPathComponent("logs/test.log").path }

    override func setUp() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SnappingTests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func contents(_ path: String) -> String {
        (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
    }

    func testCreatesTheDirectoryAndAppends() {
        let log = LogFile(path: path, maxBytes: 1000, echoToStderr: false)
        log.write("one\n")
        log.write("two\n")
        XCTAssertEqual(contents(path), "one\ntwo\n")
    }

    func testAppendsToAnExistingFile() {
        LogFile(path: path, maxBytes: 1000, echoToStderr: false).write("old\n")
        LogFile(path: path, maxBytes: 1000, echoToStderr: false).write("new\n")
        XCTAssertEqual(contents(path), "old\nnew\n")
    }

    func testRotatesAboveTheLimitAndReplacesTheOldBackup() {
        let log = LogFile(path: path, maxBytes: 10, echoToStderr: false)
        log.write("0123456789A\n")
        XCTAssertEqual(contents(path + ".1"), "0123456789A\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        log.write("b\n")
        XCTAssertEqual(contents(path), "b\n")
        log.write("0123456789C\n")
        XCTAssertEqual(contents(path + ".1"), "b\n0123456789C\n")
    }

    func testRecreatesAFileDeletedUnderneath() throws {
        let log = LogFile(path: path, maxBytes: 1000, echoToStderr: false)
        log.write("one\n")
        try FileManager.default.removeItem(atPath: path)
        log.write("two\n")
        XCTAssertEqual(contents(path), "two\n")
    }

    func testAnUnwritableLocationIsIgnored() {
        let log = LogFile(path: "/dev/null/nowhere/test.log", maxBytes: 1000, echoToStderr: false)
        log.write("one\n")
        log.write("two\n")
    }
}
