import Foundation

/// Debug log → ~/Library/Logs/Snapping.log. Off unless the user enables
/// "Enable logging" in Settings: the log records clicks and window moves,
/// so it is only written while someone is diagnosing a problem.
func snapLog(_ message: @autoclosure () -> String) {
    guard Settings.shared.debugLogging else { return }
    LogFile.shared.write("\(Date()) \(message())\n")
}

/// Appends through one descriptor kept open, because this is called from the
/// event tap callback. The file is rotated to Snapping.log.1 above `maxBytes`.
/// Plain POSIX calls: nothing here can raise an exception.
final class LogFile {
    static let shared = LogFile(path: NSHomeDirectory() + "/Library/Logs/Snapping.log",
                                maxBytes: 1_000_000, echoToStderr: true)

    private let path: String
    private let maxBytes: off_t
    private let echoToStderr: Bool
    private let lock = NSLock()
    private var fd: Int32 = -1
    private var size: off_t = 0
    private var retryAfter: TimeInterval = 0

    /// A pipe or socket on stderr can block the write or kill the process.
    private let stderrIsSafe: Bool = {
        var info = stat()
        guard fstat(STDERR_FILENO, &info) == 0 else { return false }
        let type = info.st_mode & S_IFMT
        return type != S_IFIFO && type != S_IFSOCK
    }()

    init(path: String, maxBytes: off_t, echoToStderr: Bool) {
        self.path = path
        self.maxBytes = maxBytes
        self.echoToStderr = echoToStderr
    }

    deinit { closeFile() }

    func write(_ line: String) {
        lock.lock()
        defer { lock.unlock() }
        let bytes = Array(line.utf8)
        if echoToStderr, stderrIsSafe { _ = Darwin.write(STDERR_FILENO, bytes, bytes.count) }
        guard openIfNeeded() else { return }
        let written = Darwin.write(fd, bytes, bytes.count)
        guard written >= 0 else { closeFile(); return }
        size += off_t(written)
        if size > maxBytes { rotate() }
    }

    private func openIfNeeded() -> Bool {
        if fd >= 0 {
            // Deleted by someone else: writes would go to a file with no name.
            var info = stat()
            if fstat(fd, &info) == 0, info.st_nlink > 0 { return true }
            closeFile()
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= retryAfter else { return false }
        let directory = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        fd = open(path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o644)
        guard fd >= 0 else {
            retryAfter = now + 60
            return false
        }
        var info = stat()
        size = fstat(fd, &info) == 0 ? info.st_size : 0
        return true
    }

    private func closeFile() {
        if fd >= 0 { close(fd) }
        fd = -1
        size = 0
    }

    private func rotate() {
        if rename(path, path + ".1") != 0 { ftruncate(fd, 0) }
        closeFile()
    }
}
