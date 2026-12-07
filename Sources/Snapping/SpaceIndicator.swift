import AppKit
import CoreGraphics
import Darwin

/// What the menu-bar item draws.
enum SpaceIndicatorStyle: String, CaseIterable {
    case icon
    case active
    case all

    var title: String {
        switch self {
        case .icon:   return "Icon"
        case .active: return "Only active"
        case .all:    return "All spaces"
        }
    }
}

/// One normal desktop as shown in the menu-bar Space indicator.
struct MenuBarSpace: Equatable {
    let id: UInt64
    /// Number macOS gives the desktop, counting normal desktops across all
    /// displays in Mission Control order.
    let number: Int
    let isCurrent: Bool
}

/// The normal desktops of one display, in Mission Control order.
struct MenuBarSpaceGroup: Equatable {
    let displayUUID: String?
    let spaces: [MenuBarSpace]
}

/// Read-only view of the managed display Spaces for the menu-bar indicator.
///
/// The private API is loaded with `dlsym`; when it is unavailable the menu bar
/// keeps the normal app icon instead.
final class SpaceOverview {
    private typealias MainConnectionFn = @convention(c) () -> Int32
    private typealias CopyManagedDisplaysFn = @convention(c) (Int32) -> Unmanaged<CFArray>?

    private let connection: Int32
    private let copyManagedDisplays: CopyManagedDisplaysFn

    init?() {
        guard let handle = dlopen(
            "/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics",
            RTLD_LAZY
        ) else { return nil }
        func symbol<T>(_ name: String, as type: T.Type) -> T? {
            guard let pointer = dlsym(handle, name) else { return nil }
            return unsafeBitCast(pointer, to: type)
        }
        guard let mainConnection = symbol("CGSMainConnectionID", as: MainConnectionFn.self),
              let copyManagedDisplays = symbol("CGSCopyManagedDisplaySpaces",
                                                as: CopyManagedDisplaysFn.self)
        else { return nil }
        let connection = mainConnection()
        guard connection != 0 else { return nil }
        self.connection = connection
        self.copyManagedDisplays = copyManagedDisplays
    }

    func groups() -> [MenuBarSpaceGroup] {
        guard let displays = copyManagedDisplays(connection)?.takeRetainedValue()
                as? [[String: Any]] else { return [] }
        return Self.groups(from: displays)
    }

    /// Number the normal desktops across all displays, skipping full-screen
    /// and Split View Spaces. Kept pure so the numbering is testable.
    static func groups(from displays: [[String: Any]]) -> [MenuBarSpaceGroup] {
        var nextNumber = 0
        return displays.compactMap { display in
            let current = (display["Current Space"] as? [String: Any])
                .flatMap(id(from:))
            var spaces: [MenuBarSpace] = []
            for raw in display["Spaces"] as? [[String: Any]] ?? [] {
                guard (raw["type"] as? NSNumber)?.intValue == 0,
                      let id = id(from: raw)
                else { continue }
                nextNumber += 1
                spaces.append(MenuBarSpace(id: id, number: nextNumber,
                                           isCurrent: id == current))
            }
            guard !spaces.isEmpty else { return nil }
            return MenuBarSpaceGroup(displayUUID: display["Display Identifier"] as? String,
                                     spaces: spaces)
        }
    }

    private static func id(from object: [String: Any]) -> UInt64? {
        (object["id64"] as? NSNumber ?? object["ManagedSpaceID"] as? NSNumber)?
            .uint64Value
    }
}

/// Orders the menu-bar Space groups by the physical display arrangement.
enum SpaceIndicatorOrder {
    /// Put the display groups in the order they are read on the desk:
    /// left-to-right for a horizontal row, top-to-bottom for a vertical
    /// stack, and rows top-to-bottom with each row left-to-right otherwise.
    static func arranged(_ groups: [MenuBarSpaceGroup],
                         displays: [DisplayGeometry]) -> [MenuBarSpaceGroup] {
        let frames = displays.map {
            CGRect(origin: $0.identity.origin, size: $0.identity.pointSize)
        }
        let order = order(frames: frames)
        var rank: [String: Int] = [:]
        for (position, displayIndex) in order.enumerated() {
            if let uuid = displays[displayIndex].identity.uuid {
                rank[uuid] = position
            }
        }
        return groups.enumerated().sorted { a, b in
            let ra = a.element.displayUUID.flatMap { rank[$0] } ?? Int.max
            let rb = b.element.displayUUID.flatMap { rank[$0] } ?? Int.max
            if ra != rb { return ra < rb }
            return a.offset < b.offset
        }.map(\.element)
    }

