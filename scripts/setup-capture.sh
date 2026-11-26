#!/bin/zsh
# One-time setup for reading the Siri Remote's microphone and touchpad on macOS.
#
#   sudo ./scripts/setup-capture.sh
#
# macOS hands the remote's audio and touch frames to its own drivers only, so VoiceRemote reads
# them from the Bluetooth HCI stream with Apple's PacketLogger. This script makes these system
# changes, records exactly what it changed, and scripts/uninstall-capture.sh reverts all of them:
#
#   1. Installs Apple's PacketLoggerHelper (copied from PacketLogger.app) as a LaunchDaemon.
#   2. Enables Bluetooth HCI tracing in /Library/Preferences/com.apple.MobileBluetooth.debug.plist
#      (the existing file, if any, is backed up first).
#   3. Sets the NVRAM variable SkipBluetoothPacketLogAuthorization so capture runs unattended.
#   4. Sets root's PacketLogger "live capture source" preference.
#   5. Installs the voiceremote-capture LaunchDaemon. It runs as root, starts PacketLogger only
#      while VoiceRemote is connected, and forwards ONLY Siri Remote frames to your user through
#      /var/run/voiceremote/capture.sock (mode 0600, owned by you). Other Bluetooth traffic
#      (keyboards, headphones, ...) never leaves that root process.
#
# Security note: while capture runs, all Bluetooth traffic on this Mac flows through PacketLogger
# inside the root daemon. Run scripts/uninstall-capture.sh to turn everything off.
set -euo pipefail

[[ $EUID -eq 0 ]] || { echo "Please run with sudo: sudo $0"; exit 1; }
[[ -n "${SUDO_UID:-}" && "$SUDO_UID" != 0 ]] || { echo "Run this through sudo from your own user account."; exit 1; }

REPO="${0:A:h:h}"
PL_APP="${PL_APP:-/Applications/PacketLogger.app}"
PL="$PL_APP/Contents/Resources/packetlogger"
HELPER_SRC="$PL_APP/Contents/Library/LaunchServices/com.apple.bluetooth.PacketLoggerHelper"
HELPER=/Library/PrivilegedHelperTools/com.apple.bluetooth.PacketLoggerHelper
HELPER_PLIST=/Library/LaunchDaemons/com.apple.bluetooth.PacketLoggerHelper.plist
DEBUG_PLIST=/Library/Preferences/com.apple.MobileBluetooth.debug.plist
STATE_DIR="/Library/Application Support/VoiceRemote"
STATE="$STATE_DIR/setup-state"
DAEMON_SRC="$REPO/.build/release/voiceremote-capture"
DAEMON="$STATE_DIR/voiceremote-capture"
DAEMON_LABEL=local.voiceremote.capture
DAEMON_PLIST=/Library/LaunchDaemons/$DAEMON_LABEL.plist

say() { print -P "%F{cyan}==>%f $*"; }

say "Checking Apple signatures"
/usr/bin/codesign --verify --strict -R='identifier "com.apple.packetlogger" and anchor apple' "$PL" \
  || { echo "PacketLogger not found or not Apple-signed at $PL"; exit 1; }
/usr/bin/codesign --verify --strict -R='identifier "com.apple.bluetooth.PacketLoggerHelper" and anchor apple' "$HELPER_SRC" \
  || { echo "PacketLoggerHelper inside PacketLogger.app is missing or not Apple-signed"; exit 1; }
[[ -x "$DAEMON_SRC" ]] || { echo "Build first: swift build -c release (missing $DAEMON_SRC)"; exit 1; }

mkdir -p "$STATE_DIR"; chown root:wheel "$STATE_DIR"; chmod 755 "$STATE_DIR"
[[ -f "$STATE" ]] || : > "$STATE"
record() { grep -q "^$1=" "$STATE" 2>/dev/null || echo "$1=$2" >> "$STATE"; }

say "1/5 PacketLoggerHelper"
if [[ -e "$HELPER" ]]; then
  echo "    already installed"
else
  /usr/bin/install -m 755 -o root -g wheel "$HELPER_SRC" "$HELPER"
  record helper_installed 1
