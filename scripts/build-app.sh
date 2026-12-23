#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# Signing also fails on an app assembled in a synced folder. PULSE_BUILD_DIR puts it somewhere else.
BUILD_DIR="${PULSE_BUILD_DIR:-$ROOT/build}"
APP="$BUILD_DIR/Pulse.app"
CONTENTS="$APP/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"
FRAMEWORKS="$CONTENTS/Frameworks"
LICENSES="$RESOURCES/Licenses"
VERSION_JSON="$ROOT/Config/version.json"
SPARKLE_FW_SRC="$ROOT/Vendor/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
SPARKLE_LICENSE="$ROOT/Vendor/Sparkle/LICENSE"

if [[ ! -d "$SPARKLE_FW_SRC" ]]; then
  echo "Sparkle.xcframework missing. Running fetch-sparkle.sh..." >&2
  "$ROOT/scripts/fetch-sparkle.sh"
fi

read_cfg() {
  local key="$1"
  python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get(sys.argv[2],""))' "$VERSION_JSON" "$key"
}

MARKETING_VERSION="${PULSE_MARKETING_VERSION:-$(read_cfg marketingVersion)}"
BUILD_NUMBER="${PULSE_BUILD_NUMBER:-$(read_cfg buildNumber)}"
BUNDLE_ID="${PULSE_BUNDLE_IDENTIFIER:-$(read_cfg bundleIdentifier)}"
FEED_URL="${PULSE_FEED_URL:-$(read_cfg feedURL)}"
PUBLIC_ED_KEY="${PULSE_PUBLIC_ED_KEY:-$(read_cfg publicEDKey)}"

echo "[1/5] Generating original Pulse AppIcon..."
if [[ ! -f "$ROOT/Resources/AppIcon.icns" ]]; then
  swift "$ROOT/scripts/generate-icon.swift" "$ROOT"
fi

echo "[2/5] Building native arm64 Release binary (SwiftPM + Sparkle 2)..."
cd "$ROOT"
# PULSE_SCRATCH_PATH moves intermediate files out of a synced folder.
swift build --disable-sandbox ${PULSE_SCRATCH_PATH:+--scratch-path "$PULSE_SCRATCH_PATH"} -c release --product Pulse

BIN_SRC="$(swift build --disable-sandbox ${PULSE_SCRATCH_PATH:+--scratch-path "$PULSE_SCRATCH_PATH"} -c release --show-bin-path)/Pulse"
echo "Binary path: $BIN_SRC"

echo "[3/5] Assembling $APP (v${MARKETING_VERSION}, build ${BUILD_NUMBER})..."
rm -rf "$APP"
mkdir -p "$MACOS" "$RESOURCES" "$FRAMEWORKS" "$LICENSES"
cp "$BIN_SRC" "$MACOS/Pulse"
chmod +x "$MACOS/Pulse"

# Ensure @executable_path/../Frameworks rpath exists for embedded Sparkle.framework
if ! otool -l "$MACOS/Pulse" | grep -q '@executable_path/../Frameworks'; then
  install_name_tool -add_rpath '@executable_path/../Frameworks' "$MACOS/Pulse"
fi

ditto "$SPARKLE_FW_SRC" "$FRAMEWORKS/Sparkle.framework"
cp "$SPARKLE_LICENSE" "$LICENSES/Sparkle-LICENSE.txt"
cp "$ROOT/LICENSE" "$LICENSES/Pulse-LICENSE.txt"
cp "$ROOT/NOTICE" "$LICENSES/NOTICE.txt"
cp "$ROOT/Resources/AppIcon.icns" "$RESOURCES/AppIcon.icns"
if [[ -d "$ROOT/Resources/ProviderIcons" ]]; then
  cp -R "$ROOT/Resources/ProviderIcons" "$RESOURCES/ProviderIcons"
fi
if [[ -d "$ROOT/Resources/ProviderIconsColor" ]]; then
  cp -R "$ROOT/Resources/ProviderIconsColor" "$RESOURCES/ProviderIconsColor"
