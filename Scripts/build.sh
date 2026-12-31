#!/usr/bin/env bash
# Builds Hintshot.app.
#   --install   put it in /Applications and relaunch it
# The build number is the commit count. SIGN_IDENTITY picks a certificate (- for none).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT/build"
APP="$BUILD_DIR/Hintshot.app"
VERSION="${VERSION:-1.0}"
BUILD_NUMBER="$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 1)"
INSTALL=0

for arg in "$@"; do
    case "$arg" in
        --install) INSTALL=1 ;;
        -h|--help)
            echo "usage: build.sh [--install]"
            echo "  --install   put the app in /Applications and relaunch it"
            exit 0 ;;
        *) echo "unknown option: $arg" >&2; exit 2 ;;
    esac
done

# A stable signature keeps Screen Recording, Accessibility and the login item granted across rebuilds.
IDENTITIES="$(security find-identity -v -p codesigning || true)"
IDENTITY="${SIGN_IDENTITY:-}"
[[ -z "$IDENTITY" ]] && IDENTITY="$(printf '%s' "$IDENTITIES" | grep -o '"Developer ID Application:[^"]*"' | head -1 | tr -d '"' || true)"
[[ -z "$IDENTITY" ]] && IDENTITY="$(printf '%s' "$IDENTITIES" | grep -o '"Apple Development:[^"]*"' | head -1 | tr -d '"' || true)"
[[ -z "$IDENTITY" ]] && IDENTITY="-"

echo "▸ Compiling"
swift build -c release --product Hintshot
BIN="$(swift build -c release --show-bin-path)/Hintshot"

echo "▸ Assembling bundle"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Hintshot"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Hintshot</string>
    <key>CFBundleDisplayName</key><string>Hintshot</string>
    <key>CFBundleIdentifier</key><string>com.schmedu.hintshot</string>
    <key>CFBundleExecutable</key><string>Hintshot</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHumanReadableCopyright</key><string>Eduard Uffelmann</string>
</dict>
</plist>
PLIST

echo "▸ Icon"
ICONSET="$BUILD_DIR/AppIcon.iconset"
PNG="$BUILD_DIR/icon-1024.png"
rm -rf "$ICONSET"; mkdir -p "$ICONSET"
swift "$ROOT/Scripts/make-icon.swift" "$PNG" >/dev/null
for pair in "16 16x16" "32 16x16@2x" "32 32x32" "64 32x32@2x" "128 128x128" "256 128x128@2x" "256 256x256" "512 256x256@2x" "512 512x512" "1024 512x512@2x"; do
    set -- $pair
    sips -z "$1" "$1" "$PNG" --out "$ICONSET/icon_$2.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

echo "▸ Signing"
codesign --force --options runtime --timestamp=none --sign "$IDENTITY" "$APP"
if [[ "$IDENTITY" == "-" ]]; then
    echo "  no certificate found: macOS asks for the permissions again after every rebuild"
else
    echo "  signed with: $IDENTITY"
fi

if [[ $INSTALL -eq 1 ]]; then
    echo "▸ Installing to /Applications"
    # Only the installed app: a --demo or --render run from .build has the same name.
    PID="$(ps -axo pid=,comm= | awk '$2 == "/Applications/Hintshot.app/Contents/MacOS/Hintshot" { print $1 }')"
    [[ -n "$PID" ]] && kill $PID
    sleep 1
    rm -rf "/Applications/Hintshot.app"
    cp -R "$APP" "/Applications/Hintshot.app"
    open -a "/Applications/Hintshot.app"
    echo "  running from /Applications/Hintshot.app"
else
    echo "▸ Built: $APP"
fi
