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
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp .build/release/Snapping "$APP/Contents/MacOS/Snapping"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>      <string>Snapping</string>
    <key>CFBundleIdentifier</key>      <string>app.snapping.Snapping</string>
    <key>CFBundleName</key>            <string>Snapping</string>
    <key>CFBundleDisplayName</key>     <string>Snapping</string>
    <key>CFBundlePackageType</key>     <string>APPL</string>
    <key>CFBundleShortVersionString</key> <string>1.1</string>
    <key>CFBundleVersion</key>         <string>2</string>
    <key>LSMinimumSystemVersion</key>  <string>13.0</string>
    <key>CFBundleIconFile</key>        <string>AppIcon</string>
    <key>LSUIElement</key>             <true/>
    <key>NSHighResolutionCapable</key> <true/>
    <key>NSPrincipalClass</key>        <string>NSApplication</string>
</dict>
</plist>
PLIST

printf 'APPL????' > "$APP/Contents/PkgInfo"

# App icon (.icns generated from the 1024x1024 source).
ICON_SRC=Resources/AppIcon-1024.png
if [[ -f "$ICON_SRC" ]]; then
    ICONSET_DIR="$(mktemp -d)/AppIcon.iconset"
    mkdir -p "$ICONSET_DIR"
    for size in 16 32 128 256 512; do
        sips -z "$size" "$size" "$ICON_SRC" --out "$ICONSET_DIR/icon_${size}x${size}.png" >/dev/null
        sips -z "$((size * 2))" "$((size * 2))" "$ICON_SRC" --out "$ICONSET_DIR/icon_${size}x${size}@2x.png" >/dev/null
    done
    iconutil -c icns "$ICONSET_DIR" -o "$APP/Contents/Resources/AppIcon.icns"
    rm -rf "$(dirname "$ICONSET_DIR")"
else
    echo "warning: $ICON_SRC not found; building without an app icon" >&2
fi

# Sign with the local dev certificate (Scripts/dev-cert) so the app keeps a
# stable identity across rebuilds and the Device Control & Data Access
# (Accessibility) grant survives. Falls back to ad-hoc if it's missing.
# Set SKIP_SIGN=1 to assemble the bundle without signing (e.g. for CI).
if [[ "${SKIP_SIGN:-0}" == "1" ]]; then
    echo "skipping codesign (SKIP_SIGN=1)"
elif security find-identity -p codesigning 2>/dev/null | grep -q "Snapping Dev"; then
    codesign --force --sign "Snapping Dev" "$APP"
else
    codesign --force --sign - "$APP"
fi

echo "Built $APP"