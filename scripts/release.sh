#!/usr/bin/env bash
set -euo pipefail

# Pulse Release Automation Script (Sparkle 2 + EdDSA + optional Apple Notarization)
# NEVER uploads or publishes publicly. Prepares artifacts in dist/releases/<version>/ for manual review.

if [[ $# -lt 1 ]]; then
  echo "Usage: $0 <version> [--channel stable|beta] [--build <N>] [--notes <path>] [--feed-base-url <url>] [--no-bump] [--skip-tests] [--dry-run]" >&2
  exit 1
fi

RAW_VERSION="$1"
shift
VERSION="${RAW_VERSION#v}"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9.]+)?$ ]]; then
  echo "Error: version must follow SemVer (e.g., 1.1.0 or 1.2.0-beta.1)." >&2
  exit 1
fi

CHANNEL="stable"
BUILD_OVERRIDE=""
NOTES_PATH=""
FEED_BASE_URL=""
NO_BUMP=0
SKIP_TESTS=0
DRY_RUN=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --channel) CHANNEL="$2"; shift 2 ;;
    --build) BUILD_OVERRIDE="$2"; shift 2 ;;
    --notes) NOTES_PATH="$2"; shift 2 ;;
    --feed-base-url) FEED_BASE_URL="$2"; shift 2 ;;
    --no-bump) NO_BUMP=1; shift ;;
    --skip-tests) SKIP_TESTS=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    *) echo "Unknown flag: $1" >&2; exit 1 ;;
  esac
done

if [[ "$CHANNEL" != "stable" && "$CHANNEL" != "beta" ]]; then
  echo "Error: --channel must be 'stable' or 'beta'." >&2
  exit 1
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION_JSON="$ROOT/Config/version.json"
SPARKLE_BIN="$ROOT/Vendor/Sparkle/bin"
SIGN_UPDATE="$SPARKLE_BIN/sign_update"
GENERATE_KEYS="$SPARKLE_BIN/generate_keys"
SPARKLE_ACCOUNT="${PULSE_SPARKLE_ACCOUNT:-com.pulse.menubar}"
DIST_DIR="$ROOT/dist/releases/$VERSION"
BUNDLE_ID="com.pulse.menubar"

