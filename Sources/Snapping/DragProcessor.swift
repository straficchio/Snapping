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
    /// Tiles and centered frames remembered per window, across Spaces. Keyed
    /// by window ID rather than Space ID: macOS renumbers Spaces when they are
    /// added or reordered, but a window keeps its identifier while it exists.
    private var knownTiles: [CGWindowID: SnapEntry] = [:]
    /// One restore per burst of Space notifications.
    private var spaceSettleGeneration = 0
    private let hud = PreviewHUD()
    private let zoneMap = ZoneMapOverlay()
    private let tilingMarks = TilingIndicator()
    private let centeredBorder = CenteredBorder()
    /// Redraws the tiled-window markers; nil until the tap is started.
    private var markTimer: Timer?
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
    /// Throttle `liveFrame` IPC during `.body` drags (e.g. text selection in a tile).
    private var lastDisplacementCheck: TimeInterval = 0
    private var candidate: SnapCandidate?
    private var mode: Mode = .idle
    private var lastClick: (time: TimeInterval, point: CGPoint, windowID: CGWindowID?)?
    private var lastEdgeClick: (time: TimeInterval, point: CGPoint, windowID: CGWindowID, edge: Edge)?

    private let dragStartDistance: CGFloat = 4
    private var minSize: CGSize {
        CGSize(width: settings.minWindowWidth, height: settings.minWindowHeight)
    }

    func start() -> Bool {
        abandonPress()
        windows.applyMessagingTimeout()
        startMarkTimer()
        return tap.start()
    }

    func stop() {
        tap.stop()
        markTimer?.invalidate()
        markTimer = nil
        tilingMarks.hide()
        centeredBorder.hide()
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

    /// Displays were added, removed or rearranged. Overlays are positioned for
    /// the old arrangement; the registry may put a window on a display that no
    /// longer exists. A press in progress keeps its own state.
    func screensChanged() {
        hud.hide()
        zoneMap.hide()
        candidate = nil
        expansion = nil
        let snapshot = windows.snapshot()
        layout.prune(liveIDs: snapshot.liveIDs)
        windows.pruneCache(liveIDs: snapshot.liveIDs)
        pruneKnownTiles()
        layout.refreshFrames { self.windows.liveFrame(of: $0) }
        layout.resolveScreens()
        snapLog("displays changed: \(NSScreen.screens.count) display(s), \(layout.entries.count) tile(s) kept")
        refreshWindowMarks()
    }

    /// The active Space changed. Tiles are remembered per window, not per
    /// Space: macOS renumbers Spaces when they are added or reordered, but a
    /// window keeps its identifier while it exists. Every notification merges
    /// the current layout into that memory and, once the switch settles,
    /// restores whatever reappeared where it was left. Tiles adjusted off the
    /// stock grid therefore survive a round trip.
    func activeSpaceChanged() {
        abandonPress()
        hud.hide()
        zoneMap.hide()
        for (id, entry) in layout.entries {
            knownTiles[id] = entry
        }
        // Clear at once: anything that happens during the switch must not use
        // the Space being left.
        layout.replaceAll([:])
        tilingMarks.hide()
        centeredBorder.hide()
        // Launch and some switches post several notifications. One restore at
        // the end of the burst is enough.
        spaceSettleGeneration += 1
        let generation = spaceSettleGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, generation == self.spaceSettleGeneration else { return }
            self.settleSpace()
        }
    }

    /// After the switch animation: put back every remembered tile whose window
    /// is on this Space and still where the tile was, then let adoption pick
    /// up any window that is on a zone but was never managed.
    private func settleSpace() {
        let snapshot = windows.snapshot()
        windows.pruneCache(liveIDs: snapshot.liveIDs)
        pruneKnownTiles()
        var candidates: [CGWindowID: SnapEntry] = [:]
        var liveFrames: [CGWindowID: CGRect] = [:]
        for info in snapshot.windows {
            liveFrames[info.windowID] = info.frame
            if let saved = knownTiles[info.windowID], saved.pid == info.pid {
                candidates[info.windowID] = saved
            }
        }
        let restored = SnapLayout.restorable(candidates, liveFrames: liveFrames)
        layout.replaceAll(restored)
        layout.resolveScreens()
        snapLog("space entered: restored \(restored.count) remembered tile(s)")
        adoptWindowsOnZones()
        layout.refreshFrames { self.windows.liveFrame(of: $0) }
        layout.resolveScreens()
        refreshWindowMarks()
    }

    /// Drop a window from the layout and from the remembered tiles: it was
    /// detached, replaced or could not be tiled, so it must not come back as
    /// a tile the next time its Space is entered.
    private func forget(_ id: CGWindowID) {
        knownTiles.removeValue(forKey: id)
        layout.remove(id)
    }

    /// Drop windows that no longer exist on any Space so `knownTiles` stays bounded.
    private func pruneKnownTiles() {
        guard !knownTiles.isEmpty else { return }
        let existing = windows.allWindowIDs()
        for id in knownTiles.keys where !existing.contains(id) {
            knownTiles.removeValue(forKey: id)
        }
    }

    // MARK: Tiled-window markers

    private func startMarkTimer() {
        guard markTimer == nil else { return }
        // Mostly event-driven: the marks refresh after every press, adoption,
        // Space and display change. This slow tick only catches windows that
        // moved without a click (a keyboard minimize, for instance).
        let timer = Timer(timeInterval: 10.0, repeats: true) { [weak self] _ in
            self?.refreshWindowMarks()
        }
        timer.tolerance = 5.0
        RunLoop.main.add(timer, forMode: .common)
        markTimer = timer
    }

    /// Put a dot on every tiled window and a 2 pt outline around a centered
    /// one, where they are visible on this Space. Windows whose frames are in
    /// flux during a drag or resize lose their mark; the others keep theirs.
    /// A window covered by another gets no mark either.
    func refreshWindowMarks() {
        guard settings.snappingEnabled, settings.markTiledWindows else {
            tilingMarks.hide()
            centeredBorder.hide()
            return
        }
        var hidden: Set<CGWindowID> = []
        switch mode {
        case .constrainedResize(_, let startFrames, _, _, _, _, _):
            hidden.formUnion(startFrames.keys)
        case .centerResize, .zoneEdgeResize:
            if let target { hidden.insert(target.windowID) }
        case .body:
            // A window that is really being moved changes shape natively; a
            // drag inside it (a selection, a file) does not.
            if windowDragged, let target { hidden.insert(target.windowID) }
        case .idle, .passthrough, .swallowing:
            break
        }
        let tiled = layout.entries.values.filter {
            $0.placement == .tiled && !hidden.contains($0.windowID)
        }
        let centered = layout.entries.values.filter {
            $0.placement == .centered && !hidden.contains($0.windowID)
        }
        guard !tiled.isEmpty || !centered.isEmpty else {
            tilingMarks.hide()
            centeredBorder.hide()
            return
        }
        let snapshot = windows.snapshot()
        var marks: [(id: CGWindowID, center: CGPoint)] = []
        marks.reserveCapacity(tiled.count)
        for entry in tiled {
            let point = TilingIndicator.dotCenter(for: entry.frame)
            guard !snapshot.isCoveredByOwnWindow(point),
                  snapshot.window(at: point)?.windowID == entry.windowID else { continue }
            marks.append((entry.windowID, point))
        }
        var borders: [(id: CGWindowID, frame: CGRect)] = []
        borders.reserveCapacity(centered.count)
        for entry in centered {
            guard !snapshot.isCovered(entry.frame, windowID: entry.windowID) else { continue }
            borders.append((entry.windowID, entry.frame))
        }
        tilingMarks.show(marks)
        centeredBorder.show(borders)
    }

    /// Center (or un-center) the window focused in the frontmost app.
    func bringFocusedWindowToCenter() {
        guard settings.snappingEnabled, commandsAllowed("bring to center") else { return }
        guard let info = windows.focusedWindow() else {
            snapLog("bring to center: no focused window")
            return
        }
        // A dialog or a full-screen window is not part of the grid.
        if let ax = windows.axElement(pid: info.pid, windowID: info.windowID),
           windows.isExcludedFromTiling(ax) {
            snapLog("bring to center: #\(info.windowID) is a dialog, panel or full screen")
            return
        }
        // Capture the target's old place before it moves: the previous
        // centre may need it, and its own un-centre must not overlap.
        let screen = Geometry.screen(containing: CGPoint(x: info.frame.midX, y: info.frame.midY))
        let screenID = screen.map(Geometry.screenNumber(of:)) ?? 0
        let targetPlace = layout.entries[info.windowID]?.frame ?? info.frame
        let targetWasTiled = layout.isTiled(info.windowID)

        if let entry = layout.entries[info.windowID] {
            if entry.placement == .centered {
                restoreExact(entry)
                return
            }
            centerWindow(entry)
        } else {
            centerFreeWindow(info)
        }
        evictCentered(on: screenID, except: info.windowID,
                      targetPlace: targetPlace, targetWasTiled: targetWasTiled)
    }

    /// Only one window is centred on a display. When another one is centred,
    /// the old centre goes back to its tile if that tile is free, or takes
    /// the new window's old place if it has none. Runs after the target has
    /// moved, so its old tile is free to take.
    private func evictCentered(on screenID: CGDirectDisplayID,
                               except targetID: CGWindowID,
                               targetPlace: CGRect,
                               targetWasTiled: Bool) {
        let oldCenters = layout.entries.values
            .filter { $0.placement == .centered && $0.screenID == screenID && $0.windowID != targetID }
            .sorted { $0.windowID < $1.windowID }
        var canSwap = true
        for center in oldCenters {
            guard let ax = windows.axElement(pid: center.pid, windowID: center.windowID) else {
                forget(center.windowID)   // the window is gone; drop the stale centre
                continue
            }
            let occupied = layout.entries.values
                .filter { $0.placement == .tiled && $0.windowID != center.windowID }
                .map(\.frame)
            switch CenterEviction.action(for: center, targetWasTiled: targetWasTiled,
                                         canSwap: canSwap, occupiedTiles: occupied) {
            case .restoreToTile(let tile):
                move(center, ax: ax, to: tile, placement: .tiled)
                snapLog("center: restored #\(center.windowID) to its tile")
            case .swapIntoTargetPlace:
                move(center, ax: ax, to: targetPlace, placement: .tiled)
                clearCenterOrigin(of: targetID)
                canSwap = false
                snapLog("center: swapped #\(center.windowID) into #\(targetID)'s place")
            case .freeAt(let frame):
                windows.setFrame(ax, to: frame)
                forget(center.windowID)
                snapLog("center: freed #\(center.windowID) at \(frame)")
            }
        }
        // The normal restore can also leave the target's old place occupied
        // (its old tile may be the old centre's tile). Then un-centring must
        // not return it there.
        if let target = layout.entries[targetID], target.placement == .centered,
           let origin = target.centeredFrom,
           layout.entries.values.contains(where: {
               $0.placement == .tiled && $0.windowID != targetID &&
               ZoneAdoption.edgeDistance($0.frame, origin) <= 2
           }) {
            clearCenterOrigin(of: targetID)
        }
        refreshWindowMarks()
    }

    /// Move a window and record it as tiled at the frame it really took.
    private func move(_ entry: SnapEntry, ax: AXUIElement,
                      to frame: CGRect, placement: Placement) {
        windows.setFrame(ax, to: frame)
        var updated = entry
        updated.frame = observedFrame(of: ax, requested: frame)
        updated.placement = placement
        updated.centeredFrom = nil
        updated.centeredFromTiled = false
        updated.screenID = Geometry.screen(
            containing: CGPoint(x: updated.frame.midX, y: updated.frame.midY))
            .map(Geometry.screenNumber(of:)) ?? entry.screenID
        layout.register(updated)
    }

    /// Forget where the target was, so a later un-centre frees it at its
    /// pre-snap frame instead of moving it onto the old centre.
    private func clearCenterOrigin(of id: CGWindowID) {
        guard var entry = layout.entries[id], entry.placement == .centered else { return }
        entry.centeredFrom = nil
        entry.centeredFromTiled = false
        layout.register(entry)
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
            forget(target.windowID)
        }
        resetDrag()
    }

    /// Commands are ignored while the mouse button is down: they would act on
    /// windows the press in progress is still using. If a system gesture ate
    /// the mouse-up and the button is physically up, self-heal immediately.
    private func commandsAllowed(_ name: String) -> Bool {
        if case .idle = mode { return true }
        if !CGEventSource.buttonState(.hidSystemState, button: .left) {
            snapLog("\(name): button is up, clearing stale press state")
            abandonPress()
            return true
        }
        snapLog("\(name): ignored, a press is in progress")
        return false
    }

    // MARK: Events

    private var sawFirstEvent = false
    /// Whether the event-clock comparison has already been reported.
    private var loggedClockMismatch = false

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
            let uptime = ProcessInfo.processInfo.systemUptime
            let age = uptime - TimeInterval(event.timestamp) / 1_000_000_000
            // Event times are on the uptime clock, but the two can disagree
            // after a sleep. Report that once: when they do, no event looks
            // stale and the check quietly stops working.
            if !loggedClockMismatch, age < -1 || age > 3600 {
                loggedClockMismatch = true
                snapLog(String(format: "event clock is %.0f s off system uptime; stale-event checks will not fire", age))
            }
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
        lastDisplacementCheck = 0
        detachedEntry = nil
        unresponsive.removeAll()
        missedFrames.removeAll()
        dropPostponedResize()
        expansion = nil
        candidate = nil
        mode = .idle
        // A press over no window prunes only with the modifier, where a seam
        // press may be about to use the layout.
        if !layout.entries.isEmpty, target != nil || settings.isDragModifierHeld(in: flags) {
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

        let modifierHeld = settings.isDragModifierHeld(in: flags)

        // Modifier-double-click on a title bar (but not on an edge — an edge
        // double-click snaps the boundary instead, see below).
        let now = ProcessInfo.processInfo.systemUptime
        let titleBarHit = target.map {
            location.y - $0.frame.minY <= settings.titleBarBand &&
            ResizeGeometry.edgeHits(in: $0.frame, at: location, band: settings.edgeBand).isEmpty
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
            var edges = target.map { ResizeGeometry.edgeHits(in: $0.frame, at: location, band: settings.edgeBand) } ?? []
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
                let nearest = edges.min { ResizeGeometry.edgeDistance(live, edge: $0, p: location) < ResizeGeometry.edgeDistance(live, edge: $1, p: location) } ?? edges[0]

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
                            // A corner drag moves two lines at once: follow
                            // the tiles that meet at the corners too, or one
                            // line is left behind and the primary grows over
                            // the diagonal tile.
                            let group = lineGroup(of: entry, edge: edge, liveFrame: live,
                                                  includeCornerTouches: edges.count > 1)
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
                refreshWindowMarks()   // the moving tiles lose their dots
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
                var magnetSnapped: Set<Edge> = []
                for edge in edges where (neighborsByEdge[edge] ?? []).isEmpty {
                    let proposed = ResizeGeometry.coordinate(primary, edge) + (deltas[edge] ?? 0)
                    guard let nearest = ResizeGeometry.magnetLine(
                        edge: edge, proposed: proposed, zones: zones, tolerance: settings.snapTolerance
                    ) else { continue }
                    magnetSnapped.insert(edge)
                    deltas[edge] = clampedResizeDelta(edge: edge, startFrames: startFrames,
                                                      neighbors: neighborsByEdge[edge] ?? [],
                                                      work: work,
                                                      raw: (nearest - ResizeGeometry.coordinate(primary, edge)).rounded())
                }

                // Highlight the empty zone this edge will expand into on release,
                // unless the edge is snapped to an interior magnet line.
                // On a corner drag, pick the edge with the greatest outward travel.
                expansion = nil
                var bestTravel: CGFloat = 0
                for edge in edges where !magnetSnapped.contains(edge) {
                    guard let void = emptyTargets[edge],
                          ResizeGeometry.isCursorOnEmptySide(edge, of: primary, at: location),
                          ResizeGeometry.movedOutward(edge, from: startMouse, to: location,
                                                      by: dragStartDistance) else { continue }
                    let travel = abs(edge.isHorizontal ? location.x - startMouse.x : location.y - startMouse.y)
                    if travel > bestTravel {
                        bestTravel = travel
                        expansion = (edge, void)
                    }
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
                        r = ResizeGeometry.adjustedFrame(r, edge: edge, delta: deltas[edge] ?? 0, primary: near)
                    }
                }
                applyFrame(id: id, frame: r, whileDragging: true)
            }
            return true

        case .centerResize(let edges, let startFrame, let startMouse, let work):
            let frame = ResizeGeometry.centerResized(
                start: startFrame, edges: edges,
                drag: CGVector(dx: (location.x - startMouse.x).rounded(), dy: (location.y - startMouse.y).rounded()),
                work: work, minSize: minSize)
            applyFrame(id: target.windowID, frame: frame, whileDragging: true)
            return true

        case .zoneEdgeResize(let edges, let startFrame):
            if let zone = Zones.zoneOnly(at: location, settings: settings) {
                var frame = startFrame
                for edge in edges {
                    frame = ResizeGeometry.alignedFrame(frame, edge: edge, zone: zone.frame, minSize: minSize)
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
                refreshWindowMarks()
            }
            if settings.isDragModifierHeld(in: flags) {
                noteIfDragged(target, throttled: true)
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
                detachIfMoved(target, at: location, throttled: true)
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
    private func detachIfMoved(_ target: WindowInfo, at location: CGPoint, throttled: Bool = false) {
        guard !restoredThisDrag, layout.entries[target.windowID] != nil,
              let (moved, resized) = displacement(of: target, throttled: throttled) else { return }
        guard resized || moved else { return }
        windowDragged = true
        detachedEntry = layout.entries[target.windowID]
        if settings.restoreOnUnsnap, !resized {
            restoreOriginalFrame(at: location)
        } else {
            forget(target.windowID)
        }
        restoredThisDrag = true
        refreshWindowMarks()
    }

    /// Whether the window has left the frame it had at mouse down, by the
    /// window server's account. Nil when the server does not list it.
    private func displacement(of target: WindowInfo, throttled: Bool = false) -> (moved: Bool, resized: Bool)? {
        if throttled {
            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastDisplacementCheck >= 0.03 else { return nil }
            lastDisplacementCheck = now
        }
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
    private func noteIfDragged(_ target: WindowInfo, throttled: Bool = false) {
        guard !windowDragged, let (moved, resized) = displacement(of: target, throttled: throttled) else { return }
        windowDragged = moved || resized
        if windowDragged { refreshWindowMarks() }
    }

    private func flagsChanged(flags: CGEventFlags) {
        guard !settings.isDragModifierHeld(in: flags) else { return }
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
                                               raw: (ResizeGeometry.coordinate(expansion.void, edge)
                                                     - ResizeGeometry.coordinate(primary, edge)).rounded())
                let frame = ResizeGeometry.settingEdge(edge, of: current, to: ResizeGeometry.coordinate(primary, edge) + delta)
                // A parked window counts where it is about to be put.
                let others = layout.entries(on: layout.entries[target.windowID]?.screenID ?? 0)
                    .filter { $0.windowID != target.windowID }
                    .map { missedFrames[$0.windowID] ?? $0.frame }
                if !ResizeGeometry.covers(frame, anyOf: others) {
                    applyFrame(id: target.windowID, frame: frame)
                }
            }
            settleMissedFrames(clamping: Array(startFrames.keys))
            Haptics.levelChange()
            resetDrag()
            return true
        case .centerResize, .zoneEdgeResize:
            settleMissedFrames(clamping: target.map { [$0.windowID] } ?? [])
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
        if previewWithheld, settings.isDragModifierHeld(in: flags), let target {
            noteIfDragged(target)
            if windowDragged, candidate == nil {
                candidate = Zones.candidate(at: location, draggedID: target.windowID,
                                            draggedTiled: layout.isTiled(target.windowID),
                                            layout: layout, settings: settings)
            }
        }
        let dragged = settings.isDragModifierHeld(in: flags) && windowDragged
        guard let target,
              settings.isDragModifierHeld(in: flags),
              let candidate,
              dragged,
              let ax = axElement(for: target)
        else {
            // A plain click is not worth a line: log only a press that
            // actually dragged or previewed a zone.
            if dragActive || previewWithheld {
                snapLog("mouseUp no-commit (modifierHeld=\(settings.isDragModifierHeld(in: flags)) candidate=\(candidate != nil) dragged=\(dragged))")
            }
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
            var result = windows.setFrame(ax, to: candidate.frame)
            var element: AXUIElement? = ax
            if result == .invalid {
                windows.invalidate(windowID: target.windowID)
                targetAX = nil
                element = axElement(for: target)
                if let retry = element {
                    result = windows.setFrame(retry, to: candidate.frame)
                }
            }
            // The registry keeps the frame the window really has. An app can
            // take a different size, and a window left over the screen edge
            // is moved back inside it.
            var committed = candidate.frame
            if result != .unresponsive, let element {
                committed = observedFrame(of: element, requested: candidate.frame)
            }
            // Do not register a window that refused to move or resize at all.
            if result == .refused,
               ZoneAdoption.edgeDistance(committed, target.frame) <= 1,
               ZoneAdoption.edgeDistance(committed, candidate.frame) > 1 {
                snapLog("commit refused and unchanged #\(target.windowID)")
                break
            }
            if let neighborID = candidate.neighborID,
               let neighborFrame = candidate.neighborFrame,
               let entry = layout.entries[neighborID],
               let neighborAX = windows.axElement(pid: entry.pid, windowID: neighborID) {
                let neighborResult = windows.setFrame(neighborAX, to: neighborFrame)
                if neighborResult == .applied || neighborResult == .refused {
                    layout.updateFrame(neighborID,
                                       frame: observedFrame(of: neighborAX, requested: neighborFrame))
                } else {
                    forget(neighborID)
                }
            }
            let original = layout.entries[target.windowID]?.originalFrame
                ?? detachedEntry?.originalFrame ?? target.frame
            let screenID = Geometry.screen(containing: location).map(Geometry.screenNumber(of:)) ?? 0
            layout.register(SnapEntry(
                pid: target.pid,
                windowID: target.windowID,
                frame: committed,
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
        // What each window really became is what the registry keeps.
        var movedA = a
        movedA.frame = observedFrame(of: ax, requested: b.frame)
        movedA.screenID = b.screenID
        var movedB = b
        movedB.frame = observedFrame(of: bAX, requested: a.frame)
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
        // Was the dragged window the centered one? Then the tile takes its
        // place, and the window now in the centre is the one that should be
        // on top.
        let targetWasCentered = layout.entries[target.windowID]?.placement == .centered
        let targetOriginal = layout.entries[target.windowID]?.originalFrame
            ?? detachedEntry?.originalFrame ?? target.frame
        windows.setFrame(bAX, to: target.frame)
        // The tile that lands in the centre becomes free there. Registering it
        // as centered would make un-centring move it back onto its old tile,
        // which the dragged window now occupies; only its z-order changes.
        forget(otherID)
        windows.setFrame(ax, to: b.frame)
        layout.register(SnapEntry(pid: target.pid, windowID: target.windowID,
                                  frame: observedFrame(of: ax, requested: b.frame),
                                  originalFrame: targetOriginal,
                                  screenID: b.screenID))
        if targetWasCentered {
            windows.bringToFront(pid: b.pid, windowID: otherID)
        }
    }

    private func centerWindow(_ entry: SnapEntry) {
        let frame = centeredFrame(around: entry.frame)
        var actual = frame
        if let ax = windows.axElement(pid: entry.pid, windowID: entry.windowID) {
            windows.setFrame(ax, to: frame)
            actual = observedFrame(of: ax, requested: frame)
        }
        windows.bringToFront(pid: entry.pid, windowID: entry.windowID)
        var updated = entry
        // Remember the pre-centering state so a second double-click undoes it.
        if entry.placement != .centered {
            updated.centeredFrom = entry.frame
            updated.centeredFromTiled = entry.placement == .tiled
        }
        updated.frame = actual
        updated.placement = .centered
        layout.register(updated)
        Haptics.levelChange()
        snapLog("centered #\(entry.windowID) at \(actual)")
        refreshWindowMarks()
    }

    private func centerFreeWindow(_ info: WindowInfo) {
        let requested = centeredFrame(around: info.frame)
        var actual = requested
        if let ax = windows.axElement(pid: info.pid, windowID: info.windowID) {
            windows.setFrame(ax, to: requested)
            // The frame the window really took: rounding (and an app's own
            // clamping) can leave it a point away from the request, and the
            // markers and later seams must use where it is, not where it was
            // sent.
            actual = observedFrame(of: ax, requested: requested)
        }
        windows.bringToFront(pid: info.pid, windowID: info.windowID)
        let screenID = Geometry.screen(containing: CGPoint(x: actual.midX, y: actual.midY))
            .map(Geometry.screenNumber(of:)) ?? 0
        layout.register(SnapEntry(pid: info.pid, windowID: info.windowID,
                                  frame: actual, originalFrame: info.frame,
                                  screenID: screenID, placement: .centered,
                                  centeredFrom: info.frame, centeredFromTiled: false))
        Haptics.levelChange()
        snapLog("centered free #\(info.windowID) at \(actual) (from \(info.frame))")
        refreshWindowMarks()
    }

    /// Double-click on a centered window: undo the centering — restore the
    /// exact position/size the window had just before it was centered, whether
    /// that was a tiled region or a free frame.
    private func restoreExact(_ entry: SnapEntry) {
        guard let ax = windows.axElement(pid: entry.pid, windowID: entry.windowID) else { return }
        if entry.centeredFromTiled, let tiled = entry.centeredFrom {
            windows.setFrame(ax, to: tiled)
            var restored = entry
            restored.frame = observedFrame(of: ax, requested: tiled)
            restored.placement = .tiled
            restored.centeredFrom = nil
            restored.centeredFromTiled = false
            layout.register(restored)
            snapLog("un-centered #\(entry.windowID) back to tile \(restored.frame)")
        } else {
            let frame = entry.centeredFrom ?? entry.originalFrame
            windows.setFrame(ax, to: frame)
            forget(entry.windowID)
            snapLog("restored free #\(entry.windowID) at \(frame)")
        }
        windows.bringToFront(pid: entry.pid, windowID: entry.windowID)
        Haptics.levelChange()
        refreshWindowMarks()
    }

    /// Assign every open window to the closest free landing zone on its screen
    /// (best-matching windows pick first). Windows with no zone left stay free.
    func snapAllWindows() {
        guard settings.snappingEnabled, commandsAllowed("snap all") else { return }
        let snapshot = windows.snapshot()
        layout.prune(liveIDs: snapshot.liveIDs)

        var found: [CGWindowID: (info: WindowInfo, ax: AXUIElement, screenID: CGDirectDisplayID)] = [:]
        var candidates: [SnapAllPlanner.Window] = []
        for info in snapshot.windows {
            guard info.frame.width > 80, info.frame.height > 60,
                  let ax = windows.axElement(pid: info.pid, windowID: info.windowID),
                  // Dialogs, sheets and full-screen windows are not tiles.
                  !windows.isExcludedFromTiling(ax),
                  let screen = Geometry.screen(containing: CGPoint(x: info.frame.midX, y: info.frame.midY))
            else { continue }
            let sid = Geometry.screenNumber(of: screen)
            let visible = Geometry.toCG(screen.visibleFrame)
            let work = visible.insetBy(dx: settings.gap, dy: settings.gap)
            guard work.width > 0, work.height > 0 else { continue }
            found[info.windowID] = (info, ax, sid)
            candidates.append(SnapAllPlanner.Window(id: info.windowID, frame: info.frame, screenID: sid, work: work))
        }

        var snapped = 0
        for assignment in SnapAllPlanner.assign(candidates, gap: settings.gap) {
            guard let (info, ax, screenID) = found[assignment.id] else { continue }
            let frame = assignment.frame
            // One action for many windows: do not wait a second on each app
            // that stopped answering. Such a window is left as it is.
            let result = windows.setFrame(ax, to: frame, stopAtTimeout: true)
            guard result == .applied || result == .refused else {
                snapLog("snap all: left #\(info.windowID) (\(result))")
                continue
            }
            let actual = observedFrame(of: ax, requested: frame)
            if result == .refused,
               ZoneAdoption.edgeDistance(actual, info.frame) <= 1,
               ZoneAdoption.edgeDistance(actual, frame) > 1 {
                snapLog("snap all: left #\(info.windowID) (refused and unchanged)")
                continue
            }
            let original = layout.entries[info.windowID]?.originalFrame ?? info.frame
            layout.register(SnapEntry(pid: info.pid, windowID: info.windowID,
                                      frame: actual, originalFrame: original,
                                      screenID: screenID))
            snapLog("snap all: registered #\(info.windowID) at \(actual)")
            snapped += 1
        }

        Haptics.levelChange()
        snapLog("snap all: snapped \(snapped) of \(candidates.count) window(s)")
        refreshWindowMarks()
    }

    /// Windows may already be sitting on a zone when the app starts: the
    /// layout is what it looks like, even though nothing registered it. Adopt
    /// the ones within the configured margin, align them exactly to their
    /// zone and keep the frame they had for a later detach.
    func adoptWindowsOnZones() {
        guard settings.snappingEnabled, settings.adoptWindows,
              commandsAllowed("adopt windows") else { return }
        let snapshot = windows.snapshot()
        layout.prune(liveIDs: snapshot.liveIDs)

        var candidates: [ZoneAdoption.Window] = []
        var found: [CGWindowID: (info: WindowInfo, ax: AXUIElement)] = [:]
        for info in snapshot.windows {
            guard info.frame.width >= settings.minWindowWidth,
                  info.frame.height >= settings.minWindowHeight,
                  layout.entries[info.windowID] == nil,
                  let ax = windows.axElement(pid: info.pid, windowID: info.windowID),
                  // A dialog, sheet, panel or full-screen window is not a tile.
                  !windows.isExcludedFromTiling(ax),
                  let screen = Geometry.screen(containing: CGPoint(x: info.frame.midX, y: info.frame.midY))
            else { continue }
            let visible = Geometry.toCG(screen.visibleFrame)
            let work = visible.insetBy(dx: settings.gap, dy: settings.gap)
            guard work.width > 0, work.height > 0 else { continue }
            found[info.windowID] = (info, ax)
            candidates.append(ZoneAdoption.Window(
                id: info.windowID,
                frame: info.frame,
                screenID: Geometry.screenNumber(of: screen),
                // The fill-screen target is a zone too: a maximized window
                // is already where the menu-bar drop would put it.
                zones: Zones.gridZones(work: work, gap: settings.gap) + [work]))
        }

        var adopted = 0
        for assignment in ZoneAdoption.assign(candidates, tolerance: settings.adoptTolerance) {
            guard let (info, ax) = found[assignment.id] else { continue }
            // Already on the zone: no write, so arriving in a Space again
            // costs nothing and nothing flickers.
            var frame = info.frame
            if ZoneAdoption.edgeDistance(info.frame, assignment.frame) > 0.5 {
                let result = windows.setFrame(ax, to: assignment.frame, stopAtTimeout: true)
                guard result == .applied || result == .refused else { continue }
                frame = observedFrame(of: ax, requested: assignment.frame)
            }
            layout.register(SnapEntry(pid: info.pid, windowID: info.windowID,
                                      frame: frame, originalFrame: info.frame,
                                      screenID: assignment.screenID))
            snapLog("adopted #\(info.windowID) at \(frame)")
            adopted += 1
        }
        if adopted > 0 { snapLog("adopted \(adopted) window(s) already on a zone") }
        refreshWindowMarks()
    }

    // MARK: Resize helpers

    /// For each resized edge with no neighbouring tiled window, the uncovered
    /// area beside it that the window can expand into on release. The window
    /// being resized is left out: its live frame is not its registered one.
    private func emptyResizeTargets(edges: [Edge], neighborsByEdge: [Edge: [CGWindowID]],
                                    frame: CGRect) -> [Edge: CGRect] {
        guard let screen = Geometry.screen(containing: CGPoint(x: frame.midX, y: frame.midY)) else { return [:] }
        let voids = Zones.voids(screenID: Geometry.screenNumber(of: screen),
                                layout: layout,
                                visible: Geometry.toCG(screen.visibleFrame),
                                excluding: target?.windowID,
                                settings: settings)
        var targets: [Edge: CGRect] = [:]
        for edge in edges where (neighborsByEdge[edge] ?? []).isEmpty {
            targets[edge] = ResizeGeometry.expansionTarget(edge: edge, frame: frame, voids: voids, gap: settings.gap)
        }
        return targets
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
            let edges = ResizeGeometry.edgeHits(in: info.frame, at: p, band: band)
            guard !edges.isEmpty else { continue }
            let d = edges.map { ResizeGeometry.edgeDistance(info.frame, edge: $0, p: p) }.min() ?? .greatestFiniteMagnitude
            if best == nil || d < best!.2 { best = (info, edges, d) }
        }
        return best.map { ($0.0, $0.1) }
    }

    /// The tiles that move with `edge` of `entry`: see `ResizeGeometry.lineGroup`.
    private func lineGroup(of entry: SnapEntry, edge: Edge,
                           liveFrame: CGRect,
                           includeCornerTouches: Bool = false) -> (allies: [CGWindowID], far: [CGWindowID]) {
        let others = layout.entries(on: entry.screenID)
            .filter { $0.windowID != entry.windowID }
            .map { ResizeGeometry.Tile(id: $0.windowID, frame: $0.frame) }
        return ResizeGeometry.lineGroup(edge: edge, primary: liveFrame, others: others,
                                        gap: settings.gap,
                                        includeCornerTouches: includeCornerTouches)
    }

    private func clampedResizeDelta(edge: Edge, startFrames: [CGWindowID: CGRect],
                                    neighbors: [CGWindowID], allies: [CGWindowID] = [],
                                    work: CGRect, raw: CGFloat) -> CGFloat {
        guard let target, let a = startFrames[target.windowID] else { return 0 }
        return ResizeGeometry.clampedDelta(
            edge: edge, primary: a, allies: allies.compactMap { startFrames[$0] },
            neighbors: neighbors.compactMap { startFrames[$0] }, work: work,
            minSize: minSize, raw: raw)
    }

    /// Modifier-double-click on an edge: move the shared boundary to the
    /// nearest stock zone division (⅓ / ½ / ⅔ horizontally, ½ vertically),
    /// resizing the window and every neighbor that shares the boundary.
    private func snapEdgeToStock(edge: Edge, target: WindowInfo, live: CGRect) {
        guard let entry = layout.entries[target.windowID], entry.placement == .tiled else { return }
        unresponsive.removeAll()   // a single action, not a drag: every window is written
        let work = workArea(around: live)
        guard work.width > 0, work.height > 0 else { return }
        let (seam, line) = ResizeGeometry.stockLine(edge: edge, live: live, work: work, gap: settings.gap)
        guard abs(line - seam) > 0.5 else {
            snapLog("edge snap: \(edge) already on \(line)")
            return
        }

        var startFrames: [CGWindowID: CGRect] = [target.windowID: live]
        let group = lineGroup(of: entry, edge: edge, liveFrame: live)
        let neighbors = group.far
        // Only shared edges snap to stock divisions; outer screen edges must not collapse inward.
        guard !neighbors.isEmpty else {
            snapLog("edge snap: \(edge) has no neighbor")
            return
        }
        for id in group.far + group.allies {
            if let e = layout.entries[id] {
                startFrames[id] = startFrame(
                    of: id, ax: windows.axElement(pid: e.pid, windowID: id), fallback: e.frame)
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
            applyFrame(id: id, frame: ResizeGeometry.adjustedFrame(f, edge: edge, delta: delta, primary: near))
        }
        Haptics.levelChange()
        snapLog("edge snap \(edge): seam \(seam) -> \(seam + delta) (\(neighbors.count) neighbor(s))")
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
        let result = windows.setFrame(ax, to: frame, stopAtTimeout: whileDragging)
        if result == .unresponsive {
            unresponsive.insert(id)
            if whileDragging {
                missedFrames[id] = frame
                return
            }
        }
        // The registry holds where windows are, not where they were put: an
        // app can clamp a size or shift the origin. Only a drag skips the
        // read-back; it would cost an extra Accessibility round trip per event.
        var recorded = frame
        if !whileDragging, result != .unresponsive,
           let actual = windows.frameAfterWrite(ax) {
            recorded = clampedToScreen(actual, requested: frame)
            if recorded != actual {
                windows.setFrame(ax, to: recorded, stopAtTimeout: true)
            }
        }
        layout.updateFrame(id, frame: recorded)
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
    /// The writes happen after the event callback returns: one may wait for
    /// the Accessibility timeout on an app that stopped answering, and the tap
    /// must never be held up that long. Then every tile's frame is taken from
    /// the window server: frames written during the drag were not read back,
    /// and the registry must hold what the screen shows.
    private func settleMissedFrames(clamping clampedIDs: [CGWindowID] = []) {
        let missed = missedFrames
        missedFrames.removeAll()
        unresponsive.removeAll()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            for (id, frame) in missed { self.applyFrame(id: id, frame: frame) }
            self.layout.refreshFrames { self.windows.liveFrame(of: $0) }
            // Pull back any window whose app clamped its size and left it overhanging a screen edge.
            for id in clampedIDs where missed[id] == nil {
                guard let entry = self.layout.entries[id],
                      let ax = self.windows.axElement(pid: entry.pid, windowID: id) else { continue }
                let clamped = self.clampedToScreen(entry.frame, requested: entry.frame)
                if clamped != entry.frame {
                    self.windows.setFrame(ax, to: clamped, stopAtTimeout: true)
                    self.layout.updateFrame(id, frame: clamped)
                }
            }
            self.refreshWindowMarks()
        }
    }

    /// Keep a window inside its screen's visible area. An app that refuses the
    /// size it was given still takes the origin chosen for that size, which
    /// can leave the window hanging over an edge.
    private func clampedToScreen(_ frame: CGRect, requested: CGRect) -> CGRect {
        let screen = Geometry.screen(containing: CGPoint(x: requested.midX, y: requested.midY))
            ?? Geometry.screen(containing: CGPoint(x: frame.midX, y: frame.midY))
        guard let screen else { return frame }
        return ResizeGeometry.clampPosition(of: frame, into: Geometry.toCG(screen.visibleFrame))
    }

    /// The frame a window has after a commit that asked for `requested`:
    /// read back from the app, and moved back inside its screen if the app
    /// took a different size.
    private func observedFrame(of ax: AXUIElement?, requested: CGRect) -> CGRect {
        guard let ax, let actual = windows.frameAfterWrite(ax) else { return requested }
        let frame = clampedToScreen(actual, requested: requested)
        if frame != actual { windows.setFrame(ax, to: frame, stopAtTimeout: true) }
        return frame
    }

    /// Show the screen's zone map, including the computed void variants. The
    /// dragged window itself is left out: it is not where the registry says.
    private func showZoneMap(on screen: NSScreen, belowWindowID: CGWindowID) {
        let visible = Geometry.toCG(screen.visibleFrame)
        let extras = Zones.voidZones(screenID: Geometry.screenNumber(of: screen),
                                     layout: layout, visible: visible,
                                     excluding: belowWindowID, settings: settings)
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
        let size = CGSize(width: min(screenCG.width * f, work.width),
                          height: min(screenCG.height * f, work.height))
        return CGRect(x: work.midX - size.width / 2, y: work.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    private func workArea(around frame: CGRect) -> CGRect {
        let screen = Geometry.screen(containing: CGPoint(x: frame.midX, y: frame.midY)) ?? NSScreen.screens.first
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
        lastDisplacementCheck = 0
        expansion = nil
        candidate = nil
        mode = .idle
        hud.hide()
        zoneMap.hide()
        refreshWindowMarks()
    }

    /// Restore the pre-snap size, anchored proportionally under the cursor so
    /// the window doesn't jump away from the hand.
    private func restoreOriginalFrame(at location: CGPoint) {
        guard let target, let entry = layout.entries[target.windowID] else { return }
        // The window has left its tile whether or not the size can be restored.
        forget(target.windowID)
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
