#!/usr/bin/env bash
# Prepares a version of Posa for GitHub: tests, app, zip, signed list of versions.
#   ./scripts/release.sh             prepares everything in build/release/, publishes nothing
#   ./scripts/release.sh --publish   then creates the GitHub release (from a clean, pushed main only)
# Before: raise both versions in Resources/Info.plist and write notes/<version>.md.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"
REPO="yark63/posa"
VERSION="$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)"
TAG="v$VERSION"
NOTES="notes/$VERSION.md"
OUT="$ROOT_DIR/build/release"
SPARKLE_BIN="$ROOT_DIR/.build/artifacts/sparkle/Sparkle/bin"

stop() { echo "Stop: $1" >&2; exit 1; }

[[ -f "$NOTES" ]] || stop "write $NOTES first."
grep -q '"Posa Local Signing"' < <(security find-identity -p codesigning) || stop "no local signing key (scripts/create-signing-key.sh)."
if [[ "${1:-}" == "--publish" ]]; then
  ORIGIN_URL="$(git remote get-url origin 2>/dev/null || true)"
  [[ "$ORIGIN_URL" =~ [/:]${REPO}(\.git)?$ ]] || stop "run --publish from a clean clone of $REPO (not $ORIGIN_URL)."
  [[ "$(git branch --show-current)" == "main" && -z "$(git status --porcelain)" ]] || stop "publish from a clean main."
  git fetch -q origin
  [[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || stop "main and GitHub differ."
  ! gh release view "$TAG" -R "$REPO" >/dev/null 2>&1 || stop "$TAG is already published."
fi

swift test
rm -rf "$OUT"
mkdir -p "$OUT/files"
POSA_OUT="$OUT" ./scripts/bundle.sh release

APP="$OUT/Posa.app"
[[ -d "$APP/Contents/PlugIns/PosaWidgets.appex" && -d "$APP/Contents/PlugIns/PosaShare.appex" && -d "$APP/Contents/Resources/Metadata.appintents" ]] \
  || stop "extensions or Shortcuts metadata missing from $APP (check full Xcode with xcode-select -p)."
codesign --verify --deep --strict "$APP"
PUBLIC_KEY="$("$SPARKLE_BIN/generate_keys" --account posa -p)"
[[ "$(plutil -extract SUPublicEDKey raw "$APP/Contents/Info.plist")" == "$PUBLIC_KEY" ]] || stop "the app does not carry the public key of this Mac: nobody could install the next update."

ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUT/files/Posa-$VERSION.zip"
cp "$NOTES" "$OUT/files/Posa-$VERSION.md"
"$SPARKLE_BIN/generate_appcast" --account posa --embed-release-notes --maximum-deltas 0 \
  --download-url-prefix "https://github.com/$REPO/releases/download/$TAG/" \
  --link "https://github.com/$REPO" "$OUT/files"
grep -q 'sparkle:edSignature' "$OUT/files/appcast.xml" || stop "the update is not signed."
echo "Ready in $OUT/files"

if [[ "${1:-}" == "--publish" ]]; then
  gh release create "$TAG" -R "$REPO" --target main --title "Posa $VERSION" --notes-file "$NOTES" \
    "$OUT/files/Posa-$VERSION.zip" "$OUT/files/appcast.xml"
fi
