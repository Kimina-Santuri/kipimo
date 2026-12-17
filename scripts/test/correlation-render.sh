#!/bin/sh
# Renders the Correlation meter to PNGs in DIR (default /tmp) without opening a window. Run `swift build -c release` first.
set -e
cd "$(dirname "$0")/../.."
OUT=${1:-/tmp}
B=.build/arm64-apple-macosx/release
APP=$(ls Sources/KipimoApp/*.swift | grep -v '/main.swift$')
swiftc -O -module-name KipimoApp -parse-as-library -I $B/Modules -Xcc -fmodule-map-file=$B/KipimoRing.build/module.modulemap \
  $APP scripts/test/correlation-render.swift $B/KipimoCore.build/*.o $B/KipimoRing.build/*.o \
  -framework Accelerate -framework AVFoundation -framework CoreAudio -framework ServiceManagement \
  -o "$OUT/kipimo-correlation-render"
"$OUT/kipimo-correlation-render" "$OUT"
