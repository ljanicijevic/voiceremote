#!/bin/zsh
# Reverts everything scripts/setup-capture.sh changed.   sudo ./scripts/uninstall-capture.sh
set -uo pipefail
[[ $EUID -eq 0 ]] || { echo "Please run with sudo: sudo $0"; exit 1; }

STATE_DIR="/Library/Application Support/VoiceRemote"
STATE="$STATE_DIR/setup-state"
DEBUG_PLIST=/Library/Preferences/com.apple.MobileBluetooth.debug.plist
HELPER=/Library/PrivilegedHelperTools/com.apple.bluetooth.PacketLoggerHelper
HELPER_PLIST=/Library/LaunchDaemons/com.apple.bluetooth.PacketLoggerHelper.plist
DAEMON_LABEL=local.voiceremote.capture
get() { grep "^$1=" "$STATE" 2>/dev/null | head -1 | cut -d= -f2-; }

echo "==> Removing voiceremote-capture daemon"
/bin/launchctl bootout system/$DAEMON_LABEL 2>/dev/null
rm -f /Library/LaunchDaemons/$DAEMON_LABEL.plist "$STATE_DIR/voiceremote-capture"
rm -rf /var/run/voiceremote
/usr/bin/pkill -f 'PacketLogger.app/Contents/Resources/packetlogger convert' 2>/dev/null

echo "==> Restoring Bluetooth debug preferences"
if [[ "$(get debug_plist_existed)" == 1 && -e "$STATE_DIR/MobileBluetooth.debug.backup.plist" ]]; then
  cp -p "$STATE_DIR/MobileBluetooth.debug.backup.plist" "$DEBUG_PLIST"
elif [[ "$(get debug_plist_existed)" == 0 ]]; then
  rm -f "$DEBUG_PLIST"
fi

echo "==> Restoring NVRAM"
prev="$(get nvram_previous)"
if [[ "$prev" == __unset__ ]]; then
  /usr/sbin/nvram -d SkipBluetoothPacketLogAuthorization 2>/dev/null
elif [[ -n "$prev" ]]; then
  /usr/sbin/nvram SkipBluetoothPacketLogAuthorization="$prev"
fi

echo "==> PacketLoggerHelper"
if [[ "$(get helper_loaded_by_us)" == 1 ]]; then /bin/launchctl bootout system/com.apple.bluetooth.PacketLoggerHelper 2>/dev/null; fi
[[ "$(get helper_plist_installed)" == 1 ]] && rm -f "$HELPER_PLIST"
[[ "$(get helper_installed)" == 1 ]] && rm -f "$HELPER"

/usr/bin/defaults delete com.apple.PacketLogger 'Last UsedPacket Priority Set' 2>/dev/null
rm -rf "$STATE_DIR"
if [[ -t 0 ]]; then
  read "reply?Restart Bluetooth now so tracing switches off? Devices reconnect within seconds. [Y/n] " || reply=y
  [[ ${reply:-y} == [Yy]* ]] && /usr/bin/pkill -x bluetoothd && echo "==> Bluetooth restarted"
fi
echo "Done. Bluetooth capture is fully disabled."
