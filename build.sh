#!/bin/zsh
# Builds build/Perch.app. Pass --install to copy it to /Applications and launch it.
set -e
cd "$(dirname "$0")"
APP=build/Perch.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# Anything in Local/ is yours alone: git ignores it. Swift files there are compiled in (see AlertSource).
LOCAL=(Local/*.swift(N)); [[ -n "$LOCAL" ]] && LOCAL+=(-D LOCAL)
swiftc -O -swift-version 5 -target arm64-apple-macosx26.0 Sources/*.swift "${LOCAL[@]}" -o "$APP/Contents/MacOS/Perch"
cp Resources/* "$APP/Contents/Resources/"
clang -O2 -fobjc-arc -dynamiclib -arch arm64 -arch arm64e -mmacosx-version-min=14.0 -framework Foundation \
  Helper/nowplaying.m -o "$APP/Contents/Resources/libnowplaying.dylib"
# A stable identity lets macOS remember permissions across rebuilds; ad-hoc signing would reset them.
# Put the hash of yours, from `security find-identity -v -p codesigning`, in Local/signing-id or $SIGN_ID.
ID="${SIGN_ID:-$(cat Local/signing-id 2>/dev/null || true)}"
[[ -n "$ID" ]] && security find-identity -v -p codesigning | grep -q "$ID" || ID=-
codesign --force -s - "$APP/Contents/Resources/libnowplaying.dylib"
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Perch</string>
<key>CFBundleExecutable</key><string>Perch</string>
<key>CFBundleIdentifier</key><string>local.perch.notch</string>
<key>CFBundleIconFile</key><string>Perch</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.1</string>
<key>CFBundleVersion</key><string>2</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
<key>LSUIElement</key><true/>
<key>NSMicrophoneUsageDescription</key><string>Perch listens while you dictate. Speech is turned into text on this Mac; the text is then tidied up by Claude.</string>
<key>NSSpeechRecognitionUsageDescription</key><string>Perch turns your speech into text on this Mac.</string>
<key>NSCalendarsFullAccessUsageDescription</key><string>Perch shows your next events in the notch.</string>
<key>NSAudioCaptureUsageDescription</key><string>Perch listens to system audio for meeting notes, and for the music bars if you turn that on. Audio is never saved.</string>
<key>NSCameraUsageDescription</key><string>Perch shows your camera as a mirror. Nothing is recorded.</string>
<key>NSAppleEventsUsageDescription</key><string>Perch brings the right Terminal tab forward when you click a Claude Code session.</string>
</dict></plist>
P
codesign --force -s "$ID" "$APP"
echo "Built $APP"
if [[ "$1" == "--install" ]]; then
  pkill -x Perch || true; sleep 0.5
  rm -rf /Applications/Perch.app; cp -R "$APP" /Applications/; open /Applications/Perch.app
  echo "Installed and running"
fi
