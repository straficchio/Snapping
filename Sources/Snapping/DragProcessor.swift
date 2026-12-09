import AppKit
import Carbon.HIToolbox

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
                               resizeEdges: [Edge: [CGFloat]],
                               startMouse: CGPoint, work: CGRect)
        case centerResize(edges: [Edge], startFrame: CGRect, startMouse: CGPoint, work: CGRect)
        /// The press was swallowed and the interaction is over: keep
        /// swallowing until the button is released.
        case swallowing
    }

    /// True when the mouse down of the current press was swallowed, so every
    /// later event of the press must be swallowed too.
    private var pressIsSwallowed: Bool {
        switch mode {
        case .constrainedResize, .centerResize, .swallowing: return true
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
    /// Layouts per (display set, Space), for automatic restore when a display
    /// set comes back. In-memory only: nothing survives a relaunch.
    private let memory = DisplayLayoutMemory()
    /// Private Space bridge when its symbols exist, otherwise the visible
    /// window-set fingerprint fallback.
    private lazy var spaceBridge: SpaceBridge = {
        if let bridge = PrivateSpaceBridge() { return bridge }
        snapLog("Space bridge unavailable; identifying Spaces by visible windows")
        return FingerprintSpaceBridge { [weak self] in
            guard let self else { return [] }
            return Set(self.windows.snapshot().windows.map(\.windowID))
        }
    }()
    /// Displays of the current set, with their visible areas.
    private var displays: [DisplayGeometry] = []
    private var displayKey: DisplaySetKey?
    /// One restore per burst of Space notifications.
    private var spaceSettleGeneration = 0
    /// One settle per burst of display notifications.
    private var screenSettleGeneration = 0
    /// A click or drag before a pending restore fires cancels that restore.
    private var spaceSettleUserInteracted = false
    /// True between a Space-change notification and its settle. While it is
    /// set the registry is empty or half-filled, so it must not be recorded.
    private var spaceTransitionInFlight = false
    /// Suppresses the layout-change hook while a transition clears or fills
    /// the registry, so a half-built layout is never recorded.
    private var suppressRecording = false
    private var recordWorkItem: DispatchWorkItem?
    /// Invalidates a delayed restore verification when the user or another
    /// transition takes over.
    private var restoreVerificationToken = 0
    private let hud = PreviewHUD()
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
    /// The edge and best matching zone highlighted by the last drag event of
    /// a constrained resize; applied on release.
    private var expansion: (edges: [Edge], frame: CGRect)?
    /// True when the current resize depends on the drag modifier. Releasing
    /// the modifier cancels it; a managed edge resize started without the
    /// modifier is not cancelled by later modifier changes.
    private var resizeRequiresModifier = false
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
    /// Caps Lock, remapped to F18 while it is a recorded modifier.
    private var capsLockHeld = false
    /// A shortcut or modifier recorder is waiting for keys; F18 and Caps
    /// combinations belong to it, not to dragging or the global actions.
    var isRecordingModifier = false
    /// Match a Caps Lock combination in the event tap. Returns true when the
    /// key was consumed.
    var capsShortcutHandler: ((Int, CGEventFlags) -> Bool)?
    /// Run the next-Space action when a modifier-only shortcut is released.
    /// The window ID is the window under an active window press, if any.
    var modifierOnlySpaceHandler: ((CGWindowID?) -> Void)?
    private var modifierOnlySpace: Shortcut?
    private var modifierTap = ModifierTapDetector()
    /// Task-switcher Space chooser. Its shortcut must be modifier + key.
    var spaceChooserKeyDown: ((Bool, CGWindowID?, pid_t?) -> Bool)?
    var spaceChooserKeyUp: (() -> Bool)?
    var spaceChooserEnd: (() -> Void)?
    var spaceChooserDragEnd: (() -> Void)?
    var spaceChooserIsOpen: (() -> Bool)?
    private var spaceChooserEnabled = false
    private var spaceChooserShortcut: Shortcut?
    /// The window under the current mouse press, kept across Space switches so
    /// later taps can move it again.
    private var spaceSwitchDragWindow: CGWindowID?
    private var spaceSwitchDragPID: pid_t?
    private var lastClick: (time: TimeInterval, point: CGPoint, windowID: CGWindowID?)?
    private var lastEdgeClick: (time: TimeInterval, point: CGPoint, windowID: CGWindowID, edge: Edge)?

    private let dragStartDistance: CGFloat = 4
    private var minSize: CGSize {
        CGSize(width: settings.minWindowWidth, height: settings.minWindowHeight)
    }

    init() {
        layout.onChange = { [weak self] in self?.layoutDidChange() }
    }

    func start() -> Bool {
        abandonPress()
        capsLockHeld = false
        modifierTap.reset()
        windows.applyMessagingTimeout()
        startMarkTimer()
        startDisplayTracking()
        return tap.start()
    }

    func stop() {
        tap.stop()
        capsLockHeld = false
        modifierTap.reset()
        spaceSwitchDragWindow = nil
        spaceSwitchDragPID = nil
        spaceChooserEnd?()
        markTimer?.invalidate()
        markTimer = nil
        tilingMarks.hide()
        centeredBorder.hide()
        abandonPress()
    }

    /// The Caps Lock modifier setting changed; its key state is no longer
    /// meaningful.
    func capsLockSettingChanged() {
        capsLockHeld = false
        modifierTap.reset()
    }

    /// Cache the optional next-Space shortcut and drop any half-finished tap.
    func nextSpaceShortcutChanged() {
        modifierOnlySpace = settings.nextSpaceShortcut
        modifierTap.reset()
    }

    /// Cache the chooser setting and its modifier+key shortcut.
    func spaceChooserSettingsChanged() {
        spaceChooserEnabled = settings.spaceChooserEnabled
        spaceChooserShortcut = spaceChooserEnabled ? settings.nextSpaceShortcut : nil
        if !spaceChooserEnabled { spaceChooserEnd?() }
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
    /// the old arrangement and the window server is still moving windows, so
    /// wait for the notification burst to settle before rebuilding the set.
    func screensChanged() {
        hud.hide()
        candidate = nil
        expansion = nil
        restoreVerificationToken += 1
        screenSettleGeneration += 1
        let generation = screenSettleGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, generation == self.screenSettleGeneration else { return }
            self.settleScreens()
        }
    }

    /// After a display change: record the outgoing layout, rebuild the
    /// display-set key and restore the active Space's layout for the new set.
    /// Other Spaces with a layout under that set become pending.
    private func settleScreens() {
        let snapshot = windows.snapshot()
        windows.pruneCache(liveIDs: snapshot.liveIDs)
        pruneKnownTiles()

        let oldKey = displayKey
        let (key, geometries) = DisplaySet.current()
        let wasTransitioning = spaceTransitionInFlight
        snapLog("display set: \(key.summary)")

        if key == oldKey {
            // Same set: only frames, screens and the registry need refreshing.
            displays = geometries
            displayKey = key
            // The on-screen list omits minimized and other-Space windows; they
            // still exist, so prune only what is really gone.
            pruneLayout(liveIDs: windows.allWindowIDs())
            layout.refreshFrames { self.windows.liveFrame(of: $0) }
            layout.resolveScreens()
            if settings.snappingEnabled, settings.restoreDisplayLayouts,
               memory.currentSet != key {
                let info = currentSpaceInfo()
                _ = memory.begin(set: key, space: info?.id,
                                 windowIDs: visibleWindowIDs(snapshot), uuid: info?.uuid)
            }
            snapLog("displays changed: \(geometries.count) display(s), \(layout.entries.count) tile(s) kept")
            // A Space switch in flight still owns the registry: its settle
            // records and restores. Recording the empty registry here would
            // erase that Space's layout.
            if !wasTransitioning {
                resumeRecording(merging: rememberedLayoutForCurrentSpace)
            }
            refreshWindowMarks()
            return
        }

        // A display change supersedes a Space switch that has not settled yet:
        // its scheduled settle would clear the restored layout.
        spaceSettleGeneration += 1
        spaceTransitionInFlight = false

        // The registry still describes the old arrangement: record it under
        // the old key before the displays are replaced. Do not prune with the
        // post-change on-screen list first: windows are momentarily absent
        // while the switch settles, and their tiles must not be lost.
        if settings.snappingEnabled, settings.restoreDisplayLayouts,
           !suppressRecording, !wasTransitioning {
            // The registry can be empty here when the Space entry just before
            // this notification restored nothing because the display change
            // had already moved the windows. Merge the Space's remembered
            // layout so that the empty registry does not erase it.
            recordCurrentLayout(merging: rememberedLayoutForCurrentSpace)
        } else if wasTransitioning {
            snapLog("display set changed: skipped recording, a Space switch is in flight")
        }
        displays = geometries
        displayKey = key

        // Different arrangement: nothing from the old set carries over.
        abandonPress()
        pauseRecording()
        layout.replaceAll([:])
        knownTiles.removeAll()
        tilingMarks.hide()
        centeredBorder.hide()

        guard settings.snappingEnabled, settings.restoreDisplayLayouts else {
            snapLog("display set changed: \(geometries.count) display(s), layout restore is off")
            refreshWindowMarks()
            return
        }

        let info = currentSpaceInfo()
        let result = memory.begin(set: key, space: info?.id,
                                  windowIDs: visibleWindowIDs(snapshot), uuid: info?.uuid)
        if let space = result.space, let saved = result.layout {
            let count = restore(saved)
            snapLog("display set appeared: restored \(count) window(s) in Space \(space)")
            resumeRecording(merging: saved)
        } else {
            snapLog("display set appeared: no remembered layout for this Space")
            resumeRecording()
        }
        if !result.pending.isEmpty {
            snapLog("display set appeared: \(result.pending.count) Space(s) pending")
        }
        refreshWindowMarks()
    }

    /// The active Space changed. Tiles are remembered per window, not per
    /// Space: macOS renumbers Spaces when they are added or reordered, but a
    /// window keeps its identifier while it exists. Every notification merges
    /// the current layout into that memory and, once the switch settles,
    /// restores whatever reappeared where it was left. A Space that is pending
    /// for the current display set restores its whole remembered layout once.
    func activeSpaceChanged() {
        abandonPress()
        hud.hide()
        restoreVerificationToken += 1
        if settings.snappingEnabled, settings.restoreDisplayLayouts {
            recordCurrentLayout()
        }
        for (id, entry) in layout.entries {
            knownTiles[id] = entry
        }
        // Clear at once: anything that happens during the switch must not use
        // the Space being left.
        pauseRecording()
        layout.replaceAll([:])
        tilingMarks.hide()
        centeredBorder.hide()
        // Launch and some switches post several notifications. One restore at
        // the end of the burst is enough.
        spaceSettleUserInteracted = false
        spaceTransitionInFlight = true
        spaceSettleGeneration += 1
        let generation = spaceSettleGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, generation == self.spaceSettleGeneration else { return }
            self.settleSpace()
        }
    }

    /// After the switch animation: restore a pending display-set layout, or
    /// put back every remembered tile whose window is on this Space and still
    /// where the tile was, then let adoption pick up any window that is on a
    /// zone but was never managed.
    private func settleSpace() {
        spaceTransitionInFlight = false
        let snapshot = windows.snapshot()
        windows.pruneCache(liveIDs: snapshot.liveIDs)
        pruneKnownTiles()

        var remembered: SpaceLayout?
        if settings.snappingEnabled, settings.restoreDisplayLayouts,
           let key = displayKey, key == memory.currentSet {
            let info = currentSpaceInfo()
            if let raw = info?.id {
                let space = memory.activate(space: raw,
                                            windowIDs: visibleWindowIDs(snapshot),
                                            uuid: info?.uuid)
                remembered = memory.layout(space: space)
                // A press before the settle cancels only the pending restore;
                // ordinary per-window Space memory still applies. The Space
                // still counts as visited, so the marker is dropped.
                if let pending = memory.consumePending(space: space) {
                    remembered = pending
                    if spaceSettleUserInteracted {
                        snapLog("pending Space restore cancelled by user input (\(space))")
                    } else {
                        let count = restore(pending)
                        snapLog("pending Space entered: restored \(count) window(s) (\(space))")
                        for (id, entry) in layout.entries where entry.placement == .tiled {
                            knownTiles[id] = entry
                        }
                        resumeRecording(merging: pending)
                        refreshWindowMarks()
                        return
                    }
                }
            } else {
                // The fallback cannot identify an empty Space; do not record
                // the previous Space's layout under it.
                memory.clearCurrentSpace()
            }
        }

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
        resumeRecording(merging: remembered)
        refreshWindowMarks()
    }

    // MARK: Display-layout memory

    /// Establish the current display set and Space, without restoring. Called
    /// when the event tap starts, and when the setting is turned on.
    private func startDisplayTracking() {
        spaceTransitionInFlight = false
        let (key, geometries) = DisplaySet.current()
        displays = geometries
        displayKey = key
        guard settings.restoreDisplayLayouts else {
            suppressRecording = true
            return
        }
        let info = currentSpaceInfo()
        if memory.currentSet == key {
            if let raw = info?.id {
                memory.activate(space: raw, windowIDs: visibleWindowIDs(), uuid: info?.uuid)
            }
        } else {
            _ = memory.begin(set: key, space: info?.id,
                             windowIDs: visibleWindowIDs(), uuid: info?.uuid)
        }
        resumeRecording(merging: rememberedLayoutForCurrentSpace)
    }

    /// The "restore layouts when displays change" setting changed.
    func displayLayoutSettingChanged() {
        if settings.restoreDisplayLayouts {
            startDisplayTracking()
        } else {
            recordWorkItem?.cancel()
            recordWorkItem = nil
            suppressRecording = true
            snapLog("display layout restore off")
        }
    }

    /// Called for every registry change by the layout hook. Drags change
    /// frames once per mouse event, so the recording is coalesced: only the
    /// layout the drag ends on is written.
    private func layoutDidChange() {
        guard !suppressRecording else { return }
        recordWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.recordCurrentLayout() }
        recordWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
    }

    private func recordCurrentLayout(merging saved: SpaceLayout? = nil) {
        recordWorkItem?.cancel()
        recordWorkItem = nil
        guard settings.snappingEnabled, settings.restoreDisplayLayouts, !suppressRecording,
              let key = displayKey, key == memory.currentSet
        else { return }
        // The fallback cannot identify an empty Space. The first change on a
        // Space with windows establishes it again.
        if memory.currentSpace == nil {
            guard let info = currentSpaceInfo() else { return }
            memory.activate(space: info.id, windowIDs: visibleWindowIDs(), uuid: info.uuid)
        }
        var tiles: [TileRecord] = layout.entries.values.compactMap { entry in
            guard entry.placement == .tiled, let display = display(for: entry) else { return nil }
            return TileRecord(windowID: entry.windowID, pid: entry.pid,
                              display: display.identity,
                              frame: DisplaySet.localFrame(entry.frame, in: display.visible))
        }
        if let saved {
            tiles = DisplayLayoutMemory.mergedTiles(tiles, with: saved,
                                                    liveWindowIDs: windows.allWindowIDs())
        }
        memory.record(tiles, windowIDs: visibleWindowIDs())
        if let space = memory.currentSpace {
            snapLog("layout memory: recorded \(tiles.count) tile(s) in Space \(space)")
        }
        logOverlappingTiles("recorded layout")
    }

    /// Debug aid: a dotted window whose registry frame overlaps another dotted
    /// window means the registry is wrong, not just the gap. Report the pair
    /// and the intersection so a log from the machine is enough to see it.
    private func logOverlappingTiles(_ context: String) {
        let tiled = layout.entries.values.filter { $0.placement == .tiled }
        guard tiled.count > 1 else { return }
        for i in tiled.indices {
            for j in tiled.indices where j > i {
                let a = tiled[i], b = tiled[j]
                let overlap = a.frame.intersection(b.frame)
                guard !overlap.isNull,
                      overlap.width > 0.5, overlap.height > 0.5 else { continue }
                snapLog("\(context): overlap #\(a.windowID) \(a.frame) and #\(b.windowID) \(b.frame) by \(overlap.width)x\(overlap.height)")
            }
        }
    }

    /// A prune uses the on-screen list, which also omits minimized windows and
    /// windows on other Spaces. They still exist, so their remembered tiles
    /// must survive: prune without recording.
    private func pruneLayout(liveIDs: Set<CGWindowID>) {
        recordWorkItem?.cancel()
        recordWorkItem = nil
        let wasSuppressed = suppressRecording
        suppressRecording = true
        layout.prune(liveIDs: liveIDs)
        suppressRecording = wasSuppressed
    }

    private var rememberedLayoutForCurrentSpace: SpaceLayout? {
        guard let space = memory.currentSpace else { return nil }
        return memory.layout(space: space)
    }

    /// Start a transition: the scheduled recording is dropped and the hook is
    /// ignored until `resumeRecording`.
    private func pauseRecording() {
        suppressRecording = true
        recordWorkItem?.cancel()
        recordWorkItem = nil
    }

    private func resumeRecording(merging saved: SpaceLayout? = nil) {
        suppressRecording = false
        recordCurrentLayout(merging: saved)
    }

    /// The current display a registry entry is on. The registered screen ID is
    /// authoritative when the display still exists; the frame's centre covers
    /// a window the system moved on unplug.
    private func display(for entry: SnapEntry) -> DisplayGeometry? {
        if let display = displays.first(where: { $0.displayID == entry.screenID }) {
            return display
        }
        guard let screen = Geometry.screen(
            containing: CGPoint(x: entry.frame.midX, y: entry.frame.midY))
        else { return nil }
        let id = Geometry.screenNumber(of: screen)
        return displays.first { $0.displayID == id }
    }

    private func currentSpaceInfo() -> (id: SpaceID, uuid: String?)? {
        guard let id = spaceBridge.currentSpace() else { return nil }
        return (id, spaceBridge.spaces().first { $0.id == id }?.uuid)
    }

    private func visibleWindowIDs(_ snapshot: WindowSnapshot? = nil) -> Set<CGWindowID> {
        let snapshot = snapshot ?? windows.snapshot()
        return Set(snapshot.windows.map(\.windowID))
    }

    /// Move remembered windows back to their remembered frames. Only the
    /// windows in the layout move; everything else stays free. Accessibility
    /// work is bounded in time so the event tap is never held for long.
    @discardableResult
    private func restore(_ saved: SpaceLayout) -> Int {
        guard settings.restoreDisplayLayouts, !saved.isEmpty else { return 0 }
        let snapshot = windows.snapshot()
        var live: [CGWindowID: pid_t] = [:]
        var original: [CGWindowID: CGRect] = [:]
        for info in snapshot.windows {
            live[info.windowID] = info.pid
            original[info.windowID] = info.frame
        }
        // One Space per display: separate Spaces mean the external display's
        // visible Space is not the main display's active Space. An empty list
        // means the bridge could not tell; do not filter everything out.
        let active = spaceBridge.activeSpaces()
        let visibleSpaces: Set<SpaceID>? = spaceBridge.isAvailable && !active.isEmpty
            ? active : nil
        let moves = LayoutRestore.moves(
            for: saved, displays: displays, live: live, visibleSpaces: visibleSpaces,
            spaceOf: { [weak self] id in self?.spaceBridge.space(for: id) })
        let deadline = ProcessInfo.processInfo.systemUptime + 1.0
        var restored = 0
        for move in moves {
            if ProcessInfo.processInfo.systemUptime > deadline {
                snapLog("restore: time budget reached, \(moves.count - restored) window(s) skipped")
                break
            }
            guard let ax = windows.axElement(pid: move.pid, windowID: move.windowID,
                                             timeout: 0.25) else {
                snapLog("restore: #\(move.windowID) is gone or has no window element")
                continue
            }
            guard !windows.isExcludedFromTiling(ax) else {
                snapLog("restore: #\(move.windowID) is a dialog or full screen")
                continue
            }
            let result = windows.setFrame(ax, to: move.frame, stopAtTimeout: true,
                                          timeout: 0.25)
            guard result == .applied || result == .refused else {
                snapLog("restore: left #\(move.windowID) (\(result))")
                continue
            }
            layout.register(SnapEntry(pid: move.pid, windowID: move.windowID,
                                      frame: move.frame,
                                      originalFrame: original[move.windowID] ?? move.frame,
                                      screenID: move.displayID))
            snapLog("restore: #\(move.windowID) -> \(move.frame)")
            restored += 1
        }
        // The window server is the truth: apps can clamp a size they refuse.
        layout.refreshFrames { self.windows.liveFrame(of: $0) }
        layout.resolveScreens()
        for (id, entry) in layout.entries {
            knownTiles[id] = entry
        }
        scheduleRestoreVerification(moves, saved: saved)
        return restored
    }

    /// Some apps are still handling the display change when the restore writes
    /// their frame and clamp or undo the write afterwards. iTerm2 accepted a
    /// tile, then a couple of seconds later grew both windows to its terminal
    /// grid (973 -> 986 and 485 -> 496), leaving them overlapping. Re-check a
    /// few times after the change and re-apply only the frames that no longer
    /// match. A click, Space switch or new display change cancels the passes.
    private func scheduleRestoreVerification(_ moves: [RestoreMove], saved: SpaceLayout) {
        guard !moves.isEmpty else { return }
        restoreVerificationToken += 1
        let token = restoreVerificationToken
        let generation = memory.generation
        for delay in [1.0, 2.5, 4.0, 6.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, token == self.restoreVerificationToken,
                      generation == self.memory.generation,
                      self.settings.snappingEnabled, self.settings.restoreDisplayLayouts,
                      case .idle = self.mode
                else { return }
                let corrected = self.verifyRestored(moves)
                guard corrected > 0 else { return }
                self.layout.refreshFrames { self.windows.liveFrame(of: $0) }
                self.layout.resolveScreens()
                for (id, entry) in self.layout.entries {
                    self.knownTiles[id] = entry
                }
                self.recordCurrentLayout(merging: saved)
                self.refreshWindowMarks()
            }
        }
    }

    private func verifyRestored(_ moves: [RestoreMove]) -> Int {
        let deadline = ProcessInfo.processInfo.systemUptime + 1.0
        var corrected = 0
        for move in moves {
            guard ProcessInfo.processInfo.systemUptime <= deadline else { break }
            guard let entry = layout.entries[move.windowID], entry.pid == move.pid,
                  let live = windows.liveFrame(of: move.windowID)
            else { continue }
            guard abs(live.minX - move.frame.minX) > 2 || abs(live.minY - move.frame.minY) > 2
                    || abs(live.width - move.frame.width) > 2
                    || abs(live.height - move.frame.height) > 2
            else { continue }
            guard let ax = windows.axElement(pid: move.pid, windowID: move.windowID,
                                             timeout: 0.25) else { continue }
            let result = windows.setFrame(ax, to: move.frame, stopAtTimeout: true,
                                          timeout: 0.25)
            guard result == .applied || result == .refused else { continue }
            snapLog("restore verify: #\(move.windowID) -> \(move.frame) (was \(live))")
            corrected += 1
        }
        return corrected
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

    /// Put a dot on every tiled window and, when the setting asks for it, a
    /// 2 pt outline around a centered one, where they are visible on this
    /// Space. Windows whose frames are in flux during a drag or resize lose
    /// their mark; the others keep theirs. A window covered by another gets no
    /// mark either.
    func refreshWindowMarks() {
        let style = settings.windowMarks
        guard settings.snappingEnabled, style != .off else {
            tilingMarks.hide()
            centeredBorder.hide()
            return
        }
        if style == .tiles { centeredBorder.hide() }
        var hidden: Set<CGWindowID> = []
        switch mode {
        case .constrainedResize(_, let startFrames, _, _, _, _, _):
            hidden.formUnion(startFrames.keys)
        case .centerResize:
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
        let centered = style == .tilesAndCenter ? layout.entries.values.filter {
            $0.placement == .centered && !hidden.contains($0.windowID)
        } : []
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
        if style == .tilesAndCenter {
            centeredBorder.show(borders)
        } else {
            centeredBorder.hide()
        }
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
            spaceSwitchDragWindow = nil
            spaceSwitchDragPID = nil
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
        if !tracksNextSpaceTap { modifierTap.reset() }
        let started = ProcessInfo.processInfo.systemUptime
        defer {
            let ms = (ProcessInfo.processInfo.systemUptime - started) * 1000
            if ms > 250 {
                snapLog(String(format: "slow event type %d: %.0f ms", Int(type.rawValue), ms))
            }
        }
        if !sawFirstEvent {
            sawFirstEvent = true
            snapLog("first event received (type \(type.rawValue)) — tap is delivering")
        }
        let location = event.location
        let flags = event.flags
        // Caps Lock is remapped to F18 while it is the drag modifier. Its key
        // down/up state is the modifier; swallow the key so apps never see it.
        if type == .keyDown || type == .keyUp {
            let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
            if keyCode == kVK_F18 {
                // A recorder gets F18 so it can capture Caps Lock as part of
                // a modifier or shortcut.
                guard !isRecordingModifier else {
                    modifierTap.reset()
                    return false
                }
                guard settings.usesCapsLockModifier else {
                    capsLockHeld = false
                    modifierTap.reset()
                    return false
                }
                let isDown = type == .keyDown
                if capsLockHeld != isDown {
                    capsLockHeld = isDown
                    snapLog("caps lock modifier \(isDown ? "down" : "up")")
                    if !isDown, spaceChooserIsOpen?() == true,
                       spaceChooserShortcut?.capsLock == true {
                        spaceChooserEnd?()
                    }
                    feedModifierTap(flags: flags, capsLock: isDown)
                    if !isDown { flagsChanged(flags: flags) }
                }
                return true
            }
            // The chooser's modifier+key shortcut takes precedence over the
            // ordinary shortcut handlers.
            if spaceChooserEnabled, !isRecordingModifier,
               let shortcut = spaceChooserShortcut,
               !shortcut.modifierOnly,
               shortcut.keyCode == keyCode,
               chooserModifiers(shortcut, match: flags) {
                if type == .keyDown {
                    let isRepeat = event.getIntegerValueField(
                        .keyboardEventAutorepeat) != 0
                    let windowID = spaceSwitchDragWindow
                    let pid = spaceSwitchDragPID
                    if windowID != nil { abandonPress() }
                    return spaceChooserKeyDown?(isRepeat, windowID, pid) ?? true
                }
                _ = spaceChooserKeyUp?()
                return true
            }
            if spaceChooserIsOpen?() == true {
                if keyCode == kVK_Escape {
                    spaceChooserEnd?()
                }
                return true
            }
            // A real key while the modifier is held means the modifier was
            // used as a modifier, not tapped on its own.
            if type == .keyDown { modifierTap.markUsed() }
            // Caps Lock held and a recorded Caps shortcut matches this key.
            // Repeats do not fire the action again.
            if type == .keyDown, capsLockHeld, !isRecordingModifier,
               event.getIntegerValueField(.keyboardEventAutorepeat) == 0,
               capsShortcutHandler?(keyCode, flags) == true {
                return true
            }
            return false
        }
        switch type {
        case .leftMouseDown:
            modifierTap.markUsed()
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
            let handled = mouseDown(at: location, flags: flags)
            if case .body = mode, let target {
                spaceSwitchDragWindow = target.windowID
                spaceSwitchDragPID = target.pid
            } else {
                spaceSwitchDragWindow = nil
                spaceSwitchDragPID = nil
            }
            return handled
        case .leftMouseDragged:
            if !allowsModifierTapDuringDrag { modifierTap.markUsed() }
            return mouseDragged(to: location, flags: flags)
        case .leftMouseUp:
            modifierTap.markUsed()
            if spaceChooserIsOpen?() == true { spaceChooserDragEnd?() }
            let handled = mouseUp(at: location, flags: flags)
            spaceSwitchDragWindow = nil
            spaceSwitchDragPID = nil
            // A click may have moved focus to another window of the same app,
            // which sends no activation: remember it for the Space it is on.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                self?.noteFocusedWindow()
            }
            tryDockSync()
            return handled
        case .flagsChanged:
            feedModifierTap(flags: flags, capsLock: capsLockHeld)
            flagsChanged(flags: flags)
            return false
        default:
            return false
        }
    }

    // MARK: Mouse down

    private func mouseDown(at location: CGPoint, flags: CGEventFlags) -> Bool {
        if !missedFrames.isEmpty { settleMissedFrames() }   // the last mouse up never came
        // A click before a pending restore fires means the user is already
        // working in this Space: drop the marker without moving anything.
        spaceSettleUserInteracted = true
        restoreVerificationToken += 1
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
        resizeRequiresModifier = false
        candidate = nil
        mode = .idle
        // A press over no window prunes only with the modifier, where a seam
        // press may be about to use the layout.
        if !layout.entries.isEmpty, target != nil || isModifierHeld(flags) {
            pruneLayout(liveIDs: snapshot.liveIDs)
        }
        windows.pruneCache(liveIDs: snapshot.liveIDs)
        // A press on one of our own windows must not act on the window beneath.
        if snapshot.isCoveredByOwnWindow(location) {
            target = nil
            lastClick = nil
            mode = .passthrough
            return false
        }

        let modifierHeld = isModifierHeld(flags)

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

        // A centred window's edge starts a resize even without the modifier.
        // A tiled edge does too, but only while the constrained-resize setting
        // is on. Free windows keep the native edge resize.
        let directEdges = target.map {
            ResizeGeometry.edgeHits(in: $0.frame, at: location, band: settings.edgeBand)
        } ?? []
        let targetEntry = target.flatMap { layout.entries[$0.windowID] }
        let centredEdge = !modifierHeld && !directEdges.isEmpty
            && targetEntry?.placement == .centered
        let tiledEdge = !modifierHeld && settings.constrainTileResizeWithoutModifier
            && !directEdges.isEmpty && targetEntry?.placement == .tiled
        let seamConstrained = !modifierHeld && settings.constrainTileResizeWithoutModifier
            && directEdges.isEmpty
        if modifierHeld || centredEdge || tiledEdge || seamConstrained {
            var edges = directEdges
            if edges.isEmpty, modifierHeld || seamConstrained,
               let (info, nearEdges) = nearestResizeTarget(at: location, in: snapshot) {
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
                if modifierHeld, let last = lastEdgeClick,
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
                        resizeRequiresModifier = modifierHeld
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
                                        of: id, ax: windows.axElement(pid: e.pid, windowID: id, timeout: 0.1),
                                        fallback: e.frame)
                                }
                            }
                        }
                        mode = .constrainedResize(edges: edges, startFrames: startFrames,
                                                  neighborsByEdge: neighborsByEdge,
                                                  alliesByEdge: alliesByEdge,
                                                  resizeEdges: resizeEdgesByEdge(
                                                    edges: edges,
                                                    neighborsByEdge: neighborsByEdge,
                                                    frame: live),
                                                  startMouse: location, work: work)
                        snapLog("constrainedResize \(edges) neighbors=\(neighborsByEdge)")
                    } else {
                        resizeRequiresModifier = modifierHeld
                        mode = .centerResize(edges: edges, startFrame: live, startMouse: location, work: work)
                        snapLog("centerResize \(edges)")
                    }
                } else {
                    // Free window edge: let the app's native resize happen.
                    mode = .passthrough
                    return false
                }
                dragActive = true
                hud.hide()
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
        case .constrainedResize, .centerResize: return true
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
                                let resizeEdges, let startMouse, let work):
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
                for edge in edges {
                    let shared = !(neighborsByEdge[edge] ?? []).isEmpty
                    guard !shared || settings.snapSharedResizeToZones else { continue }
                    let proposed = ResizeGeometry.coordinate(primary, edge) + (deltas[edge] ?? 0)
                    let tolerance = shared ? CGFloat.greatestFiniteMagnitude
                                           : settings.snapTolerance
                    guard let nearest = ResizeGeometry.magnetLine(
                        edge: edge, proposed: proposed, zones: zones, tolerance: tolerance
                    ) else { continue }
                    magnetSnapped.insert(edge)
                    deltas[edge] = clampedResizeDelta(edge: edge, startFrames: startFrames,
                                                      neighbors: neighborsByEdge[edge] ?? [],
                                                      work: work,
                                                      raw: (nearest - ResizeGeometry.coordinate(primary, edge)).rounded())
                }

                // Highlight the closest edge(s) this resize can snap to on
                // release: one side, or both sides of a corner at once.
                expansion = nil
                let travelled = edges.map {
                    abs($0.isHorizontal ? location.x - startMouse.x : location.y - startMouse.y)
                }.max() ?? 0
                let hasCandidates = edges.contains { edge in
                    !(resizeEdges[edge]?.isEmpty ?? true)
                }
                if travelled > dragStartDistance, hasCandidates {
                    var proposed: [Edge: CGFloat] = [:]
                    for edge in edges {
                        proposed[edge] = ResizeGeometry.coordinate(primary, edge)
                            + (deltas[edge] ?? 0)
                    }
                    let others = layout.entries(on: layout.entries[target.windowID]?.screenID ?? 0)
                        .filter { $0.windowID != target.windowID }
                        .map { missedFrames[$0.windowID] ?? $0.frame }
                    expansion = ResizeGeometry.snapResizeFrame(
                        edges: edges, frame: primary, proposed: proposed,
                        candidates: resizeEdges, others: others
                    ).map { (edges, $0) }
                }
                if let expansion {
                    hud.show(frame: expansion.frame, belowWindowID: target.windowID, animated: true)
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

        case .body:
            if !dragActive {
                let dx = location.x - startLocation.x
                let dy = location.y - startLocation.y
                guard dx * dx + dy * dy > dragStartDistance * dragStartDistance else { return false }
                dragActive = true
                refreshWindowMarks()
            }
            if isModifierHeld(flags) {
                noteIfDragged(target, throttled: true)
                // No preview for a drag inside the window (a file, a selection).
                guard windowDragged else {
                    previewWithheld = true
                    clearCandidate()
                    return false
                }
                previewWithheld = false
                let next = Zones.candidate(at: location, draggedID: target.windowID,
                                           draggedTiled: layout.isTiled(target.windowID),
                                           layout: layout, settings: settings)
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

    private var tracksNextSpaceTap: Bool {
        !isRecordingModifier && modifierOnlySpace != nil
    }

    private func chooserModifiers(_ shortcut: Shortcut, match flags: CGEventFlags) -> Bool {
        if shortcut.capsLock && !capsLockHeld { return false }
        let modifiers = NSEvent.ModifierFlags(rawValue: UInt(flags.rawValue))
            .intersection(Shortcut.supportedModifiers)
        return shortcut.modifierFlags == modifiers
    }

    /// The mouse is down on a window. The modifier-only shortcut may fire
    /// here; it then abandons the snap sequence, switches, and moves that
    /// window to the new Space. A click on the desktop has no window and
    /// cannot trigger the switch.
    private var allowsModifierTapDuringDrag: Bool {
        spaceSwitchDragWindow != nil
    }

    /// Feed the current modifier state to the tap detector. The completed tap
    /// runs the next-Space action only when it matches the recorded shortcut.
    private func feedModifierTap(flags: CGEventFlags, capsLock: Bool) {
        guard tracksNextSpaceTap else {
            modifierTap.reset()
            return
        }
        let modifiers = NSEvent.ModifierFlags(rawValue: UInt(flags.rawValue))
            .intersection(Shortcut.supportedModifiers)
        if let tap = modifierTap.update(flags: modifiers, capsLock: capsLock) {
            if ModifierTapDetector.matches(modifierOnlySpace, tap: tap) {
                let windowID = spaceSwitchDragWindow
                let pid = spaceSwitchDragPID
                if windowID != nil { abandonPress() }
                modifierOnlySpaceHandler?(windowID)
                if let windowID, let pid {
                    bringToFrontAfterSpaceSwitch(pid: pid, windowID: windowID)
                }
            }
        } else if CGEventSource.buttonState(.hidSystemState, button: .left),
                  !allowsModifierTapDuringDrag {
            // A modifier tapped during a click on the desktop is being used,
            // not tapped on its own. A click or drag on a window is different:
            // the switch is allowed and abandons the snap sequence.
            modifierTap.markUsed()
        }
    }

    /// The Space transition and window move are asynchronous. Raise the
    /// dragged window once the new Space is settling, then again after the
    /// animation so it stays above the windows already there.
    private func bringToFrontAfterSpaceSwitch(pid: pid_t, windowID: CGWindowID) {
        for delay: TimeInterval in [0.08, 0.35] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.windows.bringToFront(pid: pid, windowID: windowID)
            }
        }
    }

    // MARK: Dock sync

    /// A switch the display accepted but the Dock may not have adopted: the
    /// Dock updates its own idea of the current desktop only for switches it
    /// performs. Handing it a window from the new Space makes it resolve
    /// "this application has windows here" and move there itself, which also
    /// puts Mission Control and the swipe base back in step.
    private var pendingDockSync: SpaceID?

    /// Moves the invisible keeper window to a Space and activates, so the Dock
    /// follows. Set by the app; nil when the keeper is unavailable.
    var dockRepair: ((SpaceID) -> Bool)?

    /// The window that was focused in each Space, so coming back to a Space
    /// restores what the user was working on instead of an arbitrary window.
    private var focusedWindowBySpace: [SpaceID: CGWindowID] = [:]

    /// Remember the focused window against the Space it belongs to. Called on
    /// app activation, after a click and when a switch lands, which is when the
    /// window being left behind is still the focused one. Main queue only: it
    /// reads the Accessibility API.
    func noteFocusedWindow() {
        guard spaceBridge.isAvailable,
              let focused = windows.focusedWindow(),
              let space = spaceBridge.space(for: focused.windowID)
        else { return }
        focusedWindowBySpace[space] = focused.windowID
    }

    /// Called by `SpaceSwitcher` once a switch was accepted. A carried window
    /// is raised by the drag paths instead, so only plain switches land here.
    func spaceSwitchLanded(destination: UInt64, movingWindow: CGWindowID?) {
        // The Space just left keeps the window that was focused in it.
        noteFocusedWindow()
        guard movingWindow == nil else { return }
        pendingDockSync = SpaceID(raw: destination)
        tryDockSync()
    }

    /// Run the pending sync when nothing else owns the focus: not while the
    /// chooser is switching on hover, and not while a window is being dragged.
    func tryDockSync() {
        guard let space = pendingDockSync else { return }
        if spaceChooserIsOpen?() == true { return }
        if CGEventSource.buttonState(.hidSystemState, button: .left) { return }
        pendingDockSync = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            self?.syncDock(on: space)
        }
    }

    private func syncDock(on space: SpaceID) {
        // The repair does not need a window in the Space: the keeper is one.
        let repaired = dockRepair?(space) ?? false
        guard spaceBridge.isAvailable else { return }
        let onSpace = windows.snapshot().windows
            .filter { spaceBridge.space(for: $0.windowID) == space }
        let target = SpaceFocus.target(
            onSpace: onSpace,
            remembered: focusedWindowBySpace[space],
            frontPID: NSWorkspace.shared.frontmostApplication?.processIdentifier)
        guard let target else {
            snapLog("dock sync: no window on \(space) "
                    + "(repair \(repaired)); leaving the Dock as it was")
            return
        }
        windows.bringToFront(pid: target.pid, windowID: target.windowID)
        snapLog("dock sync: raised window #\(target.windowID) of \(target.ownerName) "
                + "on \(space) (repair \(repaired))")
    }

    /// The drag modifier: the F18 state when Caps Lock is the modifier, the
    /// recorded ⌘⌃⌥⇧ combination otherwise.
    private func isModifierHeld(_ flags: CGEventFlags) -> Bool {
        settings.isDragModifierHeld(in: flags, capsLockHeld: capsLockHeld)
    }

    private func flagsChanged(flags: CGEventFlags) {
        if spaceChooserIsOpen?() == true,
           let shortcut = spaceChooserShortcut, !shortcut.capsLock {
            let held = NSEvent.ModifierFlags(rawValue: UInt(flags.rawValue))
                .intersection(Shortcut.supportedModifiers)
            if !held.isSuperset(of: shortcut.modifierFlags) {
                spaceChooserEnd?()
            }
        }
        if !resizeRequiresModifier, isResizing { return }
        guard !isModifierHeld(flags) else { return }
        switch mode {
        case .constrainedResize(_, let startFrames, _, _, _, _, _):
            dropPostponedResize()
            unresponsive.removeAll()
            missedFrames.removeAll()
            restoreFrames(startFrames)
            mode = .swallowing
            clearCandidate()
        case .centerResize(_, let startFrame, _, _):
            dropPostponedResize()
            unresponsive.removeAll()
            missedFrames.removeAll()
            if let target { restoreFrames([target.windowID: startFrame]) }
            mode = .swallowing
            clearCandidate()
        case .body:
            previewWithheld = false
            if dragActive {
                clearCandidate()
            }
        case .idle, .passthrough, .swallowing:
            break
        }
    }

    // MARK: Mouse up

    private func mouseUp(at location: CGPoint, flags: CGEventFlags) -> Bool {
        flushPostponedResize()
        switch mode {
        case .constrainedResize(_, let startFrames, let neighborsByEdge, let alliesByEdge, _, _, _):
            // Release inside empty space: snap every window on the line to
            // the offered edge.
            if let target, let primary = startFrames[target.windowID], let expansion {
                for (id, start) in startFrames {
                    var frame = start
                    for edge in expansion.edges {
                        let delta = ResizeGeometry.coordinate(expansion.frame, edge)
                            - ResizeGeometry.coordinate(primary, edge)
                        let near = id == target.windowID
                            || (alliesByEdge[edge]?.contains(id) ?? false)
                        let far = neighborsByEdge[edge]?.contains(id) ?? false
                        if near || far {
                            frame = ResizeGeometry.adjustedFrame(frame, edge: edge,
                                                                 delta: delta, primary: near)
                        }
                    }
                    applyFrame(id: id, frame: frame)
                }
            }
            settleMissedFrames(clamping: Array(startFrames.keys))
            Haptics.levelChange()
            resetDrag()
            return true
        case .centerResize:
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
        if previewWithheld, isModifierHeld(flags), let target {
            noteIfDragged(target)
            if windowDragged, candidate == nil {
                candidate = Zones.candidate(at: location, draggedID: target.windowID,
                                            draggedTiled: layout.isTiled(target.windowID),
                                            layout: layout, settings: settings)
            }
        }
        let dragged = isModifierHeld(flags) && windowDragged
        guard let target,
              isModifierHeld(flags),
              let candidate,
              dragged,
              let ax = axElement(for: target)
        else {
            // A plain click is not worth a line: log only a press that
            // actually dragged or previewed a zone.
            if dragActive || previewWithheld {
                snapLog("mouseUp no-commit (modifierHeld=\(isModifierHeld(flags)) candidate=\(candidate != nil) dragged=\(dragged))")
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
        pruneLayout(liveIDs: snapshot.liveIDs)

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
        for assignment in SnapAllPlanner.assign(candidates, gap: settings.gap, settings: settings) {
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
        pruneLayout(liveIDs: snapshot.liveIDs)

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
        var occupied: [CGDirectDisplayID: [CGRect]] = [:]
        for entry in layout.entries.values {
            occupied[entry.screenID, default: []].append(entry.frame)
        }
        for assignment in ZoneAdoption.assign(candidates, tolerance: settings.adoptTolerance,
                                              occupied: occupied) {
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

    /// For each resized free edge, the candidate edges the moving side can
    /// snap to: every zone edge on that axis, the tile's own edge, and the
    /// near edge of every other tile (one gap away). Overlapping candidates
    /// are rejected when the frame is chosen.
    private func resizeEdgesByEdge(edges: [Edge], neighborsByEdge: [Edge: [CGWindowID]],
                                   frame: CGRect) -> [Edge: [CGFloat]] {
        guard let target,
              let screen = Geometry.screen(containing: CGPoint(x: frame.midX, y: frame.midY))
        else { return [:] }
        let screenID = Geometry.screenNumber(of: screen)
        let work = workArea(around: frame)
        let g = settings.gap
        let zoneFrames = Zones.gridZones(work: work, gap: g) + [work]
        let others = layout.entries(on: screenID).filter { $0.windowID != target.windowID }
        var result: [Edge: [CGFloat]] = [:]
        for edge in edges where (neighborsByEdge[edge] ?? []).isEmpty {
            var candidates: [CGFloat]
            switch edge {
            case .right:  candidates = zoneFrames.map(\.maxX)
            case .left:   candidates = zoneFrames.map(\.minX)
            case .bottom: candidates = zoneFrames.map(\.maxY)
            case .top:    candidates = zoneFrames.map(\.minY)
            }
            candidates.append(ResizeGeometry.coordinate(frame, edge))
            for other in others {
                switch edge {
                case .right:  candidates.append(other.frame.minX - g)
                case .left:   candidates.append(other.frame.maxX + g)
                case .bottom: candidates.append(other.frame.minY - g)
                case .top:    candidates.append(other.frame.maxY + g)
                }
            }
            switch edge {
            case .right:
                candidates = candidates.filter { $0 >= frame.minX + settings.minWindowWidth }
            case .left:
                candidates = candidates.filter { $0 <= frame.maxX - settings.minWindowWidth }
            case .bottom:
                candidates = candidates.filter { $0 >= frame.minY + settings.minWindowHeight }
            case .top:
                candidates = candidates.filter { $0 <= frame.maxY - settings.minWindowHeight }
            }
            let lo = edge.isHorizontal ? work.minX : work.minY
            let hi = edge.isHorizontal ? work.maxX : work.maxY
            candidates = candidates.filter { $0 >= lo - 0.5 && $0 <= hi + 0.5 }.sorted()
            var unique: [CGFloat] = []
            for candidate in candidates
            where unique.last.map({ abs($0 - candidate) > 0.5 }) ?? true {
                unique.append(candidate)
            }
            result[edge] = unique
        }
        return result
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

    /// Put frames back after a cancelled resize without holding the event tap:
    /// short AX timeouts, one write, no read-back.
    private func restoreFrames(_ frames: [CGWindowID: CGRect]) {
        for (id, frame) in frames {
            let pid = layout.entries[id]?.pid ?? target?.pid
            guard let pid,
                  let ax = windows.axElement(pid: pid, windowID: id, timeout: 0.1) else { continue }
            windows.restoreFrame(ax, to: frame)
            layout.updateFrame(id, frame: frame)
        }
    }

    private func applyFrame(id: CGWindowID, frame: CGRect, whileDragging: Bool = false,
                            timeout: Float? = nil) {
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
        // Drag writes are best-effort: the final frame follows. A bound keeps
        // one slow app from holding every drag event for the full timeout.
        let writeTimeout: Float? = whileDragging ? 0.1 : timeout
        let result = windows.setFrame(ax, to: frame, stopAtTimeout: whileDragging,
                                      timeout: writeTimeout)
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
        if !whileDragging, timeout == nil, result != .unresponsive,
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
        AXUIElementSetMessagingTimeout(ax, 0.2)
        defer { AXUIElementSetMessagingTimeout(ax, 0) }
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
            for (id, frame) in missed {
                self.applyFrame(id: id, frame: frame, timeout: 0.1)
            }
            self.layout.refreshFrames { self.windows.liveFrame(of: $0) }
            // Pull back any window whose app clamped its size and left it overhanging a screen edge.
            for id in clampedIDs where missed[id] == nil {
                guard let entry = self.layout.entries[id],
                      let ax = self.windows.axElement(pid: entry.pid, windowID: id) else { continue }
                let clamped = self.clampedToScreen(entry.frame, requested: entry.frame)
                if clamped != entry.frame {
                    self.windows.setFrame(ax, to: clamped, stopAtTimeout: true, timeout: 0.1)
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
        resizeRequiresModifier = false
        candidate = nil
        mode = .idle
        hud.hide()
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
