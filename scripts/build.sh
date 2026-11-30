#!/bin/sh
# Builds build/Kipimo.app. With --install, copies it to /Applications and opens it.
set -e
cd "$(dirname "$0")/.."
swift build -c release
APP=build/Kipimo.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/KipimoApp "$APP/Contents/MacOS/Kipimo"
cp Support/Info.plist "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources/LiveHelper" && cp -R LiveHelper/Kipimo "$APP/Contents/Resources/LiveHelper/"
ICONSET=$(mktemp -d)/Kipimo.iconset
mkdir -p "$ICONSET"
.build/release/kipimo icon "$ICONSET/icon_512x512@2x.png"
for sz in 16 32 128 256 512; do
  sips -z $sz $sz "$ICONSET/icon_512x512@2x.png" --out "$ICONSET/icon_${sz}x${sz}.png" >/dev/null
  d=$((sz * 2)); [ $d -lt 1024 ] && sips -z $d $d "$ICONSET/icon_512x512@2x.png" --out "$ICONSET/icon_${sz}x${sz}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/Kipimo.icns"
# A stable signature (Kilele's local signing identity, if made) keeps the audio-recording and Accessibility
# permissions across rebuilds; ad-hoc signing would make macOS ask again after every build.
SIGN=-
security find-certificate -c "Kilele Local Signing" >/dev/null 2>&1 && SIGN="Kilele Local Signing"
codesign --force --sign "$SIGN" "$APP"
echo "Built $APP (signed: $SIGN)"
if [ "$1" = "--install" ]; then
  pkill -x Kipimo 2>/dev/null || true
  rm -rf /Applications/Kipimo.app
  cp -R "$APP" /Applications/Kipimo.app
  open /Applications/Kipimo.app
  echo "Installed and opened /Applications/Kipimo.app"
fi
