#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"

swift build -c release
python3 Scripts/generate_icon.py
iconutil -c icns Artifacts/AppIcon.iconset -o Resources/AppIcon.icns

APP=Artifacts/GitSight.app
BIN="$APP/Contents/MacOS/GitSight"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/GitSight "$BIN"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
chmod +x "$BIN"
plutil -lint "$APP/Contents/Info.plist"

# SwiftPM points the binary at search paths inside .build. Drop them, so the app loads nothing from there.
otool -l "$BIN" | sed -n 's/^ *path \(.*\) (offset [0-9]*)$/\1/p' | while IFS= read -r path; do
    case "$path" in
        "$ROOT"/*) install_name_tool -delete_rpath "$path" "$BIN" ;;
    esac
done

# Ad-hoc signature: no Developer ID, so macOS asks once before the first launch.
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"
