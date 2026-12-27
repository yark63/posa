#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${1:-release}"
APP_NAME="Posa"
# Another folder leaves the Posa in use alone
OUT_DIR="${POSA_OUT:-$ROOT_DIR/build}"
BUNDLE_DIR="$OUT_DIR/${APP_NAME}.app"

echo "Building ${APP_NAME} (${CONFIG})..."
cd "$ROOT_DIR"
swift build -c "$CONFIG"

BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
BIN_PATH="$BIN_DIR/$APP_NAME"

if [[ ! -f "$BIN_PATH" ]]; then
  echo "Error: built binary not found at $BIN_PATH" >&2
  exit 1
fi

# A local key (scripts/create-signing-key.sh) keeps Posa the same app for macOS after each rebuild.
# Without it, the ad-hoc signature changes every time and macOS asks again for Downloads, Desktop...
SIGN_ID="$(security find-identity -p codesigning | awk '/"Posa Local Signing"/ {print $2; exit}')"
if [[ -z "$SIGN_ID" ]]; then
  SIGN_ID="-"
  echo "No local signing key: ad-hoc signature, macOS will ask again for folder access."
fi

rm -rf "$BUNDLE_DIR"
mkdir -p "$BUNDLE_DIR/Contents/MacOS" "$BUNDLE_DIR/Contents/Resources"

cp "$BIN_PATH" "$BUNDLE_DIR/Contents/MacOS/$APP_NAME"
cp "$ROOT_DIR/Resources/Info.plist" "$BUNDLE_DIR/Contents/Info.plist"
if [[ -f "$ROOT_DIR/Resources/Posa.icns" ]]; then
  cp "$ROOT_DIR/Resources/Posa.icns" "$BUNDLE_DIR/Contents/Resources/Posa.icns"
fi

# Updates: Sparkle, without its helpers for sandboxed apps (Posa is not one)
SPARKLE="$BUNDLE_DIR/Contents/Frameworks/Sparkle.framework"
mkdir -p "$BUNDLE_DIR/Contents/Frameworks"
ditto "$ROOT_DIR/.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" "$SPARKLE"
cp "$ROOT_DIR/.build/artifacts/sparkle/Sparkle/LICENSE" "$BUNDLE_DIR/Contents/Resources/Sparkle-LICENSE.txt"
rm -rf "$SPARKLE/XPCServices" "$SPARKLE/Versions/B/XPCServices"
install_name_tool -add_rpath @executable_path/../Frameworks "$BUNDLE_DIR/Contents/MacOS/$APP_NAME" 2>/dev/null
codesign --force --sign "$SIGN_ID" "$SPARKLE/Versions/B/Autoupdate"
codesign --force --sign "$SIGN_ID" "$SPARKLE/Versions/B/Updater.app"
codesign --force --sign "$SIGN_ID" "$SPARKLE"

# Widgets, Control Center, share menu and Shortcuts actions need the tools of the full Xcode (free).
# Without it, Posa is bundled without them.
SDK="$(xcrun --sdk macosx --show-sdk-path)"
ARCH="$(uname -m)"
TARGET="$ARCH-apple-macos14.0"
WORK_DIR="$OUT_DIR/extensions"
PROCESSOR="$(xcrun -f appintentsmetadataprocessor 2>/dev/null || true)"

# extract_intents <module> <binary's Contents/Resources> <const values dir> <source...>
extract_intents() {
  local module="$1" resources="$2" values="$3"
  shift 3
  printf '%s\n' "$@" > "$WORK_DIR/$module.sources"
  find "$values" -name '*.swiftconstvalues' > "$WORK_DIR/$module.values"
  mkdir -p "$resources"
  "$PROCESSOR" --output "$resources" --toolchain-dir "$(dirname "$(dirname "$(dirname "$PROCESSOR")")")" \
    --module-name "$module" --sdk-root "$SDK" --xcode-version "$(xcodebuild -version | awk '/Build version/{print $3}')" \
    --platform-family macOS --deployment-target 14.0 --target-triple "$TARGET" \
    --source-file-list "$WORK_DIR/$module.sources" --swift-const-vals-list "$WORK_DIR/$module.values" \
    --force --quiet-warnings > "$WORK_DIR/$module.log" 2>&1 || { cat "$WORK_DIR/$module.log" >&2; exit 1; }
}

