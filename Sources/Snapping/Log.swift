import Foundation

/// Debug log → ~/Library/Logs/Snapping.log (and stderr).
func snapLog(_ message: String) {
    let line = "\(Date()) \(message)\n"
    FileHandle.standardError.write(Data(line.utf8))
    let url = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Logs/Snapping.log")
    if let fh = try? FileHandle(forWritingTo: url) {
        fh.seekToEndOfFile()
        fh.write(Data(line.utf8))
        try? fh.close()
    } else {
        try? Data(line.utf8).write(to: url)
    }
}