#!/bin/sh
set -eu
cd "$(dirname "$0")"
swift build -c release --disable-sandbox
bin=$(swift build -c release --show-bin-path)
bundle="$PWD/.build/Batya Parent.app"
mkdir -p "$bundle/Contents/MacOS"
cp "$bin/BatyaParent" "$bundle/Contents/MacOS/BatyaParent"
cp Info.plist "$bundle/Contents/Info.plist"
codesign --force --sign - "$bundle"
printf '%s\n' "$bundle"
