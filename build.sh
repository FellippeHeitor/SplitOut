#!/bin/sh
# Builds SplitOut.app next to this script. Needs only the Command Line Tools.
set -e
cd "$(dirname "$0")"
rm -rf SplitOut.app
mkdir -p SplitOut.app/Contents/MacOS
cp Info.plist SplitOut.app/Contents/Info.plist
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos14.4" \
  -framework AppKit -framework SwiftUI -framework CoreAudio -framework AudioToolbox -framework ServiceManagement \
  Sources/*.swift -o SplitOut.app/Contents/MacOS/SplitOut
codesign --force --sign - SplitOut.app
echo "Built $(pwd)/SplitOut.app"
