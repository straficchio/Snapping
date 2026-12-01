import AppKit
import ColorSync
import CoreGraphics

/// One display as it takes part in the display-set signature.
///
/// Two identities are equal only when the hardware, the resolution, the
/// rotation/mirroring state and the place in the arrangement all match. The
/// display set is a set: the order in which `NSScreen` lists the displays does
/// not matter, `DisplaySetKey` canonicalizes it.
struct DisplayIdentity: Hashable {
    let name: String
    let pointSize: CGSize
    let pixelSize: CGSize
    let vendor: UInt32
    let model: UInt32
    let serial: UInt32
    let unit: UInt32
    /// Origin in CG coordinates, relative to the menu-bar display.
    let origin: CGPoint
    let isMain: Bool
    let rotation: Double
    let mirrored: Bool
    /// Stable UUID of the display, when ColorSync reports one.
    let uuid: String?

    /// True when this is the same piece of hardware: same name and same
    /// vendor/model/serial/unit tuple. Used as a last-resort match when the
    /// display set key has already established the arrangement.
    func isSameHardware(as other: DisplayIdentity) -> Bool {
        name == other.name
            && vendor == other.vendor
            && model == other.model
            && serial == other.serial
            && unit == other.unit
    }

    /// Canonical order for a display set. Identical monitors without serial
    /// numbers are told apart by unit, then by their place in the arrangement.
    static func canonicalOrder(_ a: DisplayIdentity, _ b: DisplayIdentity) -> Bool {
        func ordered(_ x: DisplayIdentity, _ y: DisplayIdentity) -> ComparisonResult {
            if x.name != y.name { return x.name < y.name ? .orderedAscending : .orderedDescending }
            if x.vendor != y.vendor { return x.vendor < y.vendor ? .orderedAscending : .orderedDescending }
            if x.model != y.model { return x.model < y.model ? .orderedAscending : .orderedDescending }
            if x.serial != y.serial { return x.serial < y.serial ? .orderedAscending : .orderedDescending }
            if x.unit != y.unit { return x.unit < y.unit ? .orderedAscending : .orderedDescending }
            if x.pointSize != y.pointSize {
                return x.pointSize.width != y.pointSize.width
                    ? (x.pointSize.width < y.pointSize.width ? .orderedAscending : .orderedDescending)
                    : (x.pointSize.height < y.pointSize.height ? .orderedAscending : .orderedDescending)
            }
            if x.pixelSize != y.pixelSize {
                return x.pixelSize.width != y.pixelSize.width
                    ? (x.pixelSize.width < y.pixelSize.width ? .orderedAscending : .orderedDescending)
                    : (x.pixelSize.height < y.pixelSize.height ? .orderedAscending : .orderedDescending)
            }
            if x.origin != y.origin {
                return x.origin.x != y.origin.x
                    ? (x.origin.x < y.origin.x ? .orderedAscending : .orderedDescending)
                    : (x.origin.y < y.origin.y ? .orderedAscending : .orderedDescending)
            }
            if x.isMain != y.isMain { return x.isMain ? .orderedAscending : .orderedDescending }
            if x.rotation != y.rotation { return x.rotation < y.rotation ? .orderedAscending : .orderedDescending }
            if x.mirrored != y.mirrored { return x.mirrored ? .orderedAscending : .orderedDescending }
            switch (x.uuid, y.uuid) {
            case let (a?, b?): return a < b ? .orderedAscending : (a == b ? .orderedSame : .orderedDescending)
            case (nil, _?): return .orderedAscending
            case (_?, nil): return .orderedDescending
            case (nil, nil): return .orderedSame
            }
        }
        return ordered(a, b) == .orderedAscending
    }
}

/// Signature of a display arrangement. Built from a canonical, sorted list of
/// identities, so the same displays in the same arrangement always produce an
/// equal key, whatever order the system enumerates them in.
struct DisplaySetKey: Hashable {
    let displays: [DisplayIdentity]

    init(_ displays: [DisplayIdentity]) {
        self.displays = displays.sorted(by: DisplayIdentity.canonicalOrder)
    }