fi
cp "$ROOT/Contracts/schema.sql" "$RESOURCES/schema.sql"
cp -R "$ROOT/Resources/Localization/"*.lproj "$RESOURCES/"
cp "$ROOT/Contracts/pricing-overrides.json" "$RESOURCES/pricing-overrides.json"

cat > "$CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh-Hans</string>
  <key>CFBundleDisplayName</key>
  <string>Pulse</string>
  <key>CFBundleExecutable</key>
  <string>Pulse</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>${BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>Pulse</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${MARKETING_VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${BUILD_NUMBER}</string>
  <key>CFBundleLocalizations</key>
  <array>
    <string>zh-Hans</string>
    <string>en</string>
  </array>
  <key>LSApplicationCategoryType</key>
  <string>public.app-category.utilities</string>
  <key>LSEnvironment</key>
  <dict>
    <key>MallocSpaceEfficient</key>
    <string>1</string>
  </dict>
  <key>LSMinimumSystemVersion</key>
  <string>26.0</string>
  <key>LSUIElement</key>
  <true/>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSSupportsAutomaticTermination</key>
  <false/>
  <key>NSHumanReadableCopyright</key>
  <string>Pulse — Native macOS AI Quota &amp; Token Monitor</string>
  <key>CFBundleURLTypes</key>
  <array>
    <dict>
      <key>CFBundleURLName</key>
      <string>${BUNDLE_ID}</string>
      <key>CFBundleURLSchemes</key>
      <array>
        <string>pulse</string>
      </array>
    </dict>
  </array>
  <key>SUFeedURL</key>
  <string>${FEED_URL}</string>
  <key>SUPublicEDKey</key>
  <string>${PUBLIC_ED_KEY}</string>
  <key>SUEnableAutomaticChecks</key>
  <true/>
  <key>SUScheduledCheckInterval</key>
  <integer>86400</integer>
  <key>SUAllowsAutomaticUpdates</key>
  <true/>
  <key>SUAutomaticallyUpdate</key>
  <false/>
  <key>SUVerifyUpdateBeforeExtraction</key>
  <true/>
</dict>
</plist>
PLIST

# Build & embed native macOS WidgetKit extension (no paid Developer Account or Xcode.app required)
WIDGET_BUNDLE_ID="${BUNDLE_ID}.widget"
WIDGET_APPEX="$CONTENTS/PlugIns/PulseWidget.appex"
WIDGET_CONTENTS="$WIDGET_APPEX/Contents"
WIDGET_MACOS="$WIDGET_CONTENTS/MacOS"
WIDGET_ENTITLEMENTS="$ROOT/Resources/PulseWidget.entitlements"
mkdir -p "$WIDGET_MACOS" "$WIDGET_CONTENTS/Resources"
cp -R "$ROOT/Resources/Localization/"*.lproj "$WIDGET_CONTENTS/Resources/"

echo "[3.5/5] Building native WidgetKit extension (${WIDGET_BUNDLE_ID})..."
swiftc -O -swift-version 6 -parse-as-library -application-extension \
  -target arm64-apple-macos26.0 \
  -Xlinker -e -Xlinker _NSExtensionMain \
  -framework SwiftUI -framework WidgetKit -framework Foundation \
  "$ROOT/Sources/PulseWidgetShared/PulseWidgetSnapshot.swift" \
  "$ROOT/Sources/PulseCore/Localization/Localization.swift" \
  "$ROOT/Sources/PulseWidgetExtension"/*.swift \
  -o "$WIDGET_MACOS/PulseWidget"
chmod +x "$WIDGET_MACOS/PulseWidget"

cat > "$WIDGET_CONTENTS/Info.plist" <<WIDGET_PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh-Hans</string>
  <key>CFBundleDisplayName</key>
  <string>Pulse 小组件</string>
  <key>CFBundleExecutable</key>
  <string>PulseWidget</string>
  <key>CFBundleIdentifier</key>
  <string>${WIDGET_BUNDLE_ID}</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>PulseWidget</string>
  <key>CFBundlePackageType</key>
  <string>XPC!</string>
  <key>CFBundleShortVersionString</key>
  <string>${MARKETING_VERSION}</string>
  <key>CFBundleSupportedPlatforms</key>
  <array>
    <string>MacOSX</string>
  </array>
  <key>CFBundleVersion</key>
  <string>${BUILD_NUMBER}</string>
  <key>LSMinimumSystemVersion</key>
  <string>26.0</string>
  <key>NSExtension</key>
  <dict>
    <key>NSExtensionPointIdentifier</key>
    <string>com.apple.widgetkit-extension</string>
  </dict>
</dict>
</plist>
WIDGET_PLIST

# Remove debug symbols and local source paths from the distributed copies before signing.
strip -S -x "$MACOS/Pulse"
strip -S -x "$WIDGET_MACOS/PulseWidget"

# File Provider metadata on copied bundles prevents local code signing.
xattr -dr com.apple.FinderInfo "$APP" 2>/dev/null || true
xattr -dr com.apple.ResourceFork "$APP" 2>/dev/null || true
echo "[4/5] Signing inside-out (WidgetKit extension + Sparkle helpers + framework + app)..."
SIGN_ID="${PULSE_CODESIGN_IDENTITY:-}"
if [[ -z "$SIGN_ID" ]]; then
  SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk '/Developer ID Application:/ { print $2; exit }' || true)"
fi

SPARKLE_V="$FRAMEWORKS/Sparkle.framework/Versions/B"
if [[ -n "$SIGN_ID" ]]; then
  echo "Using Developer ID identity: $SIGN_ID (Hardened Runtime + Timestamp)"
  SIGN_OPTS=(--force --sign "$SIGN_ID" --options runtime --timestamp)
  codesign "${SIGN_OPTS[@]}" --entitlements "$WIDGET_ENTITLEMENTS" "$WIDGET_APPEX"
  codesign "${SIGN_OPTS[@]}" "$SPARKLE_V/XPCServices/Installer.xpc"
  codesign "${SIGN_OPTS[@]}" --preserve-metadata=entitlements "$SPARKLE_V/XPCServices/Downloader.xpc"
  codesign "${SIGN_OPTS[@]}" "$SPARKLE_V/Autoupdate"
  codesign "${SIGN_OPTS[@]}" "$SPARKLE_V/Updater.app"
  codesign "${SIGN_OPTS[@]}" "$FRAMEWORKS/Sparkle.framework"
  codesign "${SIGN_OPTS[@]}" "$APP"
else
  echo "No Developer ID identity found; using ad-hoc signature (without Hardened Runtime so Sparkle loads cleanly)."
  SIGN_OPTS=(--force --sign -)
  codesign "${SIGN_OPTS[@]}" --entitlements "$WIDGET_ENTITLEMENTS" "$WIDGET_APPEX"
  codesign "${SIGN_OPTS[@]}" "$SPARKLE_V/XPCServices/Installer.xpc"
  codesign "${SIGN_OPTS[@]}" --preserve-metadata=entitlements "$SPARKLE_V/XPCServices/Downloader.xpc"
  codesign "${SIGN_OPTS[@]}" "$SPARKLE_V/Autoupdate"
  codesign "${SIGN_OPTS[@]}" "$SPARKLE_V/Updater.app"
  codesign "${SIGN_OPTS[@]}" "$FRAMEWORKS/Sparkle.framework"
  codesign "${SIGN_OPTS[@]}" "$APP"
fi

echo "[5/5] Verifying bundle signature and architecture..."
codesign --verify --deep --strict --verbose=1 "$APP"
file "$MACOS/Pulse"
du -sh "$APP" "$MACOS/Pulse" "$FRAMEWORKS/Sparkle.framework"
echo "Done: $APP (v${MARKETING_VERSION} build ${BUILD_NUMBER})"
