#!/bin/bash
# Creates a distributable DMG for Mac Pkg Installer

set -e
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="Mac Pkg Installer"
SRC_APP="$SCRIPT_DIR/$APP_NAME.app"
DMG_NAME="MacPkgInstaller"
FINAL_DMG="$SCRIPT_DIR/${DMG_NAME}.dmg"
VOLUME_NAME="Mac Pkg Installer"
TMP_DMG="$SCRIPT_DIR/.tmp_${DMG_NAME}.dmg"
TMP_MOUNT="/Volumes/${DMG_NAME}_tmp"

if [ ! -d "$SRC_APP" ]; then
  echo "Error: $SRC_APP not found. Build the app first (Xcode or run build)."
  exit 1
fi

# Remove old artifacts
rm -f "$TMP_DMG" "$FINAL_DMG"
rm -rf "$TMP_MOUNT" 2>/dev/null || true

# Size: leave room for app + Applications link + padding
APP_SIZE=$(du -sm "$SRC_APP" | cut -f1)
DMG_SIZE=$((APP_SIZE + 10))
if [ "$DMG_SIZE" -lt 50 ]; then DMG_SIZE=50; fi

echo "Creating disk image (${DMG_SIZE}MB)..."
hdiutil create -size "${DMG_SIZE}m" -fs HFS+ -volname "$VOLUME_NAME" -layout SPUD "$TMP_DMG"

echo "Mounting..."
hdiutil attach "$TMP_DMG" -mountpoint "$TMP_MOUNT" -nobrowse

echo "Copying app and adding Applications link..."
cp -R "$SRC_APP" "$TMP_MOUNT/"
ln -s /Applications "$TMP_MOUNT/Applications"

echo "Unmounting..."
hdiutil detach "$TMP_MOUNT" -force 2>/dev/null || true
sleep 1

echo "Converting to read-only compressed DMG..."
hdiutil convert "$TMP_DMG" -format UDZO -imagekey zlib-level=9 -o "$FINAL_DMG"

rm -f "$TMP_DMG"
echo "Done: $FINAL_DMG"
