#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED="/tmp/DictaTrioDerivedData"
SIGN_IDENTITY="${DICTATRIO_SIGN_IDENTITY:-${LIVEBUDDY_SIGN_IDENTITY:-LiveBuddy Local Code Signing}}"
PRODUCT="$DERIVED/Build/Products/Release/DictaTrio.app"
INSTALLED="/Applications/DictaTrio.app"
DIST="$REPO_DIR/dist/DictaTrio.app"

verify_release() {
  codesign --verify --deep --strict "$1"
  codesign -dv --verbose=4 "$1" 2>&1 | grep -Fx "Authority=$SIGN_IDENTITY"
  diff -qr "$PRODUCT" "$1"
}

echo "Building Release DictaTrio signed with $SIGN_IDENTITY"
xcodebuild -quiet \
  -project "$REPO_DIR/DictaTrio.xcodeproj" \
  -scheme DictaTrio \
  -destination 'platform=macOS' \
  -configuration Release \
  -derivedDataPath "$DERIVED" \
  DEVELOPMENT_TEAM= \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY="$SIGN_IDENTITY" \
  build

codesign --verify --deep --strict "$PRODUCT"
stage="$(mktemp -d /Applications/.DictaTrio.XXXXXX)"
dist_stage=""
cleanup() {
  if [[ -d "$stage/previous.app" && ! -e "$INSTALLED" ]]; then
    mv "$stage/previous.app" "$INSTALLED"
  fi
  if [[ -n "$dist_stage" ]]; then
    if [[ -d "$dist_stage/previous.app" && ! -e "$DIST" ]]; then
      mv "$dist_stage/previous.app" "$DIST"
    fi
    rm -rf "$dist_stage"
  fi
  rm -rf "$stage"
}
trap cleanup EXIT

ditto --norsrc --noextattr "$PRODUCT" "$stage/DictaTrio.app"
verify_release "$stage/DictaTrio.app"

if [[ -d "$REPO_DIR/dist" ]]; then
  dist_stage="$(mktemp -d "$REPO_DIR/dist/.DictaTrio.XXXXXX")"
  ditto --norsrc --noextattr "$PRODUCT" "$dist_stage/DictaTrio.app"
  diff -qr "$PRODUCT" "$dist_stage/DictaTrio.app"
  codesign --verify --deep "$dist_stage/DictaTrio.app"
  # A network share can misreport Finder metadata. Validate a full round trip on APFS.
  ditto "$dist_stage/DictaTrio.app" "$stage/readback.app"
  verify_release "$stage/readback.app"
  # Keep a transportable copy free of network-volume metadata.
  ditto -c -k --norsrc --noextattr --keepParent "$PRODUCT" "$dist_stage/DictaTrio.zip"
  ditto -x -k "$dist_stage/DictaTrio.zip" "$stage/archive"
  verify_release "$stage/archive/DictaTrio.app"
  if [[ -e "$DIST" ]]; then mv "$DIST" "$dist_stage/previous.app"; fi
  mv "$dist_stage/DictaTrio.app" "$DIST"
  mv "$dist_stage/DictaTrio.zip" "$REPO_DIR/dist/DictaTrio.zip"
  echo "Verified dist/DictaTrio.app, its local copy and the extracted ZIP"
fi

# Only stop the installed app, leaving development and test hosts alone.
process='^/Applications/DictaTrio[.]app/Contents/MacOS/DictaTrio( |$)'
if pgrep -f "$process" >/dev/null; then
  pkill -TERM -f "$process"
  for _ in {1..50}; do
    if ! pgrep -f "$process" >/dev/null; then break; fi
    sleep 0.1
  done
  if pgrep -f "$process" >/dev/null; then echo "DictaTrio is still running" >&2; exit 1; fi
fi
if [[ -e "$INSTALLED" ]]; then mv "$INSTALLED" "$stage/previous.app"; fi
mv "$stage/DictaTrio.app" "$INSTALLED"
verify_release "$INSTALLED"
open "$INSTALLED"
echo "Installed and launched $INSTALLED"
