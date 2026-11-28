import AppKit

/// The modifier-interaction state machine.
///
/// Body drag (native move passes through):
///   modifier held → zone preview; release on a zone → snap / split / swap /
///   takeover. Modifier released mid-drag → cancel; tiled window dragged
///   without modifier → restore pre-snap frame under the cursor (if enabled).
///
/// Edge drag (native resize suppressed, we drive frames live via AX):
///   tiled window    → constrained resize: the shared grid line(s) move and
///                     every window touching them resizes. Corners move two
///                     lines at once.
///   centered window → resize about a fixed center.
///   free window     → the dragged edge(s) follow the highlighted zone's edges.
///
/// Modifier-double-click on a title bar:
///   tiled or free → free size, centered on screen.
///   centered      → restore the exact original position and size.
final class DragProcessor {
    enum Edge: Hashable {
        case left, right, top, bottom
        var isHorizontal: Bool { self == .left || self == .right }
        var opposite: Edge {
            switch self {
            case .left: return .right
            case .right: return .left
            case .top: return .bottom
            case .bottom: return .top
            }
        }
    }

    private enum Mode {
        case idle
        case body
        case passthrough
        case constrainedResize(edges: [Edge], startFrames: [CGWindowID: CGRect],
                               neighborsByEdge: [Edge: [CGWindowID]],
                               alliesByEdge: [Edge: [CGWindowID]],
                               emptyTargets: [Edge: CGRect],
                               startMouse: CGPoint, work: CGRect)
        case centerResize(edges: [Edge], startFrame: CGRect, startMouse: CGPoint, work: CGRect)
        case zoneEdgeResize(edges: [Edge], startFrame: CGRect)
        /// The press was swallowed and the interaction is over: keep
        /// swallowing until the button is released.
        case swallowing
    }

    /// True when the mouse down of the current press was swallowed, so every
    /// later event of the press must be swallowed too.
    private var pressIsSwallowed: Bool {
        switch mode {
        case .constrainedResize, .centerResize, .zoneEdgeResize, .swallowing: return true
        case .idle, .body, .passthrough: return false
        }
    }

    private let settings = Settings.shared
    private let windows = WindowSystem()
    private let layout = SnapLayout()
    private let hud = PreviewHUD()
    private let zoneMap = ZoneMapOverlay()
    // One tap instance for the lifetime of the processor: the tap callback
    // holds an unretained pointer to it, so it must never be deallocated
    // while a mach-port callback could still be in flight.
    private lazy var tap: EventTap = EventTap(
        onEvent: { [weak self] type, event in self?.handle(type: type, event: event) ?? false },
        onInterrupted: { [weak self] in self?.tapWasInterrupted() }
    )

    // Per-drag state
    private var target: WindowInfo?
    private var targetAX: AXUIElement?
    private var startLocation: CGPoint = .zero
    private var dragActive = false
    private var restoredThisDrag = false
    /// Set once the window server has shown the target away from its mouse
    /// down frame during this press: it is the window that is being dragged.
    private var windowDragged = false
    /// The entry removed by a detach during this drag, so a snap later in the
    /// same drag keeps the real pre-snap frame.
    private var detachedEntry: SnapEntry?
    /// Windows whose app did not answer during this press; left alone until
    /// the next one.
    private var unresponsive: Set<CGWindowID> = []
    private var missedFrames: [CGWindowID: CGRect] = [:]
    /// The edge and empty zone highlighted by the last drag event of a
    /// constrained resize; applied on release.
    private var expansion: (edge: Edge, void: CGRect)?
    /// Resize events are applied one at a time, see `postponeResize`.
    private var resizeQuietUntil: TimeInterval = 0
    private var postponedResize: (location: CGPoint, flags: CGEventFlags)?
    private var resizeFlush: Timer?
    /// A drag event with the modifier came before the window had moved.
    private var previewWithheld = false
    private var candidate: SnapCandidate?
    private var mode: Mode = .idle
    private var lastClick: (time: TimeInterval, point: CGPoint, windowID: CGWindowID?)?
    private var lastEdgeClick: (time: TimeInterval, point: CGPoint, windowID: CGWindowID, edge: Edge)?

    private let dragStartDistance: CGFloat = 4

    func start() -> Bool {
        abandonPress()
        windows.applyMessagingTimeout()
        return tap.start()
    }

    func stop() {
        tap.stop()
        abandonPress()
    }

    /// Master switch from the menu: enable or fully disable snapping.
    func setEnabled(_ enabled: Bool) {
        if enabled {
            _ = start()
        } else {
            stop()
        }
    }

    /// Center (or un-center) the window focused in the frontmost app.
    func bringFocusedWindowToCenter() {
        guard settings.snappingEnabled, commandsAllowed("bring to center") else { return }
        guard let info = windows.focusedWindow() else {
            snapLog("bring to center: no focused window")
            return
        }
        if let entry = layout.entries[info.windowID] {
            if entry.placement == .centered {
                restoreExact(entry)
            } else {
                centerWindow(entry)
            }
        } else {
            centerFreeWindow(info)
        }
    }

    var isRunning: Bool { tap.isRunning }
    var isTapEnabled: Bool { tap.isEnabled }

    func resumeTap() {
        tap.reenable()
        tapWasInterrupted()
    }

    /// The tap was off for a moment and events were missed. A press whose
    /// mouse down was swallowed goes on if the button is still physically
    /// down and no mouse down went past the tap meanwhile. The session's
    /// button state tells: it never shows a swallowed mouse down, so if it
    /// shows the button down, the user pressed again unseen and an app was
    /// sent that mouse down. Swallowing the rest would leave the app waiting
    /// for a mouse up. A press that was not swallowed cannot be told from a
    /// new one: it ends. (The event counters are no use here: they lag by up
    /// to half a second.)
    private func tapWasInterrupted() {
        if case .idle = mode { return }
        let down = CGEventSource.buttonState(.hidSystemState, button: .left)
        let passedOn = CGEventSource.buttonState(.combinedSessionState, button: .left)
        let held = pressIsSwallowed && down && !passedOn
        snapLog("event tap interrupted, press \(held ? "continues" : "abandoned") "
                + "(swallowed: \(pressIsSwallowed), button down: \(down), "
                + "a mouse down passed on: \(passedOn))")
        guard held else {
            abandonPress()
            return
        }
        // The modifier may have been released unseen: that cancels a resize.
        flagsChanged(flags: CGEventSource.flagsState(.combinedSessionState))
    }

