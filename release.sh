#!/bin/sh
# Packages an unsigned (ad-hoc signed, not notarized) universal build into dist/.
# ./release.sh 0.1.0-beta.1     the part before "-" must match Info.plist
set -e
cd "$(dirname "$0")"
version=${1:?usage: ./release.sh version}
plist=$(plutil -extract CFBundleShortVersionString raw Info.plist)
[ "${version%%-*}" = "$plist" ] || { echo "Info.plist says $plist, not ${version%%-*}" >&2; exit 1; }
ARCHS="arm64 x86_64" ./build.sh
codesign --verify --strict SplitOut.app
mkdir -p dist
zip="SplitOut-$version.zip"
rm -f "dist/$zip" "dist/$zip.sha256"
ditto -c -k --norsrc --keepParent SplitOut.app "dist/$zip"
(cd dist && shasum -a 256 "$zip" | tee "$zip.sha256")
