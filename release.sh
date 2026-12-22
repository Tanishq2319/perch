#!/bin/zsh
# Makes the files for a GitHub release from the last commit: dist/Perch.dmg, dist/Perch.zip and checksums.
# Works on a clean copy, so nothing from Local/ (private add-ons, your signing identity) can get in.
set -e
cd "$(dirname "$0")"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
git archive HEAD | tar x -C "$T"
SIGN_ID= "$T/build.sh"
APP="$T/build/Perch.app"
codesign --verify --deep --strict "$APP"
rm -rf dist; mkdir -p dist "$T/dmg"
ditto -c -k --keepParent "$APP" dist/Perch.zip
cp -R "$APP" "$T/dmg/"; ln -s /Applications "$T/dmg/Applications"
hdiutil create -quiet -volname Perch -srcfolder "$T/dmg" -format UDZO dist/Perch.dmg
(cd dist && shasum -a 256 Perch.dmg Perch.zip > SHA256SUMS.txt)
ls -lh dist
