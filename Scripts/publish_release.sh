#!/bin/zsh
# Sign and notarize the app built by the Build workflow for a tag, then create
# or update the GitHub release with the signed zip.
#
# Usage:
#   Scripts/publish_release.sh vX.Y [release-notes.md]
#
# Prerequisites:
#   - A "Developer ID Application" certificate in the login keychain.
#   - Notary credentials stored in a keychain profile:
#       xcrun notarytool store-credentials snapping-notary \
#         --apple-id "you@example.com" --team-id "TEAMID" \
#         --password "app-specific-password"
#     (or --key/--key-id/--issuer with an App Store Connect API key)
#   - gh authenticated for this repository.
#
# The tag must already be pushed and its Build workflow must have succeeded.
# The CI artifact is unsigned; this script signs that exact build. If the
# release already exists its asset is replaced; otherwise the release is
# created with generated notes (or with the optional notes file).
set -euo pipefail
cd "$(dirname "$0")/.."

TAG="${1:-}"
NOTES="${2:-}"
if [[ -z "$TAG" ]]; then
    echo "usage: $0 vX.Y [release-notes.md]" >&2
    exit 1
fi

NOTARY_PROFILE="${NOTARY_PROFILE:-snapping-notary}"
IDENTITY="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)}"
if [[ -z "$IDENTITY" ]]; then
    echo "No Developer ID Application identity found; set SIGN_IDENTITY." >&2
    exit 1
fi
if ! git rev-parse --verify "refs/tags/$TAG" >/dev/null 2>&1; then
    echo "Tag $TAG does not exist locally." >&2
    exit 1
fi
TAG_SHA="$(git rev-parse "$TAG^{commit}")"

# The newest successful Build run for this tag.
RUN_LINE="$(gh run list --workflow build.yml --limit 50 \
    --json databaseId,headBranch,headSha,status,conclusion \
    --jq ".[] | select(.headBranch == \"$TAG\" and .conclusion == \"success\") | [.databaseId, .headSha] | @tsv" \
    | head -1)"
if [[ -z "$RUN_LINE" ]]; then
    echo "No successful Build workflow run found for $TAG. Push the tag and wait for CI." >&2
    exit 1
fi
read -r RUN_ID RUN_SHA <<< "$RUN_LINE"
if [[ "$RUN_SHA" != "$TAG_SHA" ]]; then
    echo "Run $RUN_ID built $RUN_SHA, but $TAG is $TAG_SHA." >&2
    exit 1
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

echo "Downloading artifact for $TAG (run $RUN_ID)…"
gh run download "$RUN_ID" -n "Snapping-$TAG" -D "$WORK/artifact"
ZIP_SRC="$(find "$WORK/artifact" -maxdepth 2 -name '*.zip' -print -quit)"
[[ -n "$ZIP_SRC" ]] || { echo "No zip in the artifact." >&2; exit 1; }
ditto -x -k "$ZIP_SRC" "$WORK/unpacked"
APP="$(find "$WORK/unpacked" -maxdepth 2 -name 'Snapping.app' -type d -print -quit)"
[[ -n "$APP" ]] || { echo "No Snapping.app in the artifact." >&2; exit 1; }

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")"
if [[ "$VERSION" != "${TAG#v}" ]]; then
    echo "Artifact version $VERSION does not match $TAG." >&2
    exit 1
fi
if [[ "$BUNDLE_ID" != "app.snapping.Snapping" ]]; then
    echo "Unexpected bundle identifier $BUNDLE_ID." >&2
    exit 1
fi

echo "Signing with $IDENTITY"
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

echo "Notarizing (keychain profile: $NOTARY_PROFILE)…"
ditto -c -k --keepParent "$APP" "$WORK/notarize.zip"
if ! xcrun notarytool submit "$WORK/notarize.zip" \
        --keychain-profile "$NOTARY_PROFILE" --wait --output-format json \
        > "$WORK/notary.json"; then
    cat "$WORK/notary.json" >&2 || true
    echo "Notarization submission failed." >&2
    exit 1
fi
if ! grep -q '"status"[[:space:]]*:[[:space:]]*"Accepted"' "$WORK/notary.json"; then
    cat "$WORK/notary.json" >&2
    echo "Notarization was not accepted." >&2
    exit 1
fi
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
spctl --assess --type execute --verbose=4 "$APP"

SIGNED_ZIP="$WORK/Snapping-$TAG.zip"
ditto -c -k --keepParent "$APP" "$SIGNED_ZIP"

if gh release view "$TAG" >/dev/null 2>&1; then
    echo "Updating the existing $TAG release…"
    gh release upload "$TAG" "$SIGNED_ZIP" --clobber
    if [[ -n "$NOTES" ]]; then
        gh release edit "$TAG" --notes-file "$NOTES"
    fi
else
    echo "Creating the $TAG release…"
    if [[ -n "$NOTES" ]]; then
        [[ -f "$NOTES" ]] || { echo "No such notes file: $NOTES" >&2; exit 1; }
        gh release create "$TAG" "$SIGNED_ZIP" \
            --title "Snapping ${TAG#v}" --notes-file "$NOTES" \
            --verify-tag --latest
    else
        gh release create "$TAG" "$SIGNED_ZIP" \
            --title "Snapping ${TAG#v}" --generate-notes \
            --verify-tag --latest
    fi
fi

echo "Published:"
gh release view "$TAG" --json url,assets --jq '{url, assets: [.assets[].name]}'
