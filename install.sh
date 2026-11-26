#!/bin/zsh
# VoiceRemote installer: run it from the cloned repo.
#
#   ./install.sh                 guided install (asks before anything optional)
#   ./install.sh --yes           accept the recommended answer to every question
#   ./install.sh --skip-capture  don't offer the Siri Remote microphone setup
#   ./install.sh --skip-cert     don't offer to create a signing certificate
#   ./install.sh --no-install    only check and build (nothing is installed)
#
# Safe to run again at any time, e.g. after `git pull` to update.
set -euo pipefail
cd "${0:A:h}"

YES=0; SKIP_CAPTURE=0; SKIP_CERT=0; NO_INSTALL=0
for arg in "$@"; do
  case $arg in
    --yes|-y) YES=1 ;;
    --skip-capture) SKIP_CAPTURE=1 ;;
    --skip-cert) SKIP_CERT=1 ;;
    --no-install) NO_INSTALL=1 ;;
    -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
    *) print "Unknown option: $arg (see --help)"; exit 64 ;;
  esac
done

CERT_NAME="VoiceRemote Local Signing"
APP="$HOME/Applications/VoiceRemote.app"

step() { print -P "\n%B%F{cyan}==> $*%f%b"; }
ok()   { print -P "    %F{green}✓%f $*"; }
note() { print -P "    %F{yellow}•%f $*"; }
fail() { print -P "\n%F{red}✗ $*%f"; exit 1; }
# ask "Question?" [default y|n]: returns 0 for yes.
ask() {
  local default=${2:-y} reply
  if (( YES )); then [[ $default == y ]]; return; fi
  local hint="[Y/n]"; [[ $default == n ]] && hint="[y/N]"
  read "reply?    $1 $hint " || reply=""
  reply=${reply:-$default}
  [[ $reply == [Yy]* ]]
}

print -P "%BVoiceRemote installer%b"

# 1. macOS version (SpeechAnalyzer needs macOS 26)
step "Checking your Mac"
major=$(sw_vers -productVersion | cut -d. -f1)
(( major >= 26 )) || fail "VoiceRemote needs macOS 26 or later (this Mac runs $(sw_vers -productVersion))."
ok "macOS $(sw_vers -productVersion) on $(uname -m)"

# 2. Command Line Tools (swift + clang). Homebrew is not needed.
if ! xcode-select -p >/dev/null 2>&1 || ! xcrun --find swift >/dev/null 2>&1; then
  note "Apple's Command Line Tools are needed to build VoiceRemote."
  if ask "Open Apple's installer for them now?"; then
    xcode-select --install 2>/dev/null || true
    fail "Finish the Command Line Tools install in the window that opened, then run ./install.sh again."
  fi
  fail "Install the Command Line Tools (xcode-select --install), then run ./install.sh again."
fi
ok "Command Line Tools: $(xcrun swift --version 2>&1 | head -1 | sed 's/.*Swift version \([0-9.]*\).*/Swift \1/')"

# 3. Signing certificate, so macOS remembers permissions across updates
if (( ! SKIP_CERT && ! NO_INSTALL )); then
  step "Code signing"
  if security find-identity -p codesigning 2>/dev/null | grep -q "\"$CERT_NAME\""; then
    ok "Using your \"$CERT_NAME\" certificate"
  else
    note "Without a signing certificate, macOS forgets VoiceRemote's Accessibility permission"
    note "every time you update and rebuild it. A local self-signed certificate fixes that."
    if ask "Create a \"$CERT_NAME\" certificate in your login keychain?"; then
      ./scripts/make-signing-cert.sh
    else
      note "Skipped: the app will be ad-hoc signed (re-grant Accessibility after each update)."
    fi
  fi
fi

# 4. Build and install the app
step "Building VoiceRemote (first build takes a minute or two)"
mkdir -p .build
LOG=.build/install-build.log
build_args=(--install); (( NO_INSTALL )) && build_args=()
if ! ./scripts/build.sh "${build_args[@]}" > "$LOG" 2>&1; then
  print ""; grep -E 'error:' "$LOG" | head -20 || true; print ""; tail -15 "$LOG"
  fail "Build failed. Full log: $PWD/$LOG"
