#!/bin/sh
# Install the already-built local app using the stable identity from the user's login keychain.
set -eu
cd "$(dirname "$0")/.."
APP="$PWD/build/Kipimo.app"
test -x "$APP/Contents/MacOS/Kipimo"
# Stop on signing failure, before touching the running/installed copy.
codesign --force --sign "Kilele Local Signing" "$APP"
codesign --verify --deep --strict "$APP"
pkill -x Kipimo 2>/dev/null || true
ditto "$APP" /Applications/Kipimo.app
codesign --verify --deep --strict /Applications/Kipimo.app
open /Applications/Kipimo.app
