# Snapping

A macOS window-snapping and layout-management app. Hold the modifier
combination of your choice while dragging any window: a translucent preview
shows the region the window will snap to, updating live as you drag. Release
to snap.

Requires macOS 13+. Lives in the menu bar and shows the desktops as small squares. Version 1.11.

## Install

1. Download `Snapping-v1.9.zip` from
   [Releases](https://github.com/straficchio/Snapping/releases).
2. Unzip it and move `Snapping.app` to `/Applications`.
3. Open the app. On first launch it asks for Accessibility permission
   (“Device Control and Data Access” on recent macOS). Grant it in System
   Settings → Privacy & Security → Accessibility, then launch the app again if
   it did not start snapping immediately.
4. Optionally enable **Launch at Login** in Snapping’s settings.

The release asset is signed with a Developer ID certificate, notarized and
stapled, so Gatekeeper opens it normally. Updating replaces the app bundle; the
Accessibility grant is tied to the signing identity and survives the update.

## Use

### Snap a window

- **Drag modifier** (default ⌘ Command; any combination of ⌘⌃⌥⇧): windows only
  snap while it is held. Releasing it mid-drag cancels the preview. Record a new
  combination in Settings: click the modifier control and press the keys.
- **Strict Modifier Matching** (off by default) requires exactly the recorded
  combination; otherwise any combination that contains it triggers.
- **Snap targets**: the screen is divided into 18 landing zones — widths ⅓ / ½ /
  ⅔ × left/right × top half/bottom half/full height. A display whose work area
  is at least 1600×1000 points (the virtual resolution, so a HiDPI mode change
  counts) adds ¼ / ¾ widths and top/bottom ⅓ heights, for 50 targets. Drag near
  a screen edge or into a corner and release on the highlighted preview.
- **Void zones**: beside a tiled window that does not span the full width or
  height, an extra target fills the uncovered space. It follows the window’s
  seam and extent, is split into top/bottom halves, and keeps grid targets that
  still fit beside the tile. Beside a ⅓ tile the wide remainder is narrowed to
  the centre ⅓ so the outer grid zone stays reachable.
- A free centre third is offered full height when the cursor is in the middle
  band, even though the side-anchored grid has no column for it. This is the
  gap left between, for example, a top-left ⅓ × ½ tile and a bottom-right
  ⅓ × ½ tile.
- **Selection** is a pure function of the cursor position: distance from a side
  edge picks the width, the top/bottom 35% picks a half, the middle gives full
  height. On a large display the outer 12% picks a quarter, 12–24% a third,
  24–36% a half, 36–44% two thirds and the remaining centre band three
  quarters; vertically the top/bottom 20% picks a third. The same position
  always gives the same zone.
- **Menu bar / top 50 pt** below the menu bar fills the screen (not native
  fullscreen).
- **Gaps**: a full gap at screen edges and half a gap at shared internal edges,
  so neighbours sit exactly one gap apart. Gap 0 tiles exactly.
- **Window markers** (Tiles and center by default): a dot at the top-left
  corner of every tiled window and an outline around a centred one. Only tiles
  keeps the dots and omits the centred outline; Off hides both. Covered windows
  lose their mark; a window loses its mark only while it is being moved or
  resized.
- **Adoption** (on by default): when Snapping starts, windows already within the
  chosen distance of a zone (default 4 pt, or Never) are treated as tiled and
  aligned to it. A zone occupied by a tiled window is never adopted by another
  window. Dialogs, sheets, floating panels and native full-screen windows are
  never adopted.

### Window interactions

Zone previews, swap, takeover and centring need the drag modifier. Edge
resizing of managed windows does not.

- **Constrained resize**: drag a shared edge or corner between tiled windows.
  The grid line(s) move and every window touching them resizes live, respecting
  minimum sizes. Releasing the modifier mid-drag reverts the resize. Without
  the modifier this only happens while **Constrain tile resize without
  modifier** is on (the default); pressing the seam between two tiles then
  starts the same resize, and every tile along the line follows. With **Snap
  shared tile edges to zones** (default on), the shared edge snaps to the
  closest zone boundary instead of allowing any position in between.
- **Void resize**: drag a tiled edge with no neighbour. With **Constrain tile
  resize without modifier** on, this also works without the modifier, growing
  or shrinking. As soon as the side moves, Snapping offers the closest zone
  edge or neighbouring tile edge and snaps to it on release. It never offers a
  frame that would overlap an existing tile, so the gaps and minimum sizes are
  respected. A corner drag snaps both sides at once. With the setting off,
  tiled edges keep the window's native resize.
- **Edge magnet**: within 10 pt, a free edge snaps to zone lines.
- **Edge snap**: modifier-double-click a shared edge to move it to the nearest
  stock division (⅓ / ½ / ⅔ across, ½ vertically), resizing both sides.
- **Swap**: drag a tiled window onto another tiled window’s interior; they
  exchange regions on release.
- **Takeover**: drag a free window onto a tiled window; the tiled one becomes
  free at the dragged window’s original position and the free one takes the
  region.
- **Center**: modifier-double-click a title bar to enlarge the window to 80% of
  the screen, centred and brought to the front. Double-click again to undo it
  exactly. Only one window is centred per display.
- **Center resize**: drag an edge of a centred window; it resizes about its
  fixed centre, with or without the modifier.
- **Drag away**: dragging a snapped window by its body without the modifier
  detaches it; with **Restore Size When Dragging Away** enabled it returns to
  its pre-snap frame under the cursor.

### Snap All and Bring to Center

- **Snap all** (menu / global shortcut, default ⌃⌥⇧⌘S): moves every open window
  on the current Space to the closest free landing zone on its screen.
  Best-matching windows choose first; equal matches go to the same window every
  time. Windows with no zone left stay free. A lone window that is already
  larger than the biggest grid zone may also take the whole screen. Dialogs,
  sheets, panels and full-screen windows are left alone.
- **Bring to Center** (menu / global shortcut, default ⌃⌥⇧⌘T): centres the
  focused window, or un-centres it, like a modifier-double-click on its title
  bar.

### Display-set layout memory

Snapping remembers the tiled windows of each display arrangement and Space for
the current app session. When the same displays return in the same arrangement
(unplug/replug), the current Space moves its remembered windows to their
remembered tiles immediately; every other Space with a layout under that set
restores the first time it is activated.

- Only remembered windows move. Every other window stays free; no Snap All and
  no adoption run automatically.
- A changed arrangement or resolution is a different display set and does not
  restore.
- A missing or minimised window leaves its tile empty.
- A click or drag before a pending Space restore cancels it.
- Frames are stored relative to each display’s visible area and clamped if the
  Dock or menu bar changed.
- macOS can take a few seconds to settle a display change; Snapping re-checks
  restored frames for a few seconds so an app that resizes itself late does not
  leave windows overlapping.
- The memory is in-memory only. Nothing is written to disk; a relaunch starts
  empty.
- **Restore Layouts When Displays Return** (on by default) controls this
  feature.

### Caps Lock as a modifier

Caps Lock can be recorded in the drag modifier and in any global shortcut. When
at least one recording uses it, Snapping remaps Caps Lock to F18 through the HID
`UserKeyMapping`; the key no longer locks caps and its LED stays off. Remove it
from every recording (or quit) and Caps Lock returns.

- In the drag modifier recorder, press Caps Lock as part of the combination,
  alone or with ⌘⌃⌥⇧. The modifier is shown as `⇪`.
- In a shortcut recorder, press Caps Lock, then the key; the shortcut is shown
  as `⇪` followed by the key. The event tap matches it globally and swallows
  the key, so a Caps Lock shortcut is not sent to the focused app.
- The event tap turns F18 back into the modifier and eats the key. The remap
  needs Accessibility; without the tap, Snapping gives Caps Lock back.
- If Caps Lock is already remapped by another tool (Hyperkey, Karabiner or a
  manual `hidutil` mapping), Snapping warns when a recorder starts; it does not
  take the mapping over. Quit or remove the other tool and record again.
- A crash can leave Caps Lock remapped until you log out or run:

  ```sh
  hidutil property --set '{"UserKeyMapping":[]}'
  ```

### Cycling Spaces

**Switch to Next Space Shortcut** (unset by default) cycles to the next normal
desktop of the display under the mouse pointer, wrapping from the last one to
the first.

- Click the shortcut control and press the keys to set it, or tap a modifier
  (Caps Lock included) and release it without pressing another key. The
  modifier-only form switches on release, ignores a hold longer than 500 ms,
  and is only available for this action. It can be recorded while **Use Space
  chooser** is off; turning the chooser on clears such a shortcut.
- The modifier-only form also works while a window is held with the mouse
  button down. The switch carries that window to the destination Space, keeps
  it in front of the windows already there, and the drag continues, so it can
  be dropped there.
- Click the control and then click anywhere else to clear it. With no
  shortcut the global hot key is off, but **Switch to Next Space** still works
  from the menu.
- A key combination is registered as a global hot key; a modifier tap is
  matched by the event tap. With **Use Space chooser** on, the next-Space
  shortcut is also handled by the event tap so it can see the key press,
  autorepeat and modifier release. None of this needs Snapping to be
  frontmost.
- Snapping switches with SkyLight’s bridged window-management operations — the
  same three requests the Dock sends: show the destination Space, make it
  current, hide the other normal desktops. On macOS 27 the plain
  `SLSShowSpaces`/`SLSHideSpaces` calls are refused outside the Dock, and
  setting the current Space alone leaves the windows of several Spaces on
  screen; the bridged operations are accepted. On a release without them,
  Snapping falls back to the direct CoreGraphics switch. No system shortcut is
  created, enabled or changed.
- Full-screen and Split View Spaces are detected from their Space type and
  skipped; the cycle covers normal desktops only. If one of them is current,
  the next action leaves it and goes to the next normal desktop in Mission
  Control order.

#### Space chooser (optional)

**Use Space chooser** is off by default. When enabled, **Switch to next space**
must be a modifier plus a normal key, with Caps Lock allowed as the modifier.
Enabling the chooser with a modifier-only shortcut clears that shortcut to
**None**; record a modifier and key to use the chooser.

- The first key press switches to the next normal desktop immediately. The
  floating, task-switcher style strip of Space snapshots appears after about
  300 ms; if the modifier is released before then, the switch stays and the
  chooser never shows, so a quick tap does not flicker. The selected desktop
  is outlined.
- Keep the modifier held and press the key again to advance through the
  Spaces, wrapping at the end.
- Moving the pointer over a card selects and switches to that Space. A pointer
  that is already over the strip when it appears does nothing until it moves.
  Clicking a card dismisses the chooser and keeps it, even while the modifier
  is still held.
- If a window is being dragged with the mouse button held, opening the chooser
  carries that window to each selected Space, keeps it in front of the windows
  already there, and it can be dropped there.
- Release the modifier to dismiss the chooser. The last selected Space stays
  active.
- The snapshots use `SLSHWCaptureSpace` in SkyLight and are taken without
  changing the active Space. The menu-bar overlay is excluded from them.
- The feature requires Screen Recording permission. macOS asks for it when
  **Use Space chooser** is turned on; on macOS 27 the first direct capture also
  shows a one-time “bypass the system private window picker” consent, where
  **Allow** must be chosen. If access is denied the chooser still switches
  Spaces but shows “No snapshot” placeholders.
- Full-screen and Split View Spaces are not included.

### Menu and settings

The menu-bar item can show the plain icon (the default), only the current
desktop of each display, or every desktop. In the desktop views each square
carries its desktop number, grouped by display. The groups follow the physical
display arrangement: left-to-right for a horizontal row, top-to-bottom for a
vertical stack, and otherwise rows top-to-bottom with each row left-to-right.
With all desktops shown, the current one is filled black with a white number
and the others are outlined; with only the active desktops, the current one is
outlined too. The outline follows the menu-bar foreground color. Full-screen
and Split View Spaces are not numbered desktops and are not shown.

The menu contains **Snapping Active**, **Snap All Windows**, **Bring to
Center**, **Switch to Next Space**, **Settings…** (⌘,), **Check macOS
Tiling Settings…** (macOS 15+) and **Quit**.

Settings options, each with a tooltip:

- launch at login;
- Show Spaces in Menu bar: Icon, Only active or All spaces;
- drag modifier and strict modifier matching;
- constrain tile resize without modifier (on by default);
- snap shared tile edges to zones (on by default);
- restore size when dragging away;
- restore tiles when displays return;
- mark managed windows: Off, Only tiles or Tiles and center;
- adopt windows when in a zone within 2, 4, 8, 12 or 20 pt, or Never;
- gap;
- switch to next Space shortcut;
- use Space chooser (optional; modifier plus key, Screen Recording);
- the two window-action shortcuts (click, press keys; Esc cancels, Delete or
  clicking outside clears; Caps Lock can be recorded as their modifier);
- debug logging.

On macOS 15 and later, on launch, when the drag modifier changes and from
**Check macOS Tiling Settings…**, Snapping checks macOS’s own window tiling and
warns about settings that fight the drag gesture.

### Troubleshooting

- **Clicks or keys stall**: stop the event tap without quitting by resetting
  Accessibility:

  ```sh
  tccutil reset Accessibility app.snapping.Snapping
  ```

  The app notices within about two seconds and stops the tap. Quit and relaunch
  the fixed build, then grant Accessibility again.
- **Debug logging**: off by default. Enable it in Settings to write actions and
  window moves to `~/Library/Logs/Snapping.log`. Slow event-tap callbacks are
  logged as `slow event type N: X ms`.
- **Space cycling does nothing**: the private CoreGraphics Space symbols are
  missing or changed on this macOS; the app logs it and leaves the shortcuts
  inert.
- **Caps Lock stays remapped after a crash**: run the `hidutil` reset command
  above, or log out.

## APIs and permissions

Snapping reads and changes windows through the **Accessibility API**
(`AXUIElement`) and asks for the Accessibility permission for that. A
session-level **`CGEventTap`** drives the drag modifier and edge interactions;
it also sees Caps Lock’s remapped F18 key. Windows are discovered with
**`CGWindowList`**. Display identities use **ColorSync** UUIDs. Space
identification and Space-aware layout memory read the private **CoreGraphics
Space API** (`CGSMainConnectionID`, `CGSCopyManagedDisplaySpaces`,
`CGSManagedDisplayGetCurrentSpace`, `CGSCopySpacesForWindows` and
`CGSGetActiveSpace`), loaded with `dlsym` and feature-detected. Switching a
Space uses SkyLight’s private **bridged window-management operations**
(`SLSBridgedShowSpacesOperation`, `SLSBridgedHideSpacesOperation`,
`SLSBridgedManagedDisplaySetCurrentSpaceOperation`) through SkyLight’s internal
perform function, with a small C shim in `Sources/SkyLightBridge`. These are the
same three requests the Dock sends; no system shortcut or system setting is
changed. The optional Caps Lock modifier writes the HID **`UserKeyMapping`**
through `hidutil`. Global shortcuts use **Carbon hot keys**; settings live in
**`UserDefaults`**; **`SMAppService`** implements launch at login. There is no
network access, no analytics, and window layouts are kept in memory only.

## License

Released under the [MIT License](LICENSE).