    /// End a press that will not get its mouse up. Windows skipped during a
    /// resize still get the last frame meant for them.
    private func abandonPress() {
        if !missedFrames.isEmpty { settleMissedFrames() }
        // A tile dragged away is out of reach of later events: forget its place.
        if case .body = mode, let target, layout.entries[target.windowID] != nil,
           let (moved, resized) = displacement(of: target), moved || resized {
            layout.remove(target.windowID)
        }
        resetDrag()
    }

    /// Commands are ignored while the mouse button is down: they would act on
    /// windows the press in progress is still using.
    private func commandsAllowed(_ name: String) -> Bool {
        if case .idle = mode { return true }
        snapLog("\(name): ignored, a press is in progress")
        return false
    }

    // MARK: Events

    private var sawFirstEvent = false

    private func handle(type: CGEventType, event: CGEvent) -> Bool {
        guard settings.snappingEnabled else { return false }
        if !sawFirstEvent {
            sawFirstEvent = true
            snapLog("first event received (type \(type.rawValue)) — tap is delivering")
        }
        let location = event.location
        let flags = event.flags
        switch type {
        case .leftMouseDown:
            // A mouse down that waited for its answer (event times are on the
            // uptime clock) may have gone on to an app meanwhile. The session's
            // button state tells, see `tapWasInterrupted`: then it is the app's.
            let age = ProcessInfo.processInfo.systemUptime - TimeInterval(event.timestamp) / 1_000_000_000
            if age > 0.25, age < 60 {
                let passedOn = CGEventSource.buttonState(.combinedSessionState, button: .left)
                snapLog(String(format: "mouse down %.2f s old, a mouse down passed on: \(passedOn)", age))
                if passedOn {
                    abandonPress()
                    mode = .passthrough
                    return false
                }
            }
            return mouseDown(at: location, flags: flags)
        case .leftMouseDragged:
            return mouseDragged(to: location, flags: flags)
        case .leftMouseUp:
            return mouseUp(at: location, flags: flags)
        case .flagsChanged:
            flagsChanged(flags: flags)
            return false
        default:
            return false
        }
    }

    // MARK: Mouse down

    private func mouseDown(at location: CGPoint, flags: CGEventFlags) -> Bool {
        if !missedFrames.isEmpty { settleMissedFrames() }   // the last mouse up never came
        let snapshot = windows.snapshot()
        target = snapshot.window(at: location)
        targetAX = nil
        startLocation = location
        dragActive = false
        restoredThisDrag = false
        windowDragged = false
        previewWithheld = false
        detachedEntry = nil
        unresponsive.removeAll()
        missedFrames.removeAll()
        dropPostponedResize()
        expansion = nil
        candidate = nil
        mode = .idle
        // A press over no window prunes only with the modifier, where a seam
        // press may be about to use the layout.
        if !layout.entries.isEmpty, target != nil || settings.modifier.isHeld(in: flags) {
            layout.prune(liveIDs: snapshot.liveIDs)
        }
        windows.pruneCache(liveIDs: snapshot.liveIDs)
        // A press on one of our own windows must not act on the window beneath.
        if snapshot.isCoveredByOwnWindow(location) {
            target = nil
            lastClick = nil
            mode = .passthrough
            return false
        }
        snapLog("mouseDown at (\(Int(location.x)), \(Int(location.y))) target=\(target.map { "\($0.ownerName)#\($0.windowID)" } ?? "nil")")

        let modifierHeld = settings.modifier.isHeld(in: flags)

        // Modifier-double-click on a title bar (but not on an edge — an edge
        // double-click snaps the boundary instead, see below).
        let now = ProcessInfo.processInfo.systemUptime
        let titleBarHit = target.map {
            location.y - $0.frame.minY <= settings.titleBarBand &&
            edgeHits(in: $0.frame, at: location, band: settings.edgeBand).isEmpty
        } ?? false
        if modifierHeld, let target,
           let last = lastClick,
           now - last.time < NSEvent.doubleClickInterval,
           hypot(location.x - last.point.x, location.y - last.point.y) < 5,
           last.windowID == target.windowID,
           titleBarHit {
            if let entry = layout.entries[target.windowID], entry.placement == .centered {
                restoreExact(entry)
            } else if let entry = layout.entries[target.windowID] {
                centerWindow(entry)
            } else {
                centerFreeWindow(target)
            }
            lastClick = nil
            lastEdgeClick = nil
            mode = .swallowing
            return true   // swallow: suppress the native double-click zoom
        }
        lastClick = (now, location, target?.windowID)

        // Modifier pressed on (or near) a window edge → a resize mode.
        if modifierHeld {
            var edges = target.map { edgeHits(in: $0.frame, at: location, band: settings.edgeBand) } ?? []
            if edges.isEmpty, let (info, nearEdges) = nearestResizeTarget(at: location, in: snapshot) {
                // The point fell in a gap seam between tiles or just outside a
                // frame: adopt the nearest window edge instead.
                target = info
                targetAX = nil
                edges = nearEdges
            }
            if let target, !edges.isEmpty {
                let live = startFrame(of: target.windowID, ax: axElement(for: target), fallback: target.frame)
                let work = workArea(around: live)
                let nearest = edges.min { edgeDistance(live, edge: $0, p: location) < edgeDistance(live, edge: $1, p: location) } ?? edges[0]

                // Modifier-double-click on a shared edge → snap the boundary to
                // the closest stock zone division.
                if let last = lastEdgeClick,
                   now - last.time < NSEvent.doubleClickInterval,
                   last.windowID == target.windowID,
                   hypot(location.x - last.point.x, location.y - last.point.y) < 5,
                   layout.isTiled(target.windowID) {
                    snapEdgeToStock(edge: last.edge, target: target, live: live)
                    lastEdgeClick = nil
                    lastClick = nil
                    mode = .swallowing
                    return true
                }
                lastEdgeClick = (now, location, target.windowID, nearest)
                snapLog("edge press #\(target.windowID) inLayout=\(layout.entries[target.windowID] != nil) entries=\(layout.entries.count)")

                if let entry = layout.entries[target.windowID] {
                    if entry.placement == .tiled {
                        var neighborsByEdge: [Edge: [CGWindowID]] = [:]
                        var alliesByEdge: [Edge: [CGWindowID]] = [:]
                        var startFrames: [CGWindowID: CGRect] = [target.windowID: live]
                        for edge in edges {
                            let group = lineGroup(of: entry, edge: edge, liveFrame: live)
                            neighborsByEdge[edge] = group.far
                            alliesByEdge[edge] = group.allies
                            for id in group.far + group.allies {
                                if startFrames[id] == nil, let e = layout.entries[id] {
                                    startFrames[id] = startFrame(
                                        of: id, ax: windows.axElement(pid: e.pid, windowID: id), fallback: e.frame)
                                }
                            }
                        }
                        mode = .constrainedResize(edges: edges, startFrames: startFrames,
                                                  neighborsByEdge: neighborsByEdge,
                                                  alliesByEdge: alliesByEdge,
                                                  emptyTargets: emptyResizeTargets(edges: edges,
                                                                                   neighborsByEdge: neighborsByEdge,
                                                                                   frame: live),
                                                  startMouse: location, work: work)
                        snapLog("constrainedResize \(edges) neighbors=\(neighborsByEdge)")
                    } else {
                        mode = .centerResize(edges: edges, startFrame: live, startMouse: location, work: work)
                        snapLog("centerResize \(edges)")
                    }
                } else {
                    // Free window edge. Only take over when the optional
                    // snap-edge-to-zones behaviour is enabled; otherwise let
                    // the app's native resize happen.
                    guard settings.snapEdgeToZones else {
                        mode = .passthrough
                        return false
                    }
                    mode = .zoneEdgeResize(edges: edges, startFrame: live)
                    snapLog("zoneEdgeResize \(edges)")
                }
                dragActive = true
                hud.hide()
                zoneMap.hide()
                return true   // swallow: suppress the native edge resize
            }
        }

        mode = .body
        return false
    }

    // MARK: Drag

    private func mouseDragged(to location: CGPoint, flags: CGEventFlags) -> Bool {
        guard let target else { return pressIsSwallowed }
        if isResizing {
            if postponeResize(to: location, flags: flags) { return true }
            let started = ProcessInfo.processInfo.systemUptime
            defer { resizeApplied(since: started) }
            return applyDrag(to: location, flags: flags, target: target)
        }
        return applyDrag(to: location, flags: flags, target: target)
    }

    private var isResizing: Bool {
        switch mode {
        case .constrainedResize, .centerResize, .zoneEdgeResize: return true
        case .idle, .body, .passthrough, .swallowing: return false
        }
    }

    // A resize event waits for every window involved to take its new frame.
    // Mouse events arrive faster than that, so applying each one would build a
    // backlog: the windows trail the pointer and the system ends up switching
    // the tap off. Instead, after each applied event the ones that follow
    // closely are only remembered, and the latest is applied a moment later.

    private func postponeResize(to location: CGPoint, flags: CGEventFlags) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        guard now < resizeQuietUntil else {
            resizeFlush?.invalidate()
            resizeFlush = nil
            postponedResize = nil
            return false
        }
        postponedResize = (location, flags)
        if resizeFlush == nil {
            let timer = Timer(timeInterval: resizeQuietUntil - now + 0.005, repeats: false) { [weak self] _ in
                self?.flushPostponedResize()
            }
            RunLoop.main.add(timer, forMode: .common)
            resizeFlush = timer
        }
        return true
    }

