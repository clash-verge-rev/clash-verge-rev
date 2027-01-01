#!/bin/bash
# Builds a self-contained ClashVerge.app bundle without Xcode.
#
# Usage: scripts/build-app.sh [debug|release]
# Optional: MIHOMO_BINARY=/path/to/mihomo scripts/build-app.sh release
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIG="${1:-release}"
cd "$ROOT"

if [[ "$CONFIG" != "debug" && "$CONFIG" != "release" ]]; then
  echo "usage: $0 [debug|release]" >&2
  exit 2
fi

echo "==> Building ClashVerge ($CONFIG)"
swift build -c "$CONFIG" --product ClashVerge
swift build -c "$CONFIG" --product ClashVergeScriptRunner
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"

APP="$ROOT/build/ClashVerge.app"
CONTENTS="$APP/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"

rm -rf "$APP"
mkdir -p "$MACOS" "$RESOURCES"

cp "$BIN_DIR/ClashVerge" "$MACOS/ClashVerge"
chmod 755 "$MACOS/ClashVerge"
if [[ ! -x "$BIN_DIR/ClashVergeScriptRunner" ]]; then
  echo "error: ClashVergeScriptRunner was not built" >&2
  exit 1
fi
cp "$BIN_DIR/ClashVergeScriptRunner" "$MACOS/ClashVergeScriptRunner"
chmod 755 "$MACOS/ClashVergeScriptRunner"

# SwiftPM resource bundles belong in Contents/Resources so the .app can be signed.
# AppResources.bundle resolves it there (SwiftPM's Bundle.module does not).
shopt -s nullglob
for bundle in "$BIN_DIR"/*.bundle; do
  cp -R "$bundle" "$RESOURCES/"
done
shopt -u nullglob

# App icon and legacy-compatible resources.
if [[ -f "$ROOT/assets/icon.icns" ]]; then
  cp "$ROOT/assets/icon.icns" "$RESOURCES/icon.icns"
fi

# Optional bundled mihomo core. Resolution order: env var, repo Resources/, repo bin/.
CORE_SOURCE="${MIHOMO_BINARY:-}"
if [[ -z "$CORE_SOURCE" && -f "$ROOT/Resources/verge-mihomo" ]]; then CORE_SOURCE="$ROOT/Resources/verge-mihomo"; fi
if [[ -z "$CORE_SOURCE" && -f "$ROOT/bin/verge-mihomo" ]]; then CORE_SOURCE="$ROOT/bin/verge-mihomo"; fi
if [[ -n "$CORE_SOURCE" ]]; then
  if [[ ! -f "$CORE_SOURCE" || ! -x "$CORE_SOURCE" ]]; then
    echo "error: $CORE_SOURCE must be an executable file" >&2
    exit 1
  fi
  echo "==> Embedding core binary: $CORE_SOURCE"
  cp "$CORE_SOURCE" "$MACOS/verge-mihomo"
  chmod 755 "$MACOS/verge-mihomo"
fi

cat > "$CONTENTS/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleDisplayName</key>
  <string>Clash Verge</string>
  <key>CFBundleExecutable</key>
  <string>ClashVerge</string>
  <key>CFBundleIconFile</key>
  <string>icon</string>
  <key>CFBundleIdentifier</key>
  <string>io.github.clash-verge-rev.clash-verge-rev</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Clash Verge</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>2.6.1</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSApplicationCategoryType</key>
  <string>public.app-category.utilities</string>
  <key>LSMinimumSystemVersion</key>
  <string>13.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSPrincipalClass</key>
  <string>NSApplication</string>
  <key>NSHumanReadableCopyright</key>
  <string>GNU General Public License v3.0</string>
  <key>NSAppTransportSecurity</key>
  <dict>
    <key>NSAllowsArbitraryLoads</key>
    <true/>
  </dict>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key>
      <string>Clash Verge Subscription</string>
      <key>CFBundleURLSchemes</key>
      <array>
        <string>clash</string>
        <string>clash-verge</string>
      </array>
    </dict>
  </array>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key>
      <string>Clash Profile</string>
      <key>CFBundleTypeRole</key>
      <string>Viewer</string>
      <key>LSHandlerRank</key>
      <string>Alternate</string>
      <key>LSItemContentTypes</key>
      <array>
        <string>public.yaml</string>
      </array>
    </dict>
  </array>
</dict>
</plist>
PLIST
printf 'APPL????' > "$CONTENTS/PkgInfo"

plutil -lint "$CONTENTS/Info.plist" >/dev/null

# Ad-hoc signature keeps the bundle launchable locally (no Developer ID required).
# Sign nested code first, then the app bundle itself, and fail loudly if signing fails.
if ! command -v codesign >/dev/null 2>&1; then
  echo "error: codesign is required to produce a valid app bundle" >&2
  exit 1
fi
codesign --force --sign - "$MACOS/ClashVergeScriptRunner"
if [[ -f "$MACOS/verge-mihomo" ]]; then
  codesign --force --sign - "$MACOS/verge-mihomo"
fi
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"

echo "==> Built $APP"
echo "    Run: open \"$APP\""
