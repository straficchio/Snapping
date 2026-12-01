# Probes

Read-only checks that are not part of the app.

## `space_bridge_probe.swift`

Checks the private CoreGraphics Space API used by `SpaceBridge.swift`:

```sh
swift Scripts/probes/space_bridge_probe.swift
```

It prints the displays and Spaces `CGSCopyManagedDisplaySpaces` reports, the
active Space, and the Space of each on-screen window. Run it on a new macOS
release before trusting the feature, and check that:

- `CGSMainConnectionID`, `CGSGetActiveSpace`, `CGSCopyManagedDisplaySpaces` and
  `CGSCopySpacesForWindows` still resolve;
- each display dictionary still has `Display Identifier` and `Spaces`;
- each Space still has `id64` (or `ManagedSpaceID`), `type` and `uuid`;
- normal windows on inactive Spaces map to an ID.

If a symbol or key disappears, `PrivateSpaceBridge` should report unavailable
and the app falls back to visible-window fingerprints. Update the probe and the
bridge together.
