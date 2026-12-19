#!/usr/bin/env bash
set -euo pipefail

SPARKLE_VERSION="${SPARKLE_VERSION:-2.11.0}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VENDOR_DIR="$ROOT/Vendor/Sparkle"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/pulse-sparkle.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

if [[ -d "$VENDOR_DIR/Sparkle.xcframework" && -x "$VENDOR_DIR/bin/sign_update" && -x "$VENDOR_DIR/bin/generate_keys" && -x "$VENDOR_DIR/bin/generate_appcast" && -f "$VENDOR_DIR/LICENSE" ]]; then
  echo "Sparkle $SPARKLE_VERSION is already vendored at $VENDOR_DIR"
  exit 0
fi

mkdir -p "$VENDOR_DIR/bin"
TAR_URL="https://github.com/sparkle-project/Sparkle/releases/download/${SPARKLE_VERSION}/Sparkle-${SPARKLE_VERSION}.tar.xz"
TAR_PATH="$TMP_DIR/Sparkle-${SPARKLE_VERSION}.tar.xz"

echo "[1/3] Downloading official Sparkle ${SPARKLE_VERSION}..."
curl -fL --retry 3 -o "$TAR_PATH" "$TAR_URL"

echo "[2/3] Extracting Sparkle.xcframework, CLI tools, and LICENSE..."
mkdir -p "$TMP_DIR/extracted"
tar -xf "$TAR_PATH" -C "$TMP_DIR/extracted"

if [[ -d "$TMP_DIR/extracted/Sparkle.xcframework" ]]; then
  rm -rf "$VENDOR_DIR/Sparkle.xcframework"
  ditto "$TMP_DIR/extracted/Sparkle.xcframework" "$VENDOR_DIR/Sparkle.xcframework"
else
  # Fallback: wrap Sparkle.framework into xcframework if tarball only contains raw framework
  echo "Sparkle.xcframework missing in tarball, downloading Sparkle-for-Swift-Package-Manager.zip..."
  SPM_URL="https://github.com/sparkle-project/Sparkle/releases/download/${SPARKLE_VERSION}/Sparkle-for-Swift-Package-Manager.zip"
  SPM_ZIP="$TMP_DIR/Sparkle-SPM.zip"
  curl -fL --retry 3 -o "$SPM_ZIP" "$SPM_URL"
  mkdir -p "$TMP_DIR/spm"
  ditto -xk "$SPM_ZIP" "$TMP_DIR/spm"
  rm -rf "$VENDOR_DIR/Sparkle.xcframework"
  ditto "$TMP_DIR/spm/Sparkle.xcframework" "$VENDOR_DIR/Sparkle.xcframework"
fi

for tool in generate_keys sign_update generate_appcast; do
  cp "$TMP_DIR/extracted/bin/$tool" "$VENDOR_DIR/bin/$tool"
  chmod +x "$VENDOR_DIR/bin/$tool"
done
cp "$TMP_DIR/extracted/LICENSE" "$VENDOR_DIR/LICENSE"

echo "[3/3] Done. Vendored Sparkle ${SPARKLE_VERSION} in $VENDOR_DIR"
ls -la "$VENDOR_DIR" "$VENDOR_DIR/bin"
