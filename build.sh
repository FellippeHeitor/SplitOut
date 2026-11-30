#!/bin/sh
# Builds SplitOut.app next to this script. Needs only the Command Line Tools.
# ARCHS="arm64 x86_64" ./build.sh builds for both kinds of Mac.
set -e
cd "$(dirname "$0")"
rm -rf SplitOut.app
mkdir -p SplitOut.app/Contents/MacOS SplitOut.app/Contents/Resources
cp Info.plist SplitOut.app/Contents/Info.plist
cp Resources/AppIcon.icns LICENSE SplitOut.app/Contents/Resources/
binary=SplitOut.app/Contents/MacOS/SplitOut
slices=
for arch in ${ARCHS:-$(uname -m)}; do
  swiftc -O -swift-version 5 -target "$arch-apple-macos14.4" \
    -framework AppKit -framework SwiftUI -framework CoreAudio -framework AudioToolbox -framework ServiceManagement \
    Sources/*.swift -o "$binary-$arch"
  slices="$slices $binary-$arch"
done
lipo -create $slices -output "$binary"
rm $slices
codesign --force --sign - SplitOut.app
echo "Built $(pwd)/SplitOut.app"