    private func resizeApplied(since started: TimeInterval) {
        let now = ProcessInfo.processInfo.systemUptime
        resizeQuietUntil = now + min(max(now - started, 0.004), 0.1)
    }

    private func flushPostponedResize() {
        resizeFlush?.invalidate()
        resizeFlush = nil
        guard let postponed = postponedResize, isResizing else { return }
        postponedResize = nil
        resizeQuietUntil = 0
        _ = mouseDragged(to: postponed.location, flags: postponed.flags)
    }

    private func dropPostponedResize() {
        resizeFlush?.invalidate()
        resizeFlush = nil
        postponedResize = nil
        resizeQuietUntil = 0
    }

    private func applyDrag(to location: CGPoint, flags: CGEventFlags, target: WindowInfo) -> Bool {
        switch mode {
        case .constrainedResize(let edges, let startFrames, let neighborsByEdge, let alliesByEdge,
                                let emptyTargets, let startMouse, let work):
            var deltas: [Edge: CGFloat] = [:]
            for edge in edges {
                // Whole points: an app rounds the position and the size of a
                // fractional frame by different rules, and tiles would drift.
                let raw = (edge.isHorizontal ? location.x - startMouse.x : location.y - startMouse.y).rounded()
                deltas[edge] = clampedResizeDelta(edge: edge, startFrames: startFrames,
                                                  neighbors: neighborsByEdge[edge] ?? [],
                                                  allies: alliesByEdge[edge] ?? [],
                                                  work: work, raw: raw)
            }
            // Magnetic snapping into empty space: an edge with no neighbour on
            // its side follows the nearest landing-zone edge when close.
            if let primary = startFrames[target.windowID] {
                let zones = Zones.gridZones(work: work, gap: settings.gap)
                for edge in edges where (neighborsByEdge[edge] ?? []).isEmpty {
                    let proposed = baseEdge(primary, edge) + (deltas[edge] ?? 0)
                    guard let nearest = ResizeGeometry.magnetLine(
                        edge: edge, proposed: proposed, zones: zones, tolerance: settings.snapTolerance
                    ) else { continue }
                    deltas[edge] = clampedResizeDelta(edge: edge, startFrames: startFrames,
                                                      neighbors: neighborsByEdge[edge] ?? [],
                                                      work: work,
                                                      raw: (nearest - baseEdge(primary, edge)).rounded())
                }

                // Highlight the empty zone this edge will expand into on release.
                // Only one edge expands, and only when dragged outward past it.
                expansion = nil
                for edge in edges {
                    guard let void = emptyTargets[edge],
                          isCursorOnEmptySide(edge, of: primary, at: location),
                          ResizeGeometry.movedOutward(edge, from: startMouse, to: location,
                                                      by: dragStartDistance) else { continue }
                    expansion = (edge, void)
                }
                if let expansion {
                    hud.show(frame: expansion.void, belowWindowID: target.windowID, animated: true)
                } else {
                    hud.hide()
                }
            }
            for (id, f) in startFrames {
                var r = f
                for edge in edges {
                    // Allies are on the primary's side of the line and move like it.
                    let near = id == target.windowID || (alliesByEdge[edge]?.contains(id) ?? false)
                    let far = neighborsByEdge[edge]?.contains(id) ?? false
                    if near || far {
                        r = adjustedFrame(r, edge: edge, delta: deltas[edge] ?? 0, primary: near)
                    }
                }
                applyFrame(id: id, frame: r, whileDragging: true)
            }
            return true

        case .centerResize(let edges, let startFrame, let startMouse, let work):
            let c = CGPoint(x: startFrame.midX, y: startFrame.midY)
            var size = startFrame.size
            for edge in edges {
                let d = (edge.isHorizontal ? location.x - startMouse.x : location.y - startMouse.y).rounded()
                if edge.isHorizontal {
                    let proposed = edge == .right ? startFrame.width + 2 * d : startFrame.width - 2 * d
                    let limit = 2 * min(c.x - work.minX, work.maxX - c.x)
                    size.width = ResizeGeometry.centeredLength(
                        proposed: proposed, start: startFrame.width,
                        minimum: settings.minWindowWidth, limit: limit)
                } else {
                    let proposed = edge == .bottom ? startFrame.height + 2 * d : startFrame.height - 2 * d
                    let limit = 2 * min(c.y - work.minY, work.maxY - c.y)
                    size.height = ResizeGeometry.centeredLength(
                        proposed: proposed, start: startFrame.height,
                        minimum: settings.minWindowHeight, limit: limit)
                }
            }
            let frame = CGRect(x: c.x - size.width / 2, y: c.y - size.height / 2, width: size.width, height: size.height)
            applyFrame(id: target.windowID, frame: frame, whileDragging: true)
            return true

        case .zoneEdgeResize(let edges, let startFrame):
            if let zone = Zones.zoneOnly(at: location, settings: settings) {
                var frame = startFrame
                for edge in edges {
                    frame = alignedFrame(frame, edge: edge, zone: zone.frame)
                }
                applyFrame(id: target.windowID, frame: frame, whileDragging: true)
                if zone != candidate {
                    candidate = zone
                    hud.show(frame: zone.frame, belowWindowID: target.windowID, animated: true)
                    Haptics.levelChange()
                }
                if settings.showZoneMap, let screen = Geometry.screen(containing: location) {
                    showZoneMap(on: screen, belowWindowID: target.windowID)
                }
            }
            return true

        case .body:
            if !dragActive {
                let dx = location.x - startLocation.x
                let dy = location.y - startLocation.y
                guard dx * dx + dy * dy > dragStartDistance * dragStartDistance else { return false }
                dragActive = true
            }
            if settings.modifier.isHeld(in: flags) {
                noteIfDragged(target)
                // No preview for a drag inside the window (a file, a selection).
                guard windowDragged else {
                    previewWithheld = true
                    clearCandidate()
                    zoneMap.hide()
                    return false
                }
                previewWithheld = false
                let next = Zones.candidate(at: location, draggedID: target.windowID,
                                           draggedTiled: layout.isTiled(target.windowID),
                                           layout: layout, settings: settings)
                if settings.showZoneMap, let screen = Geometry.screen(containing: location) {
                    showZoneMap(on: screen, belowWindowID: target.windowID)
                }
                if next != candidate {
                    snapLog("candidate \(next.map { "\($0.kind) \($0.frame)" } ?? "nil") at (\(Int(location.x)), \(Int(location.y)))")
                    candidate = next
                    if let next {
                        hud.show(frame: next.frame, belowWindowID: target.windowID, animated: true)
                        Haptics.levelChange()
                    } else {
                        hud.hide()
                    }
                }
            } else {
                previewWithheld = false
                clearCandidate()
                zoneMap.hide()
                detachIfMoved(target, at: location)
            }
            return false

        case .swallowing:
            return true

        case .idle, .passthrough:
            return false
        }
    }