# Safety check: ensure no private key files exist inside repository
LEAKED_KEYS="$(find "$ROOT" -maxdepth 4 \( -name '*.key' -o -name '*.pem' -o -name '*.p12' \) ! -path "$ROOT/References/*" ! -path "$ROOT/.build/*" 2>/dev/null || true)"
if [[ -n "$LEAKED_KEYS" ]]; then
  echo "Security Error: private key material detected inside repository:" >&2
  echo "$LEAKED_KEYS" >&2
  exit 1
fi

if [[ ! -x "$SIGN_UPDATE" || ! -x "$GENERATE_KEYS" ]]; then
  echo "Sparkle tools missing. Running fetch-sparkle.sh..." >&2
  "$ROOT/scripts/fetch-sparkle.sh"
fi

# Resolve current & next build number
NEXT_INFO="$(python3 - "$VERSION_JSON" "$VERSION" "$BUILD_OVERRIDE" "$NO_BUMP" <<'PY'
import json, sys
path, version, build_ovr, no_bump = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4] == "1"
d = json.load(open(path))
cur_build = int(d.get("buildNumber", 1))
if build_ovr:
    next_build = int(build_ovr)
elif no_bump:
    next_build = cur_build
else:
    next_build = cur_build + 1
print(f"{next_build}|{d.get('githubRepo','OWNER/Pulse')}|{d.get('feedURL','')}|{d.get('publicEDKey','')}")
PY
)"
IFS='|' read -r NEXT_BUILD GITHUB_REPO DEFAULT_FEED_URL PUBLIC_ED_KEY <<< "$NEXT_INFO"

if [[ -z "$FEED_BASE_URL" ]]; then
  FEED_BASE_URL="https://github.com/${GITHUB_REPO}/releases/download/v${VERSION}"
fi
FEED_BASE_URL="${FEED_BASE_URL%/}"

if [[ -z "$NOTES_PATH" ]]; then
  NOTES_PATH="$ROOT/Docs/releases/${VERSION}.md"
fi
if [[ ! -f "$NOTES_PATH" ]]; then
  mkdir -p "$(dirname "$NOTES_PATH")"
  cat > "$NOTES_PATH" <<EOF
# Pulse v${VERSION} (Build ${NEXT_BUILD})

- 通道：${CHANNEL}
- 请在此补充本次版本的变更说明。
EOF
  echo "Created release notes template: $NOTES_PATH"
fi

echo "==> Preparing Pulse v${VERSION} (Build ${NEXT_BUILD}, channel=${CHANNEL})"
if [[ "$DRY_RUN" -eq 1 ]]; then
  echo "[dry-run] Would update Config/version.json, test, build, sign, package ZIP/DMG, and generate appcast.xml in $DIST_DIR"
  exit 0
fi

# 1. Update Config/version.json
python3 - "$VERSION_JSON" "$VERSION" "$NEXT_BUILD" <<'PY'
import json, sys
path, version, build_num = sys.argv[1], sys.argv[2], int(sys.argv[3])
with open(path, "r", encoding="utf-8") as f:
    d = json.load(f)
d["marketingVersion"] = version
d["buildNumber"] = build_num
with open(path, "w", encoding="utf-8") as f:
    json.dump(d, f, indent=2, ensure_ascii=False)
    f.write("\n")
PY

# 2. Run test suite
if [[ "$SKIP_TESTS" -eq 0 ]]; then
  echo "[1/7] Running Swift Testing suite..."
  "$ROOT/scripts/run-tests.sh"
else
  echo "[1/7] Skipping tests (--skip-tests)"
fi

# 3. Build Release Pulse.app
echo "[2/7] Building Release Pulse.app..."
"$ROOT/scripts/build-app.sh"
BUILT_APP="${PULSE_BUILD_DIR:-$ROOT/build}/Pulse.app"

# 4. Verify bundle metadata & 3-second launch smoke test
echo "[3/7] Verifying bundle metadata and launch smoke test..."
ACTUAL_BID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$BUILT_APP/Contents/Info.plist")"
ACTUAL_VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$BUILT_APP/Contents/Info.plist")"
ACTUAL_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$BUILT_APP/Contents/Info.plist")"
if [[ "$ACTUAL_BID" != "$BUNDLE_ID" || "$ACTUAL_VER" != "$VERSION" || "$ACTUAL_BUILD" != "$NEXT_BUILD" ]]; then
  echo "Bundle mismatch: bid=$ACTUAL_BID ver=$ACTUAL_VER build=$ACTUAL_BUILD" >&2
  exit 1
fi
codesign --verify --deep --strict "$BUILT_APP"

SMOKE_DB="$(mktemp -u "${TMPDIR:-/tmp}/pulse-smoke.XXXXXX.sqlite")"
PULSE_DB_PATH="$SMOKE_DB" "$BUILT_APP/Contents/MacOS/Pulse" --verify-probe --db="$SMOKE_DB" >/dev/null
rm -f "$SMOKE_DB" "$SMOKE_DB-wal" "$SMOKE_DB-shm"

# 5. Package ZIP (for Sparkle OTA) and DMG (for initial user download)
echo "[4/7] Packaging ZIP and DMG artifacts..."
rm -rf "$DIST_DIR"
mkdir -p "$DIST_DIR"
ZIP_NAME="Pulse-${VERSION}.zip"
DMG_NAME="Pulse-${VERSION}.dmg"
ZIP_PATH="$DIST_DIR/$ZIP_NAME"
DMG_PATH="$DIST_DIR/$DMG_NAME"

ditto -c -k --sequesterRsrc --keepParent "$BUILT_APP" "$ZIP_PATH"

STAGE_DMG="$(mktemp -d "${TMPDIR:-/tmp}/pulse-dmg.XXXXXX")"
trap 'rm -rf "$STAGE_DMG"' EXIT
ditto "$BUILT_APP" "$STAGE_DMG/Pulse.app"
ln -s /Applications "$STAGE_DMG/Applications"
mkdir -p "$STAGE_DMG/Licenses"
cp "$ROOT/Vendor/Sparkle/LICENSE" "$STAGE_DMG/Licenses/Sparkle-LICENSE.txt"
hdiutil create -quiet -volname "Pulse ${VERSION}" -srcfolder "$STAGE_DMG" -format UDZO -ov "$DMG_PATH"
hdiutil verify -quiet "$DMG_PATH"

# 6. Optional Apple Notarization (requires Developer ID + NOTARYTOOL_PROFILE)
NOTARY_STATUS="skipped (no Developer ID identity or NOTARYTOOL_PROFILE)"
SIGN_ID="${PULSE_CODESIGN_IDENTITY:-}"
if [[ -z "$SIGN_ID" ]]; then
  SIGN_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk '/Developer ID Application:/ { print $2; exit }' || true)"
fi
if [[ -n "$SIGN_ID" ]]; then
  codesign --force --sign "$SIGN_ID" --timestamp "$DMG_PATH"
  if [[ -n "${NOTARYTOOL_PROFILE:-}" ]] && command -v xcrun >/dev/null 2>&1; then
    echo "[5/7] Submitting DMG for Apple notarization..."
    NOTARY_JSON="$DIST_DIR/notarization-result.json"
    xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARYTOOL_PROFILE" --wait --output-format json > "$NOTARY_JSON"
    STATUS="$(plutil -extract status raw -o - "$NOTARY_JSON")"
    if [[ "$STATUS" != "Accepted" ]]; then
      echo "Notarization failed: $STATUS" >&2
      exit 1
    fi
    xcrun stapler staple "$DMG_PATH"
    xcrun stapler validate "$DMG_PATH"
    NOTARY_STATUS="complete"
  fi
fi

# Generate SHA-256 checksums
shasum -a 256 "$ZIP_PATH" | awk -v f="$ZIP_NAME" '{ print $1 "  " f }' > "$DIST_DIR/${ZIP_NAME}.sha256"
shasum -a 256 "$DMG_PATH" | awk -v f="$DMG_NAME" '{ print $1 "  " f }' > "$DIST_DIR/${DMG_NAME}.sha256"

# 7. Sign ZIP with Sparkle EdDSA key and generate appcast.xml
echo "[6/7] Signing update archive with EdDSA and generating appcast.xml..."
KEY_ARGS=(--account "$SPARKLE_ACCOUNT")
if [[ -n "${SPARKLE_PRIVATE_KEY_FILE:-}" ]]; then
  if [[ ! -r "$SPARKLE_PRIVATE_KEY_FILE" ]]; then
    echo "Error: SPARKLE_PRIVATE_KEY_FILE is not readable." >&2
    exit 1
  fi
  KEY_ARGS=(--ed-key-file "$SPARKLE_PRIVATE_KEY_FILE")
fi

# Verify embedded public key matches signing key when accessible
if KEYCHAIN_PUB="$("$GENERATE_KEYS" "${KEY_ARGS[@]}" -p 2>/dev/null || true)"; then
  if [[ -n "$KEYCHAIN_PUB" && "$KEYCHAIN_PUB" != "$PUBLIC_ED_KEY" ]]; then
    echo "Error: Config/version.json publicEDKey does not match signing key!" >&2
    exit 1
  fi
fi

SIGN_OUTPUT="$("$SIGN_UPDATE" "${KEY_ARGS[@]}" "$ZIP_PATH")"
echo "EdDSA output: $SIGN_OUTPUT"
ED_SIG="$(echo "$SIGN_OUTPUT" | sed -n 's/.*edSignature="\([^"]*\)".*/\1/p')"
ZIP_LEN="$(stat -f%z "$ZIP_PATH")"
if [[ -z "$ED_SIG" ]]; then
  echo "Error: failed to extract edSignature from sign_update output." >&2
  exit 1