# build_extension <name> <folder> <extra swiftc flags...>
build_extension() {
  local name="$1" folder="$ROOT_DIR/Extensions/$2" appex="$BUNDLE_DIR/Contents/PlugIns/$1.appex"
  shift 2
  mkdir -p "$appex/Contents/MacOS" "$WORK_DIR/$name"
  cp "$folder/Info.plist" "$appex/Contents/Info.plist"
  # Same version as the app
  for key in CFBundleShortVersionString CFBundleVersion; do
    plutil -replace "$key" -string "$(plutil -extract "$key" raw "$ROOT_DIR/Resources/Info.plist")" "$appex/Contents/Info.plist"
  done
  (cd "$WORK_DIR/$name" && xcrun swiftc -O -wmo -swift-version 6 -sdk "$SDK" -target "$TARGET" -module-name "$name" \
    -application-extension -parse-as-library -Xlinker -e -Xlinker _NSExtensionMain "$@" \
    "$folder"/*.swift -o "$appex/Contents/MacOS/$name")
}

if [[ -n "$PROCESSOR" ]]; then
  rm -rf "$WORK_DIR"
  mkdir -p "$WORK_DIR"
  PROTOCOLS="$WORK_DIR/protocols.json"
  echo '["AppIntent","EntityQuery","AppEntity","TransientEntity","AppEnum","AppShortcutsProvider","AppShortcutProviding","AnyResolverProviding","AppIntentsPackage","DynamicOptionsProvider","ControlConfigurationIntent","WidgetConfigurationIntent"]' > "$PROTOCOLS"

  build_extension PosaShare Share &
  SHARE_PID=$!
  build_extension PosaWidgets Widgets -emit-const-values-path "$WORK_DIR/PosaWidgets/PosaWidgets.swiftconstvalues" \
    -Xfrontend -const-gather-protocols-file -Xfrontend "$PROTOCOLS"
  extract_intents PosaWidgets "$BUNDLE_DIR/Contents/PlugIns/PosaWidgets.appex/Contents/Resources" "$WORK_DIR/PosaWidgets" "$ROOT_DIR"/Extensions/Widgets/*.swift
  wait "$SHARE_PID"

  # The app's own actions: `swift build` already wrote their constants
  mkdir -p "$WORK_DIR/Posa"
  CONFIG_DIR="$(tr '[:lower:]' '[:upper:]' <<< "${CONFIG:0:1}")${CONFIG:1}"
  find "$ROOT_DIR/.build" -path "*/$CONFIG_DIR/Posa-p.build/*" -name '*.swiftconstvalues' -exec cp {} "$WORK_DIR/Posa/" \;
  extract_intents Posa "$BUNDLE_DIR/Contents/Resources" "$WORK_DIR/Posa" "$ROOT_DIR"/Sources/Posa/App/{main,PosaIntents}.swift

  # Extensions only load when they are sandboxed; each is signed with its own rights, before the app around it
  codesign --force --sign "$SIGN_ID" --entitlements "$ROOT_DIR/Extensions/Widgets/PosaWidgets.entitlements" "$BUNDLE_DIR/Contents/PlugIns/PosaWidgets.appex"
  codesign --force --sign "$SIGN_ID" --entitlements "$ROOT_DIR/Extensions/Share/PosaShare.entitlements" "$BUNDLE_DIR/Contents/PlugIns/PosaShare.appex"
else
  echo "Full Xcode not found: bundled without widgets, share menu and Shortcuts actions."
fi

# No paid developer certificate required
codesign --force --sign "$SIGN_ID" "$BUNDLE_DIR"

echo "Bundled: $BUNDLE_DIR"