    /// Dragging a snapped window without the modifier detaches it: restore the
    /// pre-snap frame under the cursor if the option is enabled, otherwise just
    /// become free at the current frame. Only a window that has really moved
    /// counts: a drag inside its content, or on something above it, does not.
    /// A window resized natively leaves the layout and keeps its new size.
    private func detachIfMoved(_ target: WindowInfo, at location: CGPoint) {
        guard !restoredThisDrag, layout.entries[target.windowID] != nil,
              let (moved, resized) = displacement(of: target) else { return }
        guard resized || moved else { return }
        windowDragged = true
        detachedEntry = layout.entries[target.windowID]
        if settings.restoreOnUnsnap, !resized {
            restoreOriginalFrame(at: location)
        } else {
            layout.remove(target.windowID)
        }
        restoredThisDrag = true
    }

    /// Whether the window has left the frame it had at mouse down, by the
    /// window server's account. Nil when the server does not list it.
    private func displacement(of target: WindowInfo) -> (moved: Bool, resized: Bool)? {
        guard let live = windows.liveFrame(of: target.windowID) else { return nil }
        let start = target.frame
        let tolerance: CGFloat = 1
        let resized = abs(live.width - start.width) > tolerance || abs(live.height - start.height) > tolerance
        let moved = abs(live.minX - start.minX) > tolerance || abs(live.minY - start.minY) > tolerance
        return (moved, resized)
    }

    /// A window can be dragged and still end where it started (pushed against
    /// the menu bar, or moved away and back), so one look at mouse up is not
    /// enough: remember any displacement seen during the press.
    private func noteIfDragged(_ target: WindowInfo) {
        guard !windowDragged, let (moved, resized) = displacement(of: target) else { return }
        windowDragged = moved || resized
    }

    private func flagsChanged(flags: CGEventFlags) {
        guard !settings.modifier.isHeld(in: flags) else { return }
        switch mode {
        case .constrainedResize(_, let startFrames, _, _, _, _, _):
            dropPostponedResize()
            unresponsive.removeAll()
            missedFrames.removeAll()
            for (id, f) in startFrames { applyFrame(id: id, frame: f) }
            mode = .swallowing
            clearCandidate()
            zoneMap.hide()
        case .centerResize(_, let startFrame, _, _), .zoneEdgeResize(_, let startFrame):
            dropPostponedResize()
            unresponsive.removeAll()
            missedFrames.removeAll()
            if let target { applyFrame(id: target.windowID, frame: startFrame) }
            mode = .swallowing
            clearCandidate()
            zoneMap.hide()
        case .body:
            previewWithheld = false
            if dragActive {
                clearCandidate()
                zoneMap.hide()
            }
        case .idle, .passthrough, .swallowing:
            break
        }
    }

    // MARK: Mouse up