    /// Indices of `frames` in reading order. CG coordinates, y downward.
    static func order(frames: [CGRect]) -> [Int] {
        let indices = Array(frames.indices)
        guard indices.count > 1 else { return indices }
        let tolerance: CGFloat = 1

        let byX = indices.sorted {
            if abs(frames[$0].minX - frames[$1].minX) > 0.5 {
                return frames[$0].minX < frames[$1].minX
            }
            return frames[$0].minY < frames[$1].minY
        }
        // A horizontal row: consecutive displays are side by side and share
        // vertical extent.
        let horizontal = zip(byX, byX.dropFirst()).allSatisfy { a, b in
            frames[a].maxX <= frames[b].minX + tolerance
                && frames[a].minY < frames[b].maxY - tolerance
                && frames[b].minY < frames[a].maxY - tolerance
        }
        if horizontal { return byX }

        let byY = indices.sorted {
            if abs(frames[$0].minY - frames[$1].minY) > 0.5 {
                return frames[$0].minY < frames[$1].minY
            }
            return frames[$0].minX < frames[$1].minX
        }
        // A vertical stack: consecutive displays are above/below and share
        // horizontal extent.
        let vertical = zip(byY, byY.dropFirst()).allSatisfy { a, b in
            frames[a].maxY <= frames[b].minY + tolerance
                && frames[a].minX < frames[b].maxX - tolerance
                && frames[b].minX < frames[a].maxX - tolerance
        }
        if vertical { return byY }

        // Mixed: rows by top edge, then left to right.
        let minHeight = frames.map(\.height).min() ?? 1
        let rowTolerance = max(1, minHeight * 0.4)
        var rows: [[Int]] = []
        for index in byY {
            if let last = rows.last,
               abs(frames[index].minY - frames[last[0]].minY) <= rowTolerance {
                rows[rows.count - 1].append(index)
            } else {
                rows.append([index])
            }
        }
        return rows.flatMap { row in
            row.sorted {
                if abs(frames[$0].minX - frames[$1].minX) > 0.5 {
                    return frames[$0].minX < frames[$1].minX
                }
                return frames[$0].minY < frames[$1].minY
            }
        }
    }
}

/// Draws the Space squares as one status-item image.
enum SpaceIndicatorImage {
    // 120% of the original 12 pt square. The image stays 18 pt tall so it
    // still sits comfortably in the menu bar.
    static let squareSide: CGFloat = 14.4
    static let squareGap: CGFloat = 2.4
    static let displayGap: CGFloat = 10.8
    static let sidePadding: CGFloat = 3.6
    static let height: CGFloat = 18

    static func make(groups: [MenuBarSpaceGroup],
                     style: SpaceIndicatorStyle) -> NSImage? {
        let visible = visibleGroups(groups, style: style)
        let squares = visible.reduce(0) { $0 + $1.spaces.count }
        guard squares > 0 else { return nil }
        let withinGroups = CGFloat(max(squares - visible.count, 0)) * squareGap
        let betweenGroups = CGFloat(max(visible.count - 1, 0)) * displayGap
        let width = CGFloat(squares) * squareSide + withinGroups + betweenGroups
            + sidePadding * 2
        let size = NSSize(width: ceil(width), height: height)
        return NSImage(size: size, flipped: false) { rect in
            draw(visible, in: rect, filledCurrent: style == .all)
            return true
        }
    }

    /// "Only active" keeps the current desktop of every display; "All spaces"
    /// keeps every desktop. Icon mode has no squares.
    static func visibleGroups(_ groups: [MenuBarSpaceGroup],
                              style: SpaceIndicatorStyle) -> [MenuBarSpaceGroup] {
        switch style {
        case .icon:
            return []
        case .all:
            return groups
        case .active:
            return groups.compactMap { group in
                let current = group.spaces.filter(\.isCurrent)
                guard !current.isEmpty else { return nil }
                return MenuBarSpaceGroup(displayUUID: group.displayUUID,
                                         spaces: current)
            }
        }
    }

    static func description(for groups: [MenuBarSpaceGroup],
                            style: SpaceIndicatorStyle) -> String {
        let visible = visibleGroups(groups, style: style)
        return visible.enumerated().map { index, group in
            let spaces = group.spaces.map {
                $0.isCurrent ? "\($0.number) current" : "\($0.number)"
            }.joined(separator: ", ")
            return "Display \(index + 1): \(spaces)"
        }.joined(separator: ". ")
    }

    private static func draw(_ groups: [MenuBarSpaceGroup], in rect: NSRect,
                             filledCurrent: Bool) {
        let foreground = NSColor.labelColor
        let side = squareSide
        let y = (rect.height - side) / 2
        var x = sidePadding

        for (groupIndex, group) in groups.enumerated() {
            if groupIndex > 0 {
                let dividerX = x + displayGap / 2
                foreground.withAlphaComponent(0.25).setFill()
                NSRect(x: dividerX, y: y + 2.4, width: 1, height: side - 4.8).fill()
                x += displayGap
            }
            for (spaceIndex, space) in group.spaces.enumerated() {
                if spaceIndex > 0 { x += squareGap }
                let square = NSRect(x: x, y: y, width: side, height: side)
                let path = NSBezierPath(roundedRect: square,
                                        xRadius: 3, yRadius: 3)
                if space.isCurrent && filledCurrent {
                    NSColor.black.setFill()
                    path.fill()
                    NSColor.black.setStroke()
                    path.lineWidth = 1
                    path.stroke()
                } else {
                    foreground.setStroke()
                    path.lineWidth = 1
                    path.stroke()
                }
                let numberColor = space.isCurrent && filledCurrent
                    ? NSColor.white : foreground
                drawNumber(space.number, in: square, color: numberColor)
                x += side
            }
        }
    }

    private static func drawNumber(_ number: Int, in square: NSRect, color: NSColor) {
        let text = "\(number)" as NSString
        let fontSize: CGFloat = number < 10 ? 10 : 8.5
        let font = NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .semibold)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
        ]
        let textSize = text.size(withAttributes: attributes)
        let origin = NSPoint(x: square.midX - textSize.width / 2,
                             y: square.midY - textSize.height / 2 + 0.5)
        text.draw(at: origin, withAttributes: attributes)
    }
}
