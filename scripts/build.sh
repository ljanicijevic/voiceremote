#!/bin/zsh
# Builds VoiceRemote.app (and the capture daemon).
#   ./scripts/build.sh            -> build/VoiceRemote.app
#   ./scripts/build.sh --install  -> also copies it to ~/Applications and (re)launches it
set -euo pipefail
cd "${0:A:h:h}"

swift build -c release --product VoiceRemote
swift build -c release --product voiceremote-capture

APP=build/VoiceRemote.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/VoiceRemote "$APP/Contents/MacOS/VoiceRemote"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"   # regenerate: see scripts/make-icon.swift
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>VoiceRemote</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIdentifier</key><string>local.voiceremote.app</string>
  <key>CFBundleName</key><string>VoiceRemote</string>
  <key>CFBundleDisplayName</key><string>VoiceRemote</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSUIElement</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Fallback dictation through the Mac's microphone when the Siri Remote's mic isn't available.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Transcribes what you say into the Siri Remote, on-device.</string>
</dict></plist>
PLIST
# A stable signing identity keeps macOS's Accessibility grant across rebuilds; ad-hoc signing loses it.
# Create one once in Keychain Access (Certificate Assistant > Create a Certificate, name
# "VoiceRemote Local Signing", type Code Signing), or set VOICEREMOTE_SIGN_IDENTITY.
IDENTITY="${VOICEREMOTE_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]] && security find-identity -p codesigning 2>/dev/null | grep -q '"VoiceRemote Local Signing"'; then
  IDENTITY="VoiceRemote Local Signing"
fi
if ! signed=$(codesign --force --sign "${IDENTITY:--}" "$APP" 2>&1); then print -r -- "$signed"; exit 1; fi
echo "Built $APP (signed: ${IDENTITY:-ad-hoc, so re-grant Accessibility after installing})"

if [[ "${1:-}" == "--install" ]]; then
  DEST="$HOME/Applications/VoiceRemote.app"
  mkdir -p "$HOME/Applications"
  pkill -x VoiceRemote 2>/dev/null && sleep 0.5 || true
  rm -rf "$DEST"
  cp -R "$APP" "$DEST"
  open "$DEST"
  echo "Installed and launched $DEST"
fi