    private func mouseUp(at location: CGPoint, flags: CGEventFlags) -> Bool {
        flushPostponedResize()
        switch mode {
        case .constrainedResize(_, let startFrames, _, _, _, _, let work):
            // Release inside empty space: expand into the highlighted zone.
            if let target, let primary = startFrames[target.windowID], let expansion {
                // The other edge of a corner drag stays where it was dragged.
                let current = missedFrames[target.windowID]
                    ?? layout.entries[target.windowID]?.frame ?? primary
                let edge = expansion.edge
                let delta = clampedResizeDelta(edge: edge, startFrames: startFrames,
                                               neighbors: [], work: work,
                                               raw: (targetEdge(expansion.void, edge) - baseEdge(primary, edge)).rounded())
                let frame = ResizeGeometry.settingEdge(edge, of: current, to: baseEdge(primary, edge) + delta)
                // A parked window counts where it is about to be put.
                let others = layout.entries(on: layout.entries[target.windowID]?.screenID ?? 0)
                    .filter { $0.windowID != target.windowID }
                    .map { missedFrames[$0.windowID] ?? $0.frame }
                if !ResizeGeometry.covers(frame, anyOf: others) {
                    applyFrame(id: target.windowID, frame: frame)
                }
            }
            settleMissedFrames()
            Haptics.levelChange()
            resetDrag()
            return true
        case .centerResize, .zoneEdgeResize:
            settleMissedFrames()
            Haptics.levelChange()
            resetDrag()
            return true
        case .swallowing:
            resetDrag()
            return true
        case .idle, .passthrough:
            resetDrag()
            return false
        case .body:
            break
        }
        defer { resetDrag() }
        // Snap only a window that is itself being dragged. The modifier may
        // be an ordinary key (Command): a drag inside a window's content,
        // of a file or a selection, must not snap the window it started in.
        // A drag made in one jump only shows as a move now: look once more.
        if previewWithheld, settings.modifier.isHeld(in: flags), let target {
            noteIfDragged(target)
            if windowDragged, candidate == nil {
                candidate = Zones.candidate(at: location, draggedID: target.windowID,
                                            draggedTiled: layout.isTiled(target.windowID),
                                            layout: layout, settings: settings)
            }
        }
        let dragged = settings.modifier.isHeld(in: flags) && windowDragged
        guard let target,
              settings.modifier.isHeld(in: flags),
              let candidate,
              dragged,
              let ax = axElement(for: target)
        else {
            snapLog("mouseUp no-commit (target=\(target != nil) modifierHeld=\(settings.modifier.isHeld(in: flags)) candidate=\(candidate != nil) dragged=\(dragged))")
            // The move may not have shown during the drag: a single jump, or
            // the modifier released just before the button.
            if let target, dragActive { detachIfMoved(target, at: location) }
            return false
        }
        snapLog("commit \(candidate.kind) -> \(candidate.frame)")

        switch candidate.kind {
        case .swap(let otherID):
            swapWindows(target, ax: ax, otherID: otherID)
        case .takeover(let otherID):
            takeover(target, ax: ax, otherID: otherID)
        default:
            // A cached element can outlive its window: look it up again once.
            if windows.setFrame(ax, to: candidate.frame) == .invalid {
                windows.invalidate(windowID: target.windowID)
                targetAX = nil
                if let retry = axElement(for: target) {
                    windows.setFrame(retry, to: candidate.frame)
                }
            }
            if let neighborID = candidate.neighborID,
               let neighborFrame = candidate.neighborFrame,
               let entry = layout.entries[neighborID],
               let neighborAX = windows.axElement(pid: entry.pid, windowID: neighborID) {
                if windows.setFrame(neighborAX, to: neighborFrame) == .applied {
                    layout.updateFrame(neighborID, frame: neighborFrame)
                } else {
                    layout.remove(neighborID)
                }
            }
            let original = layout.entries[target.windowID]?.originalFrame
                ?? detachedEntry?.originalFrame ?? target.frame
            let screenID = Geometry.screen(containing: location).map(Geometry.screenNumber(of:)) ?? 0
            layout.register(SnapEntry(
                pid: target.pid,
                windowID: target.windowID,
                frame: candidate.frame,
                originalFrame: original,
                screenID: screenID
            ))
        }
        Haptics.levelChange()
        return false
    }

    // MARK: Commit actions

    private func swapWindows(_ target: WindowInfo, ax: AXUIElement, otherID: CGWindowID) {
        guard let a = layout.entries[target.windowID],
              let b = layout.entries[otherID],
              let bAX = windows.axElement(pid: b.pid, windowID: otherID)
        else { return }
        windows.setFrame(ax, to: b.frame)
        windows.setFrame(bAX, to: a.frame)
        // The regions are exchanged, and with them the displays they are on.
        var movedA = a
        movedA.frame = b.frame
        movedA.screenID = b.screenID
        var movedB = b
        movedB.frame = a.frame
        movedB.screenID = a.screenID
        layout.register(movedA)
        layout.register(movedB)
    }

    /// The tiled window becomes free and takes the exact position and size the
    /// dragged (free) window had at the start of the drag; the dragged window
    /// takes the tiled region.
    private func takeover(_ target: WindowInfo, ax: AXUIElement, otherID: CGWindowID) {
        guard let b = layout.entries[otherID],
              let bAX = windows.axElement(pid: b.pid, windowID: otherID)
        else { return }
        windows.setFrame(bAX, to: target.frame)
        layout.remove(otherID)
        windows.setFrame(ax, to: b.frame)
        layout.register(SnapEntry(pid: target.pid, windowID: target.windowID,
                                  frame: b.frame,
                                  originalFrame: detachedEntry?.originalFrame ?? target.frame,
                                  screenID: b.screenID))
    }

    private func centerWindow(_ entry: SnapEntry) {
        let frame = centeredFrame(around: entry.frame)
        if let ax = windows.axElement(pid: entry.pid, windowID: entry.windowID) {
            windows.setFrame(ax, to: frame)
        }
        windows.bringToFront(pid: entry.pid, windowID: entry.windowID)
        var updated = entry
        // Remember the pre-centering state so a second double-click undoes it.
        if entry.placement != .centered {
            updated.centeredFrom = entry.frame
            updated.centeredFromTiled = entry.placement == .tiled
        }
        updated.frame = frame
        updated.placement = .centered
        layout.register(updated)
        Haptics.levelChange()
        snapLog("centered #\(entry.windowID) at \(frame)")
    }

