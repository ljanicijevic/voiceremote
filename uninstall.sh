#!/bin/zsh
# Removes VoiceRemote. Asks before deleting your settings or the signing certificate.
#   ./uninstall.sh
set -uo pipefail
cd "${0:A:h}"
APP="$HOME/Applications/VoiceRemote.app"
ask() { local reply; read "reply?$1 [y/N] " || reply=""; [[ $reply == [Yy]* ]]; }

# Timeout: an older build without --login-item would start the app instead of exiting.
[[ -x "$APP/Contents/MacOS/VoiceRemote" ]] && /usr/bin/perl -e 'alarm 10; exec @ARGV' "$APP/Contents/MacOS/VoiceRemote" --login-item off >/dev/null 2>&1
pkill -x VoiceRemote 2>/dev/null
rm -rf "$APP" && echo "Removed $APP (and its login item)."

if [[ -e /Library/LaunchDaemons/local.voiceremote.capture.plist ]]; then
  if ask "Remove the remote microphone setup too (needs your password)?"; then
    sudo ./scripts/uninstall-capture.sh
  fi
fi
if [[ -d "$HOME/.config/voiceremote" ]] && ask "Delete your VoiceRemote settings and log (~/.config/voiceremote)?"; then
  rm -rf "$HOME/.config/voiceremote" "$HOME/Library/Logs/VoiceRemote.log" && echo "Settings deleted."
fi
if security find-identity -p codesigning 2>/dev/null | grep -q '"VoiceRemote Local Signing"' \
   && ask "Delete the \"VoiceRemote Local Signing\" certificate?"; then
  security delete-identity -c "VoiceRemote Local Signing" >/dev/null && echo "Certificate deleted."
fi
echo "VoiceRemote is uninstalled."