    /// Compact form for the debug log.
    var summary: String {
        displays.map {
            let size = "\(Int($0.pointSize.width))x\(Int($0.pointSize.height))"
            let origin = "\(Int($0.origin.x)),\(Int($0.origin.y))"
            return "\($0.name) \(size)@\(origin) unit=\($0.unit) \($0.uuid ?? "-")"
        }.joined(separator: " | ")
    }
}

/// A display as it exists now: its identity and the visible area used to turn
/// stored display-local frames back into global ones.
struct DisplayGeometry: Equatable {
    let identity: DisplayIdentity
    let displayID: CGDirectDisplayID
    /// Visible frame in CG coordinates, excluding the menu bar and the Dock.
    let visible: CGRect
}

enum DisplaySet {
    /// The current displays, sorted canonically, and their visible areas.
    static func current() -> (key: DisplaySetKey, displays: [DisplayGeometry]) {
        let primaryID = CGMainDisplayID()
        let primaryBounds = CGDisplayBounds(primaryID)
        let screens = NSScreen.screens
        let identities = screens.map {
            identity(for: $0, primaryID: primaryID, primaryBounds: primaryBounds)
        }
        let displays = zip(screens, identities).map {
            DisplayGeometry(identity: $0.1,
                            displayID: Geometry.screenNumber(of: $0.0),
                            visible: Geometry.toCG($0.0.visibleFrame))
        }
        return (DisplaySetKey(identities), displays)
    }

    static func identity(for screen: NSScreen, primaryID: CGDirectDisplayID,
                         primaryBounds: CGRect) -> DisplayIdentity {
        let id = Geometry.screenNumber(of: screen)
        let bounds = CGDisplayBounds(id)
        var uuid: String?
        if let ref = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() {
            uuid = CFUUIDCreateString(nil, ref) as String?
        }
        return DisplayIdentity(
            name: screen.localizedName,
            pointSize: screen.frame.size,
            pixelSize: CGSize(width: CGFloat(CGDisplayPixelsWide(id)),
                              height: CGFloat(CGDisplayPixelsHigh(id))),
            vendor: CGDisplayVendorNumber(id),
            model: CGDisplayModelNumber(id),
            serial: CGDisplaySerialNumber(id),
            unit: CGDisplayUnitNumber(id),
            origin: CGPoint(x: bounds.minX - primaryBounds.minX,
                            y: bounds.minY - primaryBounds.minY),
            isMain: id == primaryID,
            rotation: CGDisplayRotation(id),
            mirrored: CGDisplayIsInMirrorSet(id) != 0,
            uuid: uuid
        )
    }

    /// A stored global frame as display-local coordinates: relative to the
    /// display's visible frame, so a Dock/menu-bar change can be clamped.
    static func localFrame(_ global: CGRect, in visible: CGRect) -> CGRect {
        CGRect(x: global.minX - visible.minX, y: global.minY - visible.minY,
               width: global.width, height: global.height)
    }

    /// A display-local frame back in the global CG coordinate space.
    static func globalFrame(_ local: CGRect, in visible: CGRect) -> CGRect {
        CGRect(x: local.minX + visible.minX, y: local.minY + visible.minY,
               width: local.width, height: local.height)
    }

    /// Keep a display-local frame inside a visible area whose size may have
    /// changed since it was recorded. The size is only reduced when it no
    /// longer fits; the origin is moved in from the edges.
    static func clamped(_ local: CGRect, to visibleSize: CGSize) -> CGRect {
        let width = min(max(local.width, 0), max(visibleSize.width, 0))
        let height = min(max(local.height, 0), max(visibleSize.height, 0))
        let x = min(max(local.minX, 0), max(visibleSize.width - width, 0))
        let y = min(max(local.minY, 0), max(visibleSize.height - height, 0))
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// The current display a stored identity belongs to. The set key already
    /// makes the arrangement exact; the UUID and hardware fallbacks cover a
    /// key that was rebuilt after a Space/identity quirk.
    static func geometry(for identity: DisplayIdentity,
                         in displays: [DisplayGeometry]) -> DisplayGeometry? {
        if let exact = displays.first(where: { $0.identity == identity }) { return exact }
        if let uuid = identity.uuid,
           let match = displays.first(where: { $0.identity.uuid == uuid }) { return match }
        return displays.first { $0.identity.isSameHardware(as: identity) }
    }
}