    private func centerFreeWindow(_ info: WindowInfo) {
        let frame = centeredFrame(around: info.frame)
        if let ax = windows.axElement(pid: info.pid, windowID: info.windowID) {
            windows.setFrame(ax, to: frame)
        }
        windows.bringToFront(pid: info.pid, windowID: info.windowID)
        let screenID = Geometry.screen(containing: CGPoint(x: frame.midX, y: frame.midY))
            .map(Geometry.screenNumber(of:)) ?? 0
        layout.register(SnapEntry(pid: info.pid, windowID: info.windowID,
                                  frame: frame, originalFrame: info.frame,
                                  screenID: screenID, placement: .centered,
                                  centeredFrom: info.frame, centeredFromTiled: false))
        Haptics.levelChange()
        snapLog("centered free #\(info.windowID) at \(frame) (from \(info.frame))")
    }

    /// Double-click on a centered window: undo the centering — restore the
    /// exact position/size the window had just before it was centered, whether
    /// that was a tiled region or a free frame.
    private func restoreExact(_ entry: SnapEntry) {
        guard let ax = windows.axElement(pid: entry.pid, windowID: entry.windowID) else { return }
        if entry.centeredFromTiled, let tiled = entry.centeredFrom {
            windows.setFrame(ax, to: tiled)
            var restored = entry
            restored.frame = tiled
            restored.placement = .tiled
            restored.centeredFrom = nil
            restored.centeredFromTiled = false
            layout.register(restored)
            snapLog("un-centered #\(entry.windowID) back to tile \(tiled)")
        } else {
            let frame = entry.centeredFrom ?? entry.originalFrame
            windows.setFrame(ax, to: frame)
            layout.remove(entry.windowID)
            snapLog("restored free #\(entry.windowID) at \(frame)")
        }
        windows.bringToFront(pid: entry.pid, windowID: entry.windowID)
        Haptics.levelChange()
    }

    /// Assign every open window to the closest free landing zone on its screen
    /// (best-matching windows pick first). Windows with no zone left stay free.
    func snapAllWindows() {
        guard settings.snappingEnabled, commandsAllowed("snap all") else { return }
        let snapshot = windows.snapshot()
        layout.prune(liveIDs: snapshot.liveIDs)

        struct Job {
            let info: WindowInfo
            let ax: AXUIElement
            let screenID: CGDirectDisplayID
            let work: CGRect
            var zones: [CGRect]
            var quality: CGFloat
        }

        var jobs: [Job] = []
        for info in snapshot.windows {
            guard info.frame.width > 80, info.frame.height > 60,
                  let ax = windows.axElement(pid: info.pid, windowID: info.windowID),
                  let screen = Geometry.screen(containing: CGPoint(x: info.frame.midX, y: info.frame.midY))
            else { continue }
            let sid = Geometry.screenNumber(of: screen)
            let visible = Geometry.toCG(screen.visibleFrame)
            let work = visible.insetBy(dx: settings.gap, dy: settings.gap)
            guard work.width > 0, work.height > 0 else { continue }
            let zones = Zones.gridZones(work: work, gap: settings.gap)
            guard let quality = zones.map({ overlapQuality($0, info.frame) }).max() else { continue }
            jobs.append(Job(info: info, ax: ax, screenID: sid, work: work, zones: zones, quality: quality))
        }

        // A lone window on a screen may also take the whole screen — but only
        // if it is already larger than the biggest grid zone (the 2/3 one),
        // so "snap all" on a normal-sized window still tiles it.
        let perScreen = Dictionary(grouping: jobs, by: { $0.screenID })
        for index in jobs.indices {
            let job = jobs[index]
            guard perScreen[job.screenID]?.count == 1 else { continue }
            let twoThirdsWidth = job.work.width * (2.0 / 3.0) - settings.gap / 2
            let twoThirdsArea = twoThirdsWidth * job.work.height
            guard job.info.frame.width * job.info.frame.height > twoThirdsArea else { continue }
            jobs[index].zones.append(job.work)
            jobs[index].quality = jobs[index].zones.map { overlapQuality($0, job.info.frame) }.max() ?? jobs[index].quality
        }

        // Best matches pick first, so a good fit is not taken by a poor one.
        jobs.sort { $0.quality > $1.quality }

        var claimed: [CGDirectDisplayID: [CGRect]] = [:]
        var snapped = 0
        for job in jobs {
            let taken = claimed[job.screenID] ?? []
            let available = job.zones.filter { zone in
                !taken.contains { $0.intersects(zone.insetBy(dx: 0.5, dy: 0.5)) }
            }
            guard let frame = available.max(by: {
                overlapQuality($0, job.info.frame) < overlapQuality($1, job.info.frame)
            }) else { continue }   // no space left → leave the window free

            windows.setFrame(job.ax, to: frame)
            claimed[job.screenID, default: []].append(frame)
            let original = layout.entries[job.info.windowID]?.originalFrame ?? job.info.frame
            layout.register(SnapEntry(pid: job.info.pid, windowID: job.info.windowID,
                                      frame: frame, originalFrame: original,
                                      screenID: job.screenID))
            snapLog("snap all: registered #\(job.info.windowID) at \(frame)")
            snapped += 1
        }

        Haptics.levelChange()
        snapLog("snap all: snapped \(snapped) of \(jobs.count) window(s)")
    }

    /// Shape similarity between a zone and a window (intersection over union).
    private func overlapQuality(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let inter = a.intersection(b)
        let interArea = inter.isNull ? 0 : inter.width * inter.height
        let union = a.width * a.height + b.width * b.height - interArea
        return union > 0 ? interArea / union : 0
    }

    // MARK: Resize helpers

    /// For each resized edge with no neighbouring tiled window, the uncovered
    /// area beside it that the window can expand into on release.
    private func emptyResizeTargets(edges: [Edge], neighborsByEdge: [Edge: [CGWindowID]],
                                    frame: CGRect) -> [Edge: CGRect] {
        guard let screen = Geometry.screen(containing: CGPoint(x: frame.midX, y: frame.midY)) else { return [:] }
        let voids = Zones.voids(screenID: Geometry.screenNumber(of: screen),
                                layout: layout,
                                visible: Geometry.toCG(screen.visibleFrame),
                                settings: settings)
        var targets: [Edge: CGRect] = [:]
        for edge in edges where (neighborsByEdge[edge] ?? []).isEmpty {
            targets[edge] = ResizeGeometry.expansionTarget(edge: edge, frame: frame, voids: voids, gap: settings.gap)
        }
        return targets
    }

    private func isCursorOnEmptySide(_ edge: Edge, of frame: CGRect, at p: CGPoint) -> Bool {
        switch edge {
        case .left:   return p.x < frame.minX
        case .right:  return p.x > frame.maxX
        case .top:    return p.y < frame.minY
        case .bottom: return p.y > frame.maxY
        }
    }