fi

# Verify signature explicitly
"$SIGN_UPDATE" "${KEY_ARGS[@]}" --verify "$ZIP_PATH" "$ED_SIG" >/dev/null

PUB_DATE="$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')"
ENCLOSURE_URL="${FEED_BASE_URL}/${ZIP_NAME}"
NOTES_HTML="$(python3 - "$NOTES_PATH" <<'PY'
import html, sys
text = open(sys.argv[1], encoding="utf-8").read().strip()
print("<br/>".join(html.escape(line) for line in text.splitlines()))
PY
)"
CHANNEL_XML=""
if [[ "$CHANNEL" == "beta" ]]; then
  CHANNEL_XML="      <sparkle:channel>beta</sparkle:channel>"
fi

APPCAST_PATH="$DIST_DIR/appcast.xml"
python3 - "$APPCAST_PATH" "$VERSION" "$NEXT_BUILD" "$PUB_DATE" "$ENCLOSURE_URL" "$ED_SIG" "$ZIP_LEN" "$CHANNEL_XML" "$NOTES_HTML" <<'PY'
import sys
out, ver, build, pub_date, enc_url, sig, length, ch_xml, notes_html = sys.argv[1:]
channel_line = (ch_xml + "\n") if ch_xml else ""
xml = f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>Pulse Updates</title>
    <description>Pulse macOS Native App Updates</description>
    <language>zh-Hans</language>
    <item>
      <title>Pulse {ver}</title>
      <pubDate>{pub_date}</pubDate>
      <sparkle:version>{build}</sparkle:version>
      <sparkle:shortVersionString>{ver}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
{channel_line}      <description><![CDATA[<div>{notes_html}</div>]]></description>
      <enclosure url="{enc_url}" length="{length}" type="application/octet-stream" sparkle:edSignature="{sig}"/>
    </item>
  </channel>
</rss>
"""
with open(out, "w", encoding="utf-8") as f:
    f.write(xml)
PY

if command -v xmllint >/dev/null 2>&1; then
  xmllint --noout "$APPCAST_PATH"
fi

echo "[7/7] Release artifacts staged (NOT uploaded or published):"
ls -lh "$DIST_DIR"
cat <<EOF

Notarization: ${NOTARY_STATUS}

Manual publish commands (review artifacts first — script never publishes automatically):
  gh release create "v${VERSION}" \\
    "${ZIP_PATH}" \\
    "${DIST_DIR}/${ZIP_NAME}.sha256" \\
    "${DMG_PATH}" \\
    "${DIST_DIR}/${DMG_NAME}.sha256" \\
    --title "Pulse ${VERSION}" \\
    --notes-file "${NOTES_PATH}"
  # Then commit and push ${APPCAST_PATH} to the configured HTTPS feedURL.
EOF
