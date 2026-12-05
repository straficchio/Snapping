import Foundation

/// Owns the Caps Lock -> F18 HID remap while Caps Lock is the drag modifier.
///
/// `hidutil` is the supported way to write `UserKeyMapping` without root. The
/// mapping is global and per login session. Snapping saves the mappings it
/// finds, replaces the Caps Lock entry, and restores the non-Caps entries when
/// it stops owning the key. A Caps Lock mapping from another tool (Hyperkey,
/// for instance) is not restored: turning the option off gives Caps Lock back.
final class CapsLockRemap {
    struct Mapping: Equatable, Hashable {
        let source: UInt64
        let destination: UInt64
    }

    static let shared = CapsLockRemap()
    static let capsLockUsage: UInt64 = 0x700000039
    static let f18Usage: UInt64 = 0x70000006D

    /// The mappings that existed before Snapping took Caps Lock, without any
    /// Caps Lock entry of their own.
    private var saved: [Mapping] = []
    private var applied = false

    /// Mappings currently set through hidutil, deduplicated across devices.
    func currentMappings() -> [Mapping] {
        Self.parseMappings(run(["property", "--get", "UserKeyMapping"]).output)
    }

    /// Parse the plist-like output of `hidutil property --get UserKeyMapping`.
    /// Each mapping block has a destination line followed by a source line.
    static func parseMappings(_ output: String) -> [Mapping] {
        var pendingDestination: UInt64?
        var result: [Mapping] = []
        var seen = Set<Mapping>()
        for line in output.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("HIDKeyboardModifierMappingDst") {
                pendingDestination = number(after: "=", in: text)
            } else if text.hasPrefix("HIDKeyboardModifierMappingSrc") {
                guard let source = number(after: "=", in: text),
                      let destination = pendingDestination else { continue }
                let mapping = Mapping(source: source, destination: destination)
                if seen.insert(mapping).inserted { result.append(mapping) }
                pendingDestination = nil
            }
        }
        return result
    }

    private static func number(after separator: String, in line: String) -> UInt64? {
        guard let range = line.range(of: separator) else { return nil }
        let raw = line[range.upperBound...]
            .trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: ";"))
        if raw.hasPrefix("0x") { return UInt64(raw.dropFirst(2), radix: 16) }
        return UInt64(raw)
    }

    /// True when the current mappings include Snapping's Caps Lock -> F18.
    var isOurs: Bool {
        currentMappings().contains { $0.source == Self.capsLockUsage
            && $0.destination == Self.f18Usage }
    }

    /// A description of mappings that Snapping would replace, for the warning
    /// shown before taking Caps Lock over.
    func foreignMappingSummary() -> String? {
        let foreign = currentMappings().filter {
            !($0.source == Self.capsLockUsage && $0.destination == Self.f18Usage)
        }
        guard !foreign.isEmpty else { return nil }
        if let caps = foreign.first(where: { $0.source == Self.capsLockUsage }) {
            return String(format: "Caps Lock is already remapped (0x%llX → 0x%llX), probably by Hyperkey or another tool.",
                          caps.source, caps.destination)
        }
        return "\(foreign.count) other key mapping\(foreign.count == 1 ? "" : "s") already exist."
    }

    /// Take Caps Lock over. Other mappings are kept; an existing Caps Lock
    /// mapping is replaced.
    @discardableResult
    func enable() -> Bool {
        let current = currentMappings()
        if current.contains(where: {
            $0.source == Self.capsLockUsage && $0.destination == Self.f18Usage
        }) {
            // Already ours; remember any other mappings so restore keeps them.
            saved = current.filter { $0.source != Self.capsLockUsage }
            applied = true
            return true
        }
        saved = current.filter { $0.source != Self.capsLockUsage }
        let ok = write(saved + [Mapping(source: Self.capsLockUsage,
                                        destination: Self.f18Usage)])
        applied = ok
        snapLog("Caps Lock -> F18 mapping \(ok ? "applied" : "failed")")
        return ok
    }

    /// Give Caps Lock back and restore unrelated mappings. Does nothing when
    /// Snapping never owned the mapping.
    func restore() {
        guard applied || isOurs else { return }
        applied = false
        let ok = write(saved)
        saved = []
        snapLog("Caps Lock mapping \(ok ? "restored" : "restore failed")")
    }

    private func write(_ mappings: [Mapping]) -> Bool {
        let entries = mappings.map {
            String(format: "{\"HIDKeyboardModifierMappingSrc\":0x%llX,\"HIDKeyboardModifierMappingDst\":0x%llX}",
                   $0.source, $0.destination)
        }.joined(separator: ",")
        let result = run(["property", "--set", "{\"UserKeyMapping\":[\(entries)]}"])
        if result.status != 0 || !result.output.isEmpty {
            snapLog("hidutil set mapping status=\(result.status) \(result.output)")
        }
        return result.status == 0
    }

    private func run(_ arguments: [String]) -> (output: String, status: Int32) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hidutil")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            snapLog("hidutil could not start: \(error)")
            return ("", -1)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (output, process.terminationStatus)
    }
}
