# Snapping

A macOS window-snapping and layout-management app. Hold the modifier
combination of your choice while dragging any window: a translucent preview
shows the region the window will snap to, updating live as you drag. Release
to snap.

Requires macOS 13+. Lives in the menu bar (grid icon). Version 1.7.

## Mechanics

- **Drag modifier** (default ⌘ Command, any combination of ⌘⌃⌥⇧): windows
  only snap while it is held. Releasing it mid-drag cancels the preview. Click
  the control in Settings and press the keys to record a new combination.
  By default any combination that contains the modifier triggers; **Strict
  Modifier Matching** (off by default) requires exactly that combination, so
  adding another ⌘⌃⌥⇧ key cancels the preview.
- **Zone map** (off by default, optional): while dragging, all 18 snap targets
  (plus any void zones) are drawn as faint outlines (widths ⅓ / ½ / ⅔ ×
  left/right × top-half/bottom-half/full-height), with the active target
  highlighted by a translucent preview.
- **Void zone**: beside a tiled window that doesn't span the full width (or
  height), an extra target fills the uncovered space — otherwise a tile wider
  than half would leave no landing zone for the remainder. It is offered full
  height and split vertically into top/bottom halves, and only along a window's
  seam and within that window's extent (no accidental full-width bands).
  Fixed-grid targets that still fit beside the tile are preserved, so ⅓ and
  quarter targets remain available inside the void; the void takes over only
  where a grid target would land on the tile. Beside a ⅓ tile the two-thirds
  remainder is narrowed to the centre ⅓ next to the tile: the outer ⅓ is
  already a grid zone, so the wide ⅔ no longer hides the centre tile.
- **Selection** is a pure function of the cursor position: distance from a side
  edge picks the width (⅓ near the edge, ½ further in, ⅔ near the middle);
  cursor in the top/bottom 35% picks top/bottom half, middle gives full height.
  Same position always gives the same zone.
- **Menu bar / top 50 pt below the menu bar** → fill screen (not native fullscreen).
- **Hover an already-snapped window's edge band** → split its region in two
  (quarters); the neighbor takes the complement.
- **Gaps**: full gap at screen edges; each window leaves half a gap at shared
  internal edges, so neighbors sit exactly one gap apart. Gap 0 tiles exactly.
- **Window markers** (on by default): a 4 pt (2 pt radius) dot in the system
  window-background colour at the top-left corner of every tiled window, set
  slightly outside the rounded frame so it reads as part of it, and a 2 pt
  outline in the same colour around a centered window, set 2 pt clear of it and
  following the system's rounded corners.
  Windows covered by another window get no mark. A window loses its mark only
  while it is actually being moved or resized; the others keep theirs.
- **Adoption** (on by default): windows that are already sitting on a zone
  when Snapping starts — grid zones or the fill-screen target, within the
  adoption margin (default 4 pt) — are treated as tiled and aligned exactly to
  that zone. Tiles and centered windows are remembered per window, so leaving a
  Space and coming back restores a layout that was adjusted off the stock grid;
  only windows never managed are adopted from the zones on arrival. The
  pre-adoption frame is kept, so dragging a window away restores its size if
  that option is on. Dialogs, sheets,
  floating panels and native full-screen windows are never adopted.

### Window interactions (modifier held)

- **Constrained resize**: drag a shared edge (or corner) between tiled windows —
  the grid line(s) move and every window touching them resizes live, respecting
  minimum sizes. A corner moves both lines, including the diagonal tile at a
  four-window junction. Presses in the gap seam work too. Releasing the modifier
  mid-drag reverts. When a dragged edge has no neighbouring window, the empty
  zone beside it is highlighted while dragging and, on release, the window
  expands to fill it (a 10 pt magnet also snaps the edge to zone lines).
- **Edge snap**: modifier-double-click a shared edge — it jumps to the nearest
  stock zone division (⅓ / ½ / ⅔ across, ½ vertically), resizing the windows on
  both sides.
- **Swap**: drag a tiled window onto another tiled window's interior — they
  exchange regions on release.
