#!/usr/bin/env bash
# Assembles Yirong.app. A bundle is required for camera access: macOS
# attributes the permission to a bundle identifier, so a bare SwiftPM binary
# gets attributed to whatever terminal launched it, if it works at all.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/Yirong.app"
CONFIG="${1:-release}"

BINARY="$ROOT/.build/$CONFIG/Yirong"
if [ ! -x "$BINARY" ]; then
    echo "build first: swift build -c $CONFIG" >&2
    exit 1
fi

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BINARY" "$APP/Contents/MacOS/Yirong"
cp "$ROOT/Vendor/onnxruntime/lib/"libonnxruntime.*.dylib "$APP/Contents/Frameworks/"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"

# Localisations go in the main bundle, so SwiftUI's own string lookup finds
# them without every call site naming a bundle.
for lproj in "$ROOT/Localization"/*.lproj; do
    cp -R "$lproj" "$APP/Contents/Resources/"
done

# A face to start with, so the app does something before anything is chosen.
cp "$ROOT/Resources/DefaultSource.jpg" "$APP/Contents/Resources/"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/"

# The model set runs to several gigabytes, so it is not copied into the bundle.
# Application Support is pointed at the working tree instead; the app checks
# there first. A distributed build would place real files at the same path.
SUPPORT="$HOME/Library/Application Support/Yirong"
mkdir -p "$SUPPORT"
if [ -L "$SUPPORT/Models" ] || [ ! -e "$SUPPORT/Models" ]; then
    ln -sfn "$ROOT/Models" "$SUPPORT/Models"
    echo "models linked: $SUPPORT/Models -> $ROOT/Models"
else
    echo "models left alone: $SUPPORT/Models is a real directory"
fi

# Ad-hoc signature. Without one, TCC will not persist the camera grant and
# re-prompts on every launch.
codesign --force --deep --sign - "$APP" 2>/dev/null || \
    echo "warning: codesign failed; camera permission may not persist" >&2

echo "built $APP"