    private func baseEdge(_ frame: CGRect, _ edge: Edge) -> CGFloat {
        switch edge {
        case .left:   return frame.minX
        case .right:  return frame.maxX
        case .top:    return frame.minY
        case .bottom: return frame.maxY
        }
    }

    private func targetEdge(_ rect: CGRect, _ edge: Edge) -> CGFloat {
        switch edge {
        case .left:   return rect.minX
        case .right:  return rect.maxX
        case .top:    return rect.minY
        case .bottom: return rect.maxY
        }
    }

    /// Edges whose hot zone contains the point: at most one horizontal and one
    /// vertical (a corner press yields both).
    private func edgeHits(in frame: CGRect, at p: CGPoint, band: CGFloat) -> [Edge] {
        var edges: [Edge] = []
        let horizontal: [(Edge, CGFloat)] = [
            (.left, abs(p.x - frame.minX)),
            (.right, abs(p.x - frame.maxX)),
        ]
        let vertical: [(Edge, CGFloat)] = [
            (.top, abs(p.y - frame.minY)),
            (.bottom, abs(p.y - frame.maxY)),
        ]
        if p.y >= frame.minY - band && p.y <= frame.maxY + band,
           let (e, d) = horizontal.min(by: { $0.1 < $1.1 }), d <= band {
            edges.append(e)
        }
        if p.x >= frame.minX - band && p.x <= frame.maxX + band,
           let (e, d) = vertical.min(by: { $0.1 < $1.1 }), d <= band {
            edges.append(e)
        }
        return edges
    }

    /// Fallback for presses in gap seams or just outside frames: nearest
    /// window edge within an expanded band. Only windows in front of the
    /// pressed one qualify: the pressed window has its own 5 pt band, and
    /// anything behind it is covered at that point.
    private func nearestResizeTarget(at p: CGPoint, in snapshot: WindowSnapshot) -> (WindowInfo, [Edge])? {
        let band = settings.edgeBand + max(settings.gap, 6)
        var best: (WindowInfo, [Edge], CGFloat)?
        for info in snapshot.windows {
            if info.windowID == target?.windowID { break }
            guard info.alpha >= WindowSystem.minVisibleAlpha,
                  info.frame.width >= 100, info.frame.height >= 60 else { continue }
            let edges = edgeHits(in: info.frame, at: p, band: band)
            guard !edges.isEmpty else { continue }
            let d = edges.map { edgeDistance(info.frame, edge: $0, p: p) }.min() ?? .greatestFiniteMagnitude
            if best == nil || d < best!.2 { best = (info, edges, d) }
        }
        return best.map { ($0.0, $0.1) }
    }

    private func edgeDistance(_ f: CGRect, edge: Edge, p: CGPoint) -> CGFloat {
        switch edge {
        case .left: return abs(p.x - f.minX)
        case .right: return abs(p.x - f.maxX)
        case .top: return abs(p.y - f.minY)
        case .bottom: return abs(p.y - f.maxY)
        }
    }

    /// The tiles that move with `edge` of `entry`: see `ResizeGeometry.lineGroup`.
    private func lineGroup(of entry: SnapEntry, edge: Edge,
                           liveFrame: CGRect) -> (allies: [CGWindowID], far: [CGWindowID]) {
        let others = layout.entries(on: entry.screenID)
            .filter { $0.windowID != entry.windowID }
            .map { ResizeGeometry.Tile(id: $0.windowID, frame: $0.frame) }
        return ResizeGeometry.lineGroup(edge: edge, primary: liveFrame, others: others, gap: settings.gap)
    }

    private func clampedResizeDelta(edge: Edge, startFrames: [CGWindowID: CGRect],
                                    neighbors: [CGWindowID], allies: [CGWindowID] = [],
                                    work: CGRect, raw: CGFloat) -> CGFloat {
        guard let target, let a = startFrames[target.windowID] else { return 0 }
        return ResizeGeometry.clampedDelta(
            edge: edge, primary: a, allies: allies.compactMap { startFrames[$0] },
            neighbors: neighbors.compactMap { startFrames[$0] }, work: work,
            minSize: CGSize(width: settings.minWindowWidth, height: settings.minWindowHeight), raw: raw)
    }

    /// Modifier-double-click on an edge: move the shared boundary to the
    /// nearest stock zone division (⅓ / ½ / ⅔ horizontally, ½ vertically),
    /// resizing the window and every neighbor that shares the boundary.
    private func snapEdgeToStock(edge: Edge, target: WindowInfo, live: CGRect) {
        guard let entry = layout.entries[target.windowID], entry.placement == .tiled else { return }
        unresponsive.removeAll()   // a single action, not a drag: every window is written
        let work = workArea(around: live)
        guard work.width > 0, work.height > 0 else { return }
        let g = settings.gap
        // The boundary between windows sits half a gap beyond the window edge.
        let seam: CGFloat
        switch edge {
        case .right:  seam = live.maxX + g / 2
        case .left:   seam = live.minX - g / 2
        case .bottom: seam = live.maxY + g / 2
        case .top:    seam = live.minY - g / 2
        }
        let origin = edge.isHorizontal ? work.minX : work.minY
        let span = edge.isHorizontal ? work.width : work.height
        let fractions: [CGFloat] = edge.isHorizontal ? [1.0 / 3.0, 0.5, 2.0 / 3.0] : [0.5]
        guard let line = fractions.map({ origin + $0 * span })
            .min(by: { abs($0 - seam) < abs($1 - seam) }) else { return }
        guard abs(line - seam) > 0.5 else {
            snapLog("edge snap: \(edge) already on \(line)")
            return
        }

        var startFrames: [CGWindowID: CGRect] = [target.windowID: live]
        let group = lineGroup(of: entry, edge: edge, liveFrame: live)
        let neighbors = group.far
        for id in group.far + group.allies {
            if let e = layout.entries[id] {
                startFrames[id] = windows.axElement(pid: e.pid, windowID: id)
                    .flatMap { windows.frame(of: $0) } ?? e.frame
            }
        }
        let delta = clampedResizeDelta(edge: edge, startFrames: startFrames,
                                       neighbors: neighbors, allies: group.allies,
                                       work: work, raw: (line - seam).rounded())
        // A line the edge cannot reach is not a snap: moving part of the way
        // would only shrink a window toward its minimum size.
        guard abs(delta - (line - seam)) <= 0.5 else {
            snapLog("edge snap: \(edge) cannot reach \(line)")
            return
        }
        for (id, f) in startFrames {
            let near = id == target.windowID || group.allies.contains(id)
            applyFrame(id: id, frame: adjustedFrame(f, edge: edge, delta: delta, primary: near))
        }
        Haptics.levelChange()
        snapLog("edge snap \(edge): seam \(seam) -> \(seam + delta) (\(neighbors.count) neighbor(s))")
    }

