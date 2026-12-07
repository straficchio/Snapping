#!/bin/zsh
# Build Snapping and assemble a runnable .app bundle.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release

APP="${APP_PATH:-.build/Snapping.app}"
# Unsigned builds go to a separate directory so they can never clobber the
# locally signed bundle (whose Accessibility grant is tied to its signature).
if [[ "${SKIP_SIGN:-0}" == "1" && -z "${APP_PATH:-}" ]]; then
    APP=".build/ci/Snapping.app"
fi

# Assemble beside the target and only replace it once the new bundle is
# complete and signed: a failure here must leave the running app untouched.
BUILD="$APP.building.$$"
BACKUP="$APP.old.$$"
cleanup() {
    rm -rf "$BUILD" "$BACKUP"
}
trap cleanup EXIT

rm -rf "$BUILD"
mkdir -p "$BUILD/Contents/MacOS" "$BUILD/Contents/Resources"

cp .build/release/Snapping "$BUILD/Contents/MacOS/Snapping"

cat > "$BUILD/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>      <string>Snapping</string>
    <key>CFBundleIdentifier</key>      <string>app.snapping.Snapping</string>
    <key>CFBundleName</key>            <string>Snapping</string>
    <key>CFBundleDisplayName</key>     <string>Snapping</string>
    <key>CFBundlePackageType</key>     <string>APPL</string>
    <key>CFBundleShortVersionString</key> <string>1.10</string>
    <key>CFBundleVersion</key>         <string>11</string>
    <key>LSMinimumSystemVersion</key>  <string>13.0</string>
    <key>CFBundleIconFile</key>        <string>AppIcon</string>
    <key>LSUIElement</key>             <true/>
    <key>NSHighResolutionCapable</key> <true/>
    <key>NSPrincipalClass</key>        <string>NSApplication</string>
</dict>
</plist>
PLIST

printf 'APPL????' > "$BUILD/Contents/PkgInfo"

# App icon (.icns generated from the 1024x1024 source).
ICON_SRC=Resources/AppIcon-1024.png
if [[ -f "$ICON_SRC" ]]; then
    ICONSET_DIR="$(mktemp -d)/AppIcon.iconset"
    mkdir -p "$ICONSET_DIR"
    for size in 16 32 128 256 512; do
        sips -z "$size" "$size" "$ICON_SRC" --out "$ICONSET_DIR/icon_${size}x${size}.png" >/dev/null
        sips -z "$((size * 2))" "$((size * 2))" "$ICON_SRC" --out "$ICONSET_DIR/icon_${size}x${size}@2x.png" >/dev/null
    done
    iconutil -c icns "$ICONSET_DIR" -o "$BUILD/Contents/Resources/AppIcon.icns"
    rm -rf "$(dirname "$ICONSET_DIR")"
else
    echo "warning: $ICON_SRC not found; building without an app icon" >&2
fi

# Sign with the local dev certificate (Scripts/dev-cert) so the app keeps a
# stable identity across rebuilds and the Device Control & Data Access
# (Accessibility) grant survives. Falls back to ad-hoc if it's missing.
# The hardened runtime is on for both: neither path loads plug-ins.
# Set SKIP_SIGN=1 to assemble the bundle without signing (e.g. for CI).
if [[ "${SKIP_SIGN:-0}" == "1" ]]; then
    echo "skipping codesign (SKIP_SIGN=1)"
elif security find-identity -p codesigning 2>/dev/null | grep -q "Snapping Dev"; then
    codesign --force --options runtime --sign "Snapping Dev" "$BUILD"
else
    codesign --force --options runtime --sign - "$BUILD"
fi

# Swap the finished bundle in. The old one stays whole until this point, and
# a rename on the same volume is atomic, so the bundle is never half-written.
if [[ -e "$APP" ]]; then
    mv "$APP" "$BACKUP"
fi
mv "$BUILD" "$APP"
rm -rf "$BACKUP"

echo "Built $APP"
