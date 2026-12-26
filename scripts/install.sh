#!/bin/zsh
# Release build, telepítés a /Applications mappába és indítás onnan.
#   scripts/install.sh
set -euo pipefail
cd "${0:A:h}/.."

DD=build/DD
APP="$DD/Build/Products/Release/SnapZone.app"
DEST=/Applications/SnapZone.app
mkdir -p "$DD"

echo "→ Build (Release)…"
xcodegen generate -q
if ! xcodebuild -project SnapZone.xcodeproj -scheme SnapZone -configuration Release \
        -derivedDataPath "$DD" -allowProvisioningUpdates build > "$DD/last-build.log" 2>&1; then
    grep -E " error: " "$DD/last-build.log" | head -20
    echo "✗ A build nem sikerült (teljes napló: $DD/last-build.log)"
    exit 1
fi
codesign --verify --strict "$APP"

echo "→ A futó SnapZone leállítása…"
osascript -e 'tell application id "com.zoard.SnapZone" to quit' >/dev/null 2>&1 || true
for _ in {1..30}; do pgrep -x SnapZone >/dev/null || break; sleep 0.2; done
pkill -x SnapZone 2>/dev/null || true

echo "→ Telepítés: $DEST"
rm -rf "$DEST"
ditto "$APP" "$DEST"

echo "→ Indítás"
open "$DEST"
echo "✓ Kész: $(defaults read "$DEST/Contents/Info" CFBundleShortVersionString)"
