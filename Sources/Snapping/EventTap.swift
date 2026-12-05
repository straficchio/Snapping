import AppKit
import CoreGraphics

/// Session event tap. We use an *active* tap so we can swallow the events
/// of interactions we drive ourselves (edge resizes, modifier-double-click),
/// suppressing the native resize/zoom that would otherwise fight us. All other
/// events pass through untouched: normal window moves stay native.
final class EventTap {
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    /// Return true to consume the event (native handling suppressed).
    private let onEvent: (CGEventType, CGEvent) -> Bool
    /// Called after the system disabled the tap, which means events were missed.
    private let onInterrupted: () -> Void

    init(onEvent: @escaping (CGEventType, CGEvent) -> Bool, onInterrupted: @escaping () -> Void) {
        self.onEvent = onEvent
        self.onInterrupted = onInterrupted
    }

    var isRunning: Bool { tap != nil }

    /// False when the tap exists but the system has switched it off.
    var isEnabled: Bool { tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }

    @discardableResult
    func start() -> Bool {
        stop()
        let types: [CGEventType] = [.leftMouseDown, .leftMouseDragged, .leftMouseUp,
                                    .flagsChanged, .keyDown, .keyUp]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let me = Unmanaged<EventTap>.fromOpaque(refcon).takeUnretainedValue()
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    me.reenable()
                    me.onInterrupted()
                    return Unmanaged.passUnretained(event)
                }
                if me.onEvent(type, event) {
                    return nil
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: refcon
        ) else {
            return false
        }
        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            // Guarantee no further callbacks before the port can be released.
            CFMachPortInvalidate(tap)
        }
        runLoopSource = nil
        tap = nil
    }

    /// An active tap without Accessibility permission can block input for the
    /// whole session, so it is only switched back on while trusted.
    func reenable() {
        guard AXIsProcessTrusted(), let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: true)
    }
}