fi
ok "$(grep -E '^Built' "$LOG")"
if (( NO_INSTALL )); then ok "Not installed (--no-install)"; exit 0; fi
ok "Installed to $APP and started it"

# 5. Start at login
# Calls to the app binary get a timeout: an older build without these flags would start the app instead.
app_flag() { /usr/bin/perl -e 'alarm 10; exec @ARGV' "$APP/Contents/MacOS/VoiceRemote" "$@" 2>/dev/null; }
if [[ "$(app_flag --login-item-status)" != enabled ]]; then
  if ask "Start VoiceRemote automatically when you log in?"; then
    [[ "$(app_flag --login-item on)" == enabled ]] && ok "Will start at login" || note "Couldn't set it; use the menu bar icon › Launch at Login"
  fi
else
  ok "Starts at login"
fi

# 6. Is the remote paired?
step "Siri Remote"
# Paired remotes appear in the Bluetooth report even while asleep (under "Not Connected").
if system_profiler SPBluetoothDataType 2>/dev/null | grep -A1 'Vendor ID: 0x004C' | grep -qiE 'Product ID: 0x026[6d]'; then
  if hidutil list 2>/dev/null | grep -qiE '0x4c +0x26[6d]'; then
    ok "Siri Remote paired and connected"
  else
    ok "Siri Remote paired (asleep right now: press any button to wake it)"
  fi
else
  note "No Siri Remote found yet. To pair it: open System Settings › Bluetooth, hold the"
  note "remote close to the Mac and hold Menu + Volume Up for about 5 seconds, then click Connect."
  note "(This unpairs it from an Apple TV; pair it back there the same way.)"
fi

# 7. Optional: the remote's own microphone and touchpad
if (( ! SKIP_CAPTURE )); then
  step "Remote microphone and touchpad (optional)"
  if [[ -S /var/run/voiceremote/capture.sock ]]; then
    ok "Already set up"
  else
    note "Buttons and dictation (through the Mac's microphone) already work. To talk into the"
    note "remote itself and use its touchpad, VoiceRemote reads the Bluetooth traffic with"
    note "Apple's PacketLogger, which needs an admin password and a one-time setup. While it"
    note "runs, all Bluetooth traffic passes through a root process (see README › Security)."
    if ask "Set up the remote's microphone and touchpad now?" n; then
      pl=""
      for candidate in /Applications/PacketLogger.app "$HOME/Applications/PacketLogger.app" \
                       /Volumes/Additional\ Tools*/Hardware/PacketLogger.app(N) \
                       "$HOME"/Downloads/**/PacketLogger.app(N); do
        [[ -d $candidate ]] && { pl=$candidate; break; }
      done
      if [[ -z $pl ]]; then
        note "PacketLogger isn't installed. Download \"Additional Tools for Xcode\" (free Apple"
        note "account), drag Hardware/PacketLogger.app into /Applications, then run ./install.sh again."
        open "https://developer.apple.com/download/all/?q=Additional%20Tools%20for%20Xcode" || true
      else
        if [[ $pl != /Applications/PacketLogger.app ]]; then
          note "Found PacketLogger at $pl"
          if ask "Copy it to /Applications (so the setup keeps working if you delete the download)?"; then
            ditto "$pl" /Applications/PacketLogger.app && pl=/Applications/PacketLogger.app
          fi
        fi
        note "macOS will ask for your password (sudo)."
        sudo PL_APP="$pl" ./scripts/setup-capture.sh
      fi
    fi
  fi
fi

step "Done"
print "    VoiceRemote is running: look for the remote icon in the menu bar."
print "    • macOS asks once for Accessibility access: allow it so buttons can type and paste."
print "    • Hold Siri on the remote, speak, and let go: your words appear where you're typing."
print "    • Menu bar icon › Settings… (⌘,) to change buttons, gestures and dictation."
print "    To update later: git pull && ./install.sh.  To remove: ./uninstall.sh"
