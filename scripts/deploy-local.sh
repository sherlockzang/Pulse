#!/usr/bin/env bash
set -euo pipefail

# Pulse Local One-Click Dev Deployment Script
# Builds Release Pulse.app, safely backs up existing install & SQLite DB, replaces atomically,
# launches the new version, verifies health, and AUTOMATICALLY ROLLS BACK on any failure.

INSTALL_DIR="/Applications"
SKIP_TESTS=0
NO_LAUNCH=0
SIMULATE_FAIL=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --install-dir) INSTALL_DIR="$2"; shift 2 ;;
    --skip-tests) SKIP_TESTS=1; shift ;;
    --no-launch) NO_LAUNCH=1; shift ;;
    --simulate-launch-failure) SIMULATE_FAIL=1; shift ;;
    *) echo "Unknown flag: $1" >&2; exit 1 ;;
  esac
done

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILT_APP="${PULSE_BUILD_DIR:-$ROOT/build}/Pulse.app"
TARGET_APP="${INSTALL_DIR%/}/Pulse.app"
STAGING_APP="${INSTALL_DIR%/}/.Pulse.app.new.$$"
BACKUP_ROOT="${PULSE_BACKUP_DIR:-$HOME/Library/Application Support/Pulse/backups}"
APP_BACKUPS="$BACKUP_ROOT/apps"
DB_BACKUPS="$BACKUP_ROOT/db"
DB_PATH="${PULSE_DB_PATH:-$HOME/Library/Application Support/Pulse/pulse.sqlite}"
TS="$(date '+%Y%m%d-%H%M%S')-$$"
EXPECTED_BID="com.pulse.menubar"
BACKUP_APP=""
DEPLOYED_NEW=0

cleanup() {
  rm -rf "$STAGING_APP"
}
trap cleanup EXIT

rollback() {
  echo "!! Deployment failed — initiating automatic rollback..." >&2
  pkill -TERM -f "$TARGET_APP/Contents/MacOS/Pulse" 2>/dev/null || true
  sleep 1
  if [[ -n "$BACKUP_APP" && -d "$BACKUP_APP" ]]; then
    rm -rf "$TARGET_APP"
    ditto "$BACKUP_APP" "$TARGET_APP"
    echo "Restored previous version from $BACKUP_APP" >&2
    if [[ "$NO_LAUNCH" -eq 0 ]]; then
      PULSE_DB_PATH="$DB_PATH" "$TARGET_APP/Contents/MacOS/Pulse" >/dev/null 2>&1 &
      RESTORE_PID=$!
      sleep 2
      if kill -0 "$RESTORE_PID" 2>/dev/null; then
        echo "Previous version relaunched successfully (PID $RESTORE_PID)." >&2
      fi
    fi
  else
    echo "No previous backup existed to restore." >&2
  fi
  exit 1
}

# 1. Run tests & build Release Pulse.app
if [[ "$SKIP_TESTS" -eq 0 ]]; then
  echo "[1/6] Running Swift Testing suite..."
  "$ROOT/scripts/run-tests.sh"
else
  echo "[1/6] Skipping tests (--skip-tests)"
fi

echo "[2/6] Building Release Pulse.app..."
"$ROOT/scripts/build-app.sh"

# 2. Verify built bundle
echo "[3/6] Verifying built Pulse.app..."
BUILT_BID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$BUILT_APP/Contents/Info.plist")"
BUILT_VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$BUILT_APP/Contents/Info.plist")"
BUILT_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$BUILT_APP/Contents/Info.plist")"
if [[ "$BUILT_BID" != "$EXPECTED_BID" ]]; then
  echo "Error: unexpected Bundle Identifier '$BUILT_BID' (expected '$EXPECTED_BID')" >&2
  exit 1
fi
codesign --verify --deep --strict "$BUILT_APP"

mkdir -p "$INSTALL_DIR" "$APP_BACKUPS" "$DB_BACKUPS"