    /// Move the shared grid line by `delta`. The primary window's dragged edge
    /// moves; each neighbor's opposite edge moves with it.
    private func adjustedFrame(_ f: CGRect, edge: Edge, delta: CGFloat, primary: Bool) -> CGRect {        var r = f
        switch (edge, primary) {
        case (.right, true), (.left, false):
            r.size.width += delta
        case (.left, true), (.right, false):
            r.origin.x += delta
            r.size.width -= delta
        case (.bottom, true), (.top, false):
            r.size.height += delta
        case (.top, true), (.bottom, false):
            r.origin.y += delta
            r.size.height -= delta
        }
        return r
    }

    /// Free-window edge resize: pin the dragged edge to the zone's matching
    /// edge, keep the opposite edge fixed, respect the minimum size.
    private func alignedFrame(_ f: CGRect, edge: Edge, zone: CGRect) -> CGRect {
        var r = f
        switch edge {
        case .right:
            r.size.width = max(zone.maxX, f.minX + settings.minWindowWidth) - f.minX
        case .left:
            let minX = min(zone.minX, f.maxX - settings.minWindowWidth)
            r.origin.x = minX
            r.size.width = f.maxX - minX
        case .bottom:
            r.size.height = max(zone.maxY, f.minY + settings.minWindowHeight) - f.minY
        case .top:
            let minY = min(zone.minY, f.maxY - settings.minWindowHeight)
            r.origin.y = minY
            r.size.height = f.maxY - minY
        }
        return r
    }

    // MARK: Helpers

    private func applyFrame(id: CGWindowID, frame: CGRect, whileDragging: Bool = false) {
        // An app that does not answer is sent as little as possible: it only
        // keeps a few requests. Its windows wait on the skip list and get the
        // last frame meant for them once, when the resize ends.
        guard !unresponsive.contains(id) else {
            missedFrames[id] = frame
            return
        }
        let pid = layout.entries[id]?.pid ?? target?.pid
        guard let pid, let ax = windows.axElement(pid: pid, windowID: id) else {
            unresponsive.insert(id)
            return
        }
        if windows.setFrame(ax, to: frame, stopAtTimeout: whileDragging) == .unresponsive {
            unresponsive.insert(id)
            if whileDragging {
                missedFrames[id] = frame
                return
            }
        }
        layout.updateFrame(id, frame: frame)
    }

    /// The frame a resize starts from. A window whose app does not answer
    /// goes on the skip list at once, so the drag sends it nothing.
    private func startFrame(of id: CGWindowID, ax: AXUIElement?, fallback: CGRect) -> CGRect {
        guard let ax else { return fallback }
        let (frame, timedOut) = windows.readFrame(of: ax)
        if timedOut { unresponsive.insert(id) }
        return frame ?? fallback
    }

    /// Give the windows skipped during a resize the last frame meant for them.
    private func settleMissedFrames() {
        let missed = missedFrames
        missedFrames.removeAll()
        unresponsive.removeAll()
        for (id, frame) in missed { applyFrame(id: id, frame: frame) }
    }

    /// Show the screen's zone map, including the computed void variants.
    private func showZoneMap(on screen: NSScreen, belowWindowID: CGWindowID) {
        let visible = Geometry.toCG(screen.visibleFrame)
        let extras = Zones.voidZones(screenID: Geometry.screenNumber(of: screen),
                                     layout: layout, visible: visible, settings: settings)
        zoneMap.show(on: screen, belowWindowID: belowWindowID, extraZones: extras)
    }

    /// Frame for a centered window: a fixed fraction of the *screen* in both
    /// dimensions (so the window keeps the screen's proportions), placed at the
    /// center of the work area.
    private func centeredFrame(around frame: CGRect) -> CGRect {
        let screen = Geometry.screen(containing: CGPoint(x: frame.midX, y: frame.midY)) ?? NSScreen.screens.first
        guard let screen else { return frame }
        let screenCG = Geometry.toCG(screen.frame)
        let work = workArea(around: frame)
        let f = settings.centerFraction
        let size = CGSize(width: screenCG.width * f, height: screenCG.height * f)
        return CGRect(x: work.midX - size.width / 2, y: work.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    private func workArea(around frame: CGRect) -> CGRect {        let screen = Geometry.screen(containing: CGPoint(x: frame.midX, y: frame.midY)) ?? NSScreen.screens.first
        guard let screen else { return frame }
        return Geometry.toCG(screen.visibleFrame).insetBy(dx: settings.gap, dy: settings.gap)
    }

    private func axElement(for info: WindowInfo) -> AXUIElement? {
        if let targetAX { return targetAX }
        let ax = windows.axElement(pid: info.pid, windowID: info.windowID)
        targetAX = ax
        return ax
    }

    private func clearCandidate() {
        candidate = nil
        hud.hide()
    }

    private func resetDrag() {
        target = nil
        targetAX = nil
        dragActive = false
        restoredThisDrag = false
        windowDragged = false
        detachedEntry = nil
        unresponsive.removeAll()
        missedFrames.removeAll()
        dropPostponedResize()
        previewWithheld = false
        expansion = nil
        candidate = nil
        mode = .idle
        hud.hide()
        zoneMap.hide()
    }

    /// Restore the pre-snap size, anchored proportionally under the cursor so
    /// the window doesn't jump away from the hand.
    private func restoreOriginalFrame(at location: CGPoint) {
        guard let target, let entry = layout.entries[target.windowID] else { return }
        // The window has left its tile whether or not the size can be restored.
        layout.remove(target.windowID)
        guard let ax = axElement(for: target) else { return }
        let live = windows.frame(of: ax) ?? target.frame
        let original = entry.originalFrame
        guard live.width > 0, live.height > 0 else { return }
        let relX = min(max((location.x - live.minX) / live.width, 0), 1)
        let relY = min(max((location.y - live.minY) / live.height, 0), 1)
        let origin = CGPoint(x: location.x - relX * original.width,
                             y: location.y - relY * original.height)
        windows.setFrame(ax, to: CGRect(origin: origin, size: original.size))
    }
}