- **Takeover**: drag a free window onto a tiled window's interior — the tiled
  one becomes free at the dragged window's original position and size, and the
  free one takes the region. When the dragged window was a centered one, the
  tile that lands in the centre is brought to the front.
- **Center**: modifier-double-click any window's title bar — tiled or free, it
  is enlarged to 80% of the screen (keeping the screen's proportions), centered
  on the work area and brought to the front. Double-click again undoes the
  centering: the window returns to the exact position and size it had just
  before (its tile, or its free frame). Only one window is centred on a
  display at a time: centring another sends the old centre back to its tile,
  or swaps it with the new window when it had no tile.
- **Center resize**: drag an edge of a centered window — it resizes about its
  fixed center; a corner resizes both dimensions, following the diagonal
  resize cursor out to the rounded corner.
- **Edge snap-resize**: drag an edge of a free window — the dragged edge follows
  the corresponding edge of the highlighted landing zone, live.
- **Drag away**: dragging a snapped window without the modifier detaches it;
  with "Restore Size When Dragging Away" enabled it returns to its pre-snap
  frame anchored under the cursor.

- **Snap all**: menu item / global shortcut — every open window on the current
  Space is moved to the closest free landing zone on its screen (best-matching
  windows choose first; equal matches go to the same window every time).
  Windows with no zone left stay free. A lone window on a screen may also take
  the whole screen, but only when it is already larger than the biggest grid
  zone (the 2/3 one). Dialogs, sheets, panels and full-screen windows are left
  alone.
- **Bring to Center**: menu item / global shortcut — centers the focused window
  exactly like a modifier-double-click on its title bar (and un-centers it if it
  is already centered). Dialogs and full-screen windows are left alone.
- **Display-set layout memory** (on by default): Snapping remembers the tiled
  windows of each display arrangement and Space. When the same displays return
  in the same arrangement (unplug/replug), the current Space
  moves its remembered windows to their remembered tiles immediately; every
  other Space with a layout under that set restores the first time it is
  activated. Only remembered windows move — every other window stays free. No
  Snap All and no adoption run automatically, and a changed arrangement or
  resolution is a different set, so it does not restore. The memory lasts for
  the app session only: nothing is written to disk and a relaunch starts
  empty. Frames are stored relative to each display's visible area and clamped
  if the Dock or menu bar changed. A click or drag before a pending Space
  restore cancels it. The private CoreGraphics Space API is only used when its
  symbols exist; without it Spaces are identified by their visible windows and
  only the current Space can be remembered. Displays that use separate Spaces
  are treated as one visible desktop in this version.
- **Display changes**: adding, removing or rearranging displays hides any
  overlay, drops tiles whose windows are gone, re-resolves which display every
  tile is on, and applies the display-set layout memory above.

Edge/body resize interactions use an active event tap so the native
resize/zoom is suppressed while we drive frames; ordinary moves stay native.

## Build & run

```sh
./Scripts/make_app.sh     # swift build -c release + assemble .build/Snapping.app
open .build/Snapping.app
swift test                # unit tests for the zone, layout and settings logic
```

Pushing a `v*` tag (or running the **Build** workflow manually) produces an
unsigned `.app` zip as a GitHub Actions artifact. The release asset is then made
locally from that artifact with `Scripts/publish_release.sh`: it signs the app
with the Developer ID Application certificate, notarizes and staples it. The CI
artifact itself stays unsigned. `SKIP_SIGN=1` skips codesigning and writes to
`.build/ci/`, so an unsigned build can never replace the locally signed bundle
(the Accessibility grant is tied to its signature).

On first launch, grant the accessibility permission ("Device Control and Data
Access" on recent macOS). The build script signs with a local development
certificate (`Scripts/dev-cert/`, created once) so the permission survives
rebuilds; without it the signature is ad-hoc and the grant resets per build. The
bundle is assembled beside the target and swapped in only once it is complete,
so a failed build never leaves a half-written app, and it is signed with the
hardened runtime.

## Release and integration branches

`main` only ever contains released code. Work happens on an **integration
branch**:

1. **Start the next cycle.** After a release and its cleanup, create the next
   integration branch from `main`, one minor version above the release (`1.5`
   after `v1.4`), check it out locally and bump the version on it.
2. **Work there.** Fixes, additions and features all go on that branch. Push it
   to `origin` when asked; `main` is not touched.
3. **Release.** Run `Scripts/release.sh 1.7`. It pushes the integration branch,
   squash-merges it onto `main` as one commit, tags `v1.7`, pushes `main` and the
   tag, waits for the Build workflow, then signs, notarizes, staples and
   publishes the release asset. The squash commit's body lists each of the
   branch's commit subjects on its own line. `--dry-run` prints the plan without
   changing anything; `--resume` finishes an existing tag after a failed
   workflow or an interrupted publish.
4. **Clean up.** Delete the integration branch locally (`git branch -D 1.7`) and
   on `origin`, then start the next branch from the new `main`.

The version on the integration branch is the version that will be released:
`CFBundleShortVersionString` and `CFBundleVersion` in `Scripts/make_app.sh`, the
fallback in `AppInfo.swift`, and the version line in this README.

### Signing and notarizing a release

CI only builds and tests the app; its artifact is unsigned. The release asset is
signed locally, so the Developer ID certificate and the notary credentials never
go to GitHub.

Prerequisites (once):

- A **Developer ID Application** certificate in the login keychain. The script
  picks the first one; set `SIGN_IDENTITY` to choose another.
- Notary credentials in a keychain profile named `snapping-notary` (or set
  `NOTARY_PROFILE`). Use either an **app-specific password** or an App Store
  Connect **API key**.

  The app-specific password is generated (not your Apple ID password) at
  appleid.apple.com → Sign-In and Security → App-Specific Passwords; two-factor
  authentication must be on, and it is shown only once. Omit `--password` and
  `notarytool` asks for it with a secure prompt:

  ```sh
  xcrun notarytool store-credentials snapping-notary \
    --apple-id "you@example.com" --team-id "TEAMID"
  ```

  For an API key, create one in App Store Connect → Users and Access →
  Integrations → App Store Connect API, download the `.p8` once, then:

  ```sh
  xcrun notarytool store-credentials snapping-notary \
    --key /path/to/AuthKey_XXXXXXXXXX.p8 \
    --key-id XXXXXXXXXX --issuer "TEAM-API-ISSUER-UUID"
  ```

  The issuer is omitted for an Individual API key. The key's contents are
  copied into the Keychain item, so the `.p8` can be deleted afterwards; it is
  needed again only to set up another Mac.
- `gh` authenticated for the repository.

`Scripts/release.sh` runs this step automatically. To redo only the publish step
for an existing tag after, say, a notarization failure:

```sh
Scripts/publish_release.sh v1.7
```

Pass a notes file (`Scripts/publish_release.sh v1.7 release-notes.md`) to
control the text; without one, the new release gets GitHub-generated notes.

The script:

- finds the newest successful Build run for the tag and checks that its commit
  is the tag;
- downloads the `Snapping-vX.Y` artifact and checks the bundle identifier and
  version;
- signs with `Developer ID Application` using `--options runtime --timestamp`;
- submits the app to the notary service, waits, staples and validates it, then
  checks it with `spctl`;
- zips it with `ditto` and creates the release, or replaces the existing asset.
  A new release gets generated notes unless a file is supplied; an existing
  release keeps its notes unless a file is supplied.

Release notes for a signed build should say the app is signed, notarized and
stapled; the old “Open Anyway” step no longer applies. Users still grant
Accessibility on first launch.

## Menu and settings

The menu bar item contains:

- **Snapping Active** (checkbox) — unchecking temporarily disables snapping.
  With no accessibility permission the item becomes an
  "Accessibility Permission Required — Click to Grant" action.
- **Snap All Windows to Nearest Zone** — shows its global shortcut (default
  ⌃⌥⇧⌘S).
- **Bring to Center** — shows its global shortcut (default ⌃⌥⇧⌘T).
- **Settings…** (⌘,) — opens the settings window, always centered on screen.
- **Check macOS Tiling Settings…** (macOS 15+) — runs the check described below
  on demand.
- **Quit Snapping** (⌘Q).

Settings window options (each with a tooltip): launch at login, drag modifier
(click and press the keys), strict modifier matching (default off — any
combination containing the modifier triggers), restore size when dragging away, restore layouts when displays
return (default on — see display-set layout memory), show zone map while dragging, mark managed
windows, adopt windows
already on a zone (with an adoption margin of 2, 4, 8, 12 or 20 pt), snap free
window edges to zones (default off — free windows keep the app's native edge
resize), gap, debug logging (default off — see Debugging), and the two global
shortcuts (click a shortcut button, then press the new combination; Esc cancels,
Delete clears).

Fill-screen at the menu bar and snapping to screen sides are always enabled.

On macOS 15 and later, on launch, when the drag modifier is changed, and from
**Check macOS Tiling Settings…** in the menu, Snapping checks macOS's own window
tiling. If **“Drag windows to left or right edge of screen to
tile”** is on, it warns with instructions to disable it (System Settings →
Desktop & Dock → Windows); if the drag modifier involves Option and **“Hold
option key while dragging windows to tile”** is on, it warns about that too.
macOS enables both by default.

The app icon is `Resources/AppIcon-1024.png` (built into `AppIcon.icns`); the
menu-bar symbol is unchanged.

## Layout

| File | Role |
|---|---|
| `EventTap.swift` | active session CGEventTap, event swallowing |
| `DragProcessor.swift` | modifier-drag / resize / double-click state machine |
| `ResizeGeometry.swift` | edge hit testing and resize arithmetic (clamping, magnet, shared grid lines) |
| `SnapAllPlanner.swift` | which window takes which zone in Snap All |
| `ZoneAdoption.swift` | which windows are already on a zone at start |
| `TilingIndicator.swift` | the dot drawn on every tiled window |
| `CenteredBorder.swift` | the outline drawn around a centered window |
| `Zones.swift` | zone geometry and cursor-based selection |
| `SnapLayout.swift` | tiled/centered window registry |
| `DisplaySet.swift` | display identities, display-set key, display-local frames |
| `DisplayLayoutMemory.swift` | per (display set, Space) layout memory and restore planning |
| `SpaceBridge.swift` | private Space API bridge + visible-window fallback |
| `CenterEviction.swift` | which window leaves the centre when another is centred |
| `PreviewHUD.swift` | active-target preview panel |
| `ZoneMapOverlay.swift` | full-screen faint zone map |
| `WindowSystem.swift` | CGWindowList discovery + AX frame control |
| `Settings.swift` | preferences |
| `SettingsWindow.swift` | settings window + shortcut recorder |
| `HotKeys.swift` | global Carbon hot keys |
| `Geometry.swift` | CG ↔ AppKit coordinate conversion |
| `AppDelegate.swift` | menu bar item, menu, hot key wiring, permission timer |
| `Log.swift` | debug log file |
| `SystemTiling.swift` | reads the macOS window tiling switches |
| `SnappingActiveMenuItemView.swift` | the "Snapping Active" menu row with the modifier hint |
| `AppInfo.swift`, `Haptics.swift`, `main.swift` | version, haptic feedback, entry point |

## Debugging

Debug logging is **off by default**; turn on **Enable logging** in Settings to
record actions and window moves. The file is `~/Library/Logs/Snapping.log`
(rotated to `Snapping.log.1` at 1 MB), and enabling the option writes a line
with the app version so a report has its context. Launch arguments: `--settings`
opens the settings window,
`--snapshot <path>` (with `--settings`) saves a PNG of it, `--snap-all` runs
Snap All shortly after launch.

If the event tap ever holds input — clicks or keys stall while the pointer still
moves — stop it without killing the app by resetting its Accessibility grant
from a terminal:

```sh
tccutil reset Accessibility app.snapping.Snapping
```

The app notices within two seconds and stops the tap; its layout stays in
memory. Re-grant Accessibility only after relaunching the fixed build.

## Roadmap

- Per-display gap overrides
- Layout memory across app relaunches (match windows by app and title)

## License

Released under the [MIT License](LICENSE).