# 3. Gracefully quit ONLY the Pulse instance installed at TARGET_APP
echo "[4/6] Stopping existing instance (if running at $TARGET_APP)..."
OLD_PIDS="$(pgrep -f "$TARGET_APP/Contents/MacOS/Pulse" || true)"
if [[ -n "$OLD_PIDS" ]]; then
  for pid in $OLD_PIDS; do
    kill -TERM "$pid" 2>/dev/null || true
  done
  for _ in {1..50}; do
    if ! pgrep -f "$TARGET_APP/Contents/MacOS/Pulse" >/dev/null 2>&1; then
      break
    fi
    sleep 0.1
  done
  if pgrep -f "$TARGET_APP/Contents/MacOS/Pulse" >/dev/null 2>&1; then
    echo "Pulse did not quit. Aborting without replacing the app." >&2
    exit 1
  fi
fi

# 4. WAL-safe SQLite backup (preserves history, custom pricing, project groups, subscriptions)
if [[ -f "$DB_PATH" ]] && command -v sqlite3 >/dev/null 2>&1; then
  DB_SNAP="$DB_BACKUPS/pulse-pre-deploy-${TS}.sqlite"
  sqlite3 "$DB_PATH" ".backup '$DB_SNAP'"
  echo "Database backed up to $DB_SNAP"
fi

# 5. Backup existing app bundle & swap atomically
echo "[5/6] Backing up previous app and deploying v${BUILT_VER} (Build ${BUILT_BUILD}) to $TARGET_APP..."
if [[ -d "$TARGET_APP" ]]; then
  OLD_VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$TARGET_APP/Contents/Info.plist" 2>/dev/null || echo 'unknown')"
  OLD_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$TARGET_APP/Contents/Info.plist" 2>/dev/null || echo '0')"
  BACKUP_APP="$APP_BACKUPS/Pulse-${OLD_VER}-b${OLD_BUILD}-${TS}.app"
  ditto "$TARGET_APP" "$BACKUP_APP"
  echo "Previous app backed up to $BACKUP_APP"
  codesign --verify --deep --strict "$BACKUP_APP"
fi

rm -rf "$STAGING_APP"
ditto "$BUILT_APP" "$STAGING_APP"
codesign --verify --deep --strict "$STAGING_APP"

OLD_APP="$INSTALL_DIR/.Pulse.previous-$$.app"
if [[ -d "$TARGET_APP" ]]; then
  mv "$TARGET_APP" "$OLD_APP"
fi
if ! mv "$STAGING_APP" "$TARGET_APP"; then
  if [[ -d "$OLD_APP" ]]; then mv "$OLD_APP" "$TARGET_APP"; fi
  exit 1
fi
if [[ -n "$BACKUP_APP" && -d "$OLD_APP" ]]; then rm -rf "$OLD_APP"; fi
DEPLOYED_NEW=1

# Register app & WidgetKit extension with LaunchServices and PlugInKit (non-fatal)
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$TARGET_APP" >/dev/null 2>&1 || true
if [[ -d "$TARGET_APP/Contents/PlugIns/PulseWidget.appex" ]]; then
  pluginkit -a "$TARGET_APP/Contents/PlugIns/PulseWidget.appex" >/dev/null 2>&1 || true
  pluginkit -e use -i "${EXPECTED_BID}.widget" >/dev/null 2>&1 || true
fi

# 6. Launch & health verify (rollback on any failure)
if [[ "$NO_LAUNCH" -eq 1 ]]; then
  echo "[6/6] Deployed cleanly without launching (--no-launch)."
  exit 0
fi

echo "[6/6] Launching $TARGET_APP and verifying startup health..."
if [[ "$SIMULATE_FAIL" -eq 1 ]]; then
  echo "Simulated launch failure triggered (--simulate-launch-failure)." >&2
  rollback
fi

PULSE_DB_PATH="$DB_PATH" "$TARGET_APP/Contents/MacOS/Pulse" >/dev/null 2>&1 &
NEW_PID=$!
for _ in {1..30}; do
  if ! kill -0 "$NEW_PID" 2>/dev/null; then
    echo "New Pulse process exited prematurely!" >&2
    rollback
  fi
  sleep 0.1
done

NEW_VER="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$TARGET_APP/Contents/Info.plist")"
NEW_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$TARGET_APP/Contents/Info.plist")"
echo "Deployed and verified: $TARGET_APP v${NEW_VER} (Build ${NEW_BUILD}, PID ${NEW_PID})"
if [[ -n "$BACKUP_APP" ]]; then
  echo "Backup retained at: $BACKUP_APP"
fi