fi
if [[ ! -e "$HELPER_PLIST" ]]; then
  tmp=$(mktemp -t plhelper); print '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict/></plist>' > "$tmp"
  /usr/libexec/PlistBuddy -c 'Add :Label string com.apple.bluetooth.PacketLoggerHelper' \
    -c "Add :ProgramArguments array" -c "Add :ProgramArguments:0 string $HELPER" \
    -c 'Add :MachServices dict' -c 'Add :MachServices:com.apple.bluetooth.PacketLoggerHelper bool true' \
    -c 'Add :RunAtLoad bool true' "$tmp" >/dev/null
  /usr/bin/install -m 644 -o root -g wheel "$tmp" "$HELPER_PLIST"; rm -f "$tmp"
  record helper_plist_installed 1
fi
if ! /bin/launchctl print system/com.apple.bluetooth.PacketLoggerHelper >/dev/null 2>&1; then
  /bin/launchctl bootstrap system "$HELPER_PLIST" 2>/dev/null || true
  record helper_loaded_by_us 1
fi

say "2/5 Bluetooth HCI tracing"
tracing_was_on=0
/usr/bin/defaults read "${DEBUG_PLIST%.plist}" HCITraces 2>/dev/null | grep -q 'StackDebugEnabled = 1' && tracing_was_on=1
if [[ -e "$DEBUG_PLIST" ]]; then
  [[ -e "$STATE_DIR/MobileBluetooth.debug.backup.plist" ]] || cp -p "$DEBUG_PLIST" "$STATE_DIR/MobileBluetooth.debug.backup.plist"
  record debug_plist_existed 1
else
  record debug_plist_existed 0
fi
/usr/bin/defaults write "${DEBUG_PLIST%.plist}" HCITraces -dict StackDebugEnabled -bool true
/usr/bin/defaults write "${DEBUG_PLIST%.plist}" HCI -dict lmpRouting -bool true
/usr/bin/defaults write "${DEBUG_PLIST%.plist}" FWStreamLogging -dict FWCoreDumpEnable -bool true FWStreamLoggingEnable -bool true

say "3/5 NVRAM SkipBluetoothPacketLogAuthorization"
if prev=$(/usr/sbin/nvram SkipBluetoothPacketLogAuthorization 2>/dev/null); then
  record nvram_previous "$(print -r -- "$prev" | cut -f2-)"
else
  record nvram_previous __unset__
fi
/usr/sbin/nvram SkipBluetoothPacketLogAuthorization=" "

say "4/5 PacketLogger live-capture source (root preference)"
/usr/bin/defaults write com.apple.PacketLogger 'Last UsedPacket Priority Set' -int 3

say "5/5 voiceremote-capture daemon"
/bin/launchctl bootout system/$DAEMON_LABEL 2>/dev/null || true
/usr/bin/install -m 755 -o root -g wheel "$DAEMON_SRC" "$DAEMON"
cat > "$DAEMON_PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$DAEMON_LABEL</string>
  <key>ProgramArguments</key><array>
    <string>$DAEMON</string><string>--uid</string><string>$SUDO_UID</string>
    <string>--packetlogger</string><string>$PL</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardErrorPath</key><string>/var/log/voiceremote-capture.log</string>
  <key>StandardOutPath</key><string>/var/log/voiceremote-capture.log</string>
</dict></plist>
PLIST
chown root:wheel "$DAEMON_PLIST"; chmod 644 "$DAEMON_PLIST"
/bin/launchctl bootstrap system "$DAEMON_PLIST"
sleep 1
if [[ -S /var/run/voiceremote/capture.sock ]]; then
  say "Done. Capture socket is up: /var/run/voiceremote/capture.sock"
else
  echo "Daemon installed but the socket is not up yet; see /var/log/voiceremote-capture.log"
fi
# bluetoothd reads the tracing setting only when it starts.
if (( ! tracing_was_on )); then
  if [[ -t 0 ]]; then
    read "reply?Restart Bluetooth now so the change takes effect? Devices reconnect within seconds; press a remote button to wake it. [Y/n] " || reply=y
  else
    reply=n
  fi
  if [[ ${reply:-y} == [Yy]* ]]; then
    /usr/bin/pkill -x bluetoothd && say "Bluetooth restarted"
  else
    echo "Restart Bluetooth before using the remote mic: sudo pkill bluetoothd (or reboot)."
  fi
fi
echo "To undo everything: sudo ./scripts/uninstall-capture.sh"
