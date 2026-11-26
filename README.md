<p align="center"><img src="docs/icon.png" width="160" alt="VoiceRemote app icon: a black remote sending red and orange voice waves"></p>

# VoiceRemote

Turns a 1st-generation Apple TV Siri Remote (A1513, also A1962) into a vibe-coding remote for macOS:

- **Talk into the remote.** Hold Siri, speak, let go. The remote's own microphone audio is transcribed on-device and typed into whatever app has focus (Claude, VS Code, Terminal, …).
- **Map every button and touchpad gesture** to key combos, text, shell commands, apps or media keys, with per-app overrides. Edit a JSON file and it reloads live.

Everything runs locally: no cloud speech service, no network.

## Quick start

You need a Mac with **macOS 26** and a **1st-generation Siri Remote** (the black one with a glass touch surface on top, model A1513 or A1962). No Xcode and no Homebrew are needed.

```bash
git clone https://github.com/lukajanicijevic-pathfindr/voiceremote.git
```

```bash
cd voiceremote && ./install.sh
```

The installer asks before each optional step:

- **Checks:** macOS version and Apple's Command Line Tools (it opens Apple's installer if they're missing).
- **Signing:** offers to create a local signing certificate, so updates keep macOS's permissions.
- **Install:** builds the app, puts it in `~/Applications`, and starts it. It can also start automatically when you log in.
- **Remote:** checks that the remote is paired, and offers the optional remote-microphone setup.

Then:

1. **Pair the remote** if you haven't yet. Open System Settings → Bluetooth, hold the remote near the Mac and hold **Menu + Volume Up** for about 5 s, then click Connect. This unpairs it from an Apple TV; pair it back there the same way.
2. **Allow Accessibility** when macOS asks, so the remote's buttons can type and paste.
3. **Hold Siri, speak, let go.** Your words appear wherever you're typing.

On first launch, Settings opens with a checklist showing what's left to do.

**Talking into the remote itself (optional).** Without this step, dictation uses the Mac's microphone. To use the remote's own mic and its touchpad, download *Additional Tools for Xcode 26* from [developer.apple.com/download/all](https://developer.apple.com/download/all/?q=Additional%20Tools%20for%20Xcode) (free Apple account). Then run `./install.sh` again and choose the microphone setup. It finds PacketLogger in the download, asks for your password once, and restarts Bluetooth for you. [How it works](#how-it-works) and [Security and privacy](#security-and-privacy) explain why it needs this.

**Update:**

```bash
git pull && ./install.sh
```

**Remove:**

```bash
./uninstall.sh
```

## How it works

```
                         ┌──────────── IOHID (buttons, report 0xFA) ─────────────┐
Siri Remote ──BLE──► bluetoothd ──► BTLEServer                                    ▼
                         │                       ◄── feature 0x98 = 1 ──  VoiceRemote.app  (your user)
                         │                           ("start the mic")          ▲
                         └── HCI trace ──► PacketLogger ──► voiceremote-capture ─┘ Unix socket, 0600
                                                            (root; forwards ONLY the remote's
                                                             ATT 0x0023 frames: audio + touch)
```

- **Buttons** arrive through IOHID as your normal user. VoiceRemote takes them exclusively, so macOS doesn't also act on them; for example, Play/Pause won't start Music.
- **Microphone.** Holding Siri only *arms* the remote's mic. VoiceRemote then sends feature report `0x98 = 1`, the same non-persistent command an Apple TV sends, and the remote streams 20 ms Speex wideband frames at 16 kHz.
- **Why a root daemon?** macOS hands the remote's audio and touch frames to Apple's own kernel drivers. No app API can read them, whether IOHID, CoreBluetooth, or even root IOHID. The only way in is the Bluetooth HCI trace, which Apple's PacketLogger can stream. `voiceremote-capture` runs PacketLogger and forwards only the remote's frames.
- **Speech.** Frames are decoded with the Speex 1.2.1 codec, which is bundled as source in `Sources/CSpeex/libspeex` (BSD licence). They're then transcribed with Apple's on-device `SpeechAnalyzer` / `SpeechTranscriber` (macOS 26).
- **Fallback.** If the capture daemon isn't running, dictation uses the Mac's microphone instead.

### Manual setup (what `install.sh` does)

1. Build and install the app:
   ```bash
   ./scripts/build.sh --install
   ```
   This signs with "VoiceRemote Local Signing" if that certificate exists (`./scripts/make-signing-cert.sh` creates it), and ad-hoc otherwise.
2. Optional remote mic and touchpad. With `PacketLogger.app` in `/Applications`:
   ```bash
   sudo ./scripts/setup-capture.sh
   ```
   The script header lists every change it makes. At the end it offers to restart Bluetooth, which is needed once.

## Default controls

| Remote | Tap | Hold |
|---|---|---|
| **Siri** | push-to-talk dictation into the focused app | |
| **Play/Pause** | Return (send the prompt) | toggle **mouse mode** |
| **Menu** | Escape (interrupt the agent) | Ctrl-C |
| **TV** | Cmd-Tab (previous app) | Shift-Tab (Claude Code mode switch) |
| **Volume +/−** | system volume (repeats while held) | |
| **Touchpad click** | centre: Return · edges: see below | |
| **Touchpad drag** | scrolls whatever is under the pointer, with momentum | |

**Edge clicks** (click the top/bottom/left/right of the touchpad):

| | Claude desktop | Elsewhere |
|---|---|---|
| Top / Bottom | previous / next session (Cmd-Shift-[ / ]) | arrow up / down |
| Left / Right | switch area: Chat & Cowork ↔ Code (via the Go menu) | arrow left / right |

The press that wakes a sleeping remote arrives before any touch data, so VoiceRemote ignores it instead of guessing an edge. Touch the pad first, then click.

**Mouse mode:** hold Play/Pause, or use the menu bar's Mouse Mode item. The touchpad then moves the pointer, clicking the pad is a left click (double-click and drag work), and dragging with two fingers scrolls. Siri dictation keeps working, so you can click into a field and talk. Hold Play/Pause again to leave.

In VS Code, TV is remapped: tap opens the Command Palette (Cmd-Shift-P), hold toggles the panel (Cmd-J).

A typical loop: **click the top/bottom edge** to pick a session → **hold Siri** and describe the change → **Play/Pause** to send → **drag** to read the output → **Menu** to interrupt.

## Dictation modes

Choose in Settings → General → Dictation:

| Mode | How it works | Microphone |
|---|---|---|
| **Hold** (default) | hold Siri while you speak, let go to insert | Siri Remote (or Mac) |
| **Tap** | tap once and speak; it ends when you pause, or tap again | Mac |
| **Toggle** | tap to start, tap again to stop | Mac |

The remote's firmware only streams its own microphone while Siri is physically held. That's why Tap and Toggle use the Mac's mic. Tap decides you've finished using Apple's on-device speech detector plus a loudness check against your own voice. It works best in a quiet room, because other voices nearby can keep it listening.

## Settings

Open the menu bar icon → **Settings…** (⌘,):

<p align="center"><img src="docs/settings.png" width="640" alt="VoiceRemote Settings window, General tab: connection status, dictation mode (Hold, Tap, Toggle), microphone, language, text insertion and sound options"></p>

- **General:** connection status, dictation mode, microphone, language, how text is inserted, sounds, overlay, button timing, launch at login.
- **Buttons:** tap / hold / double-tap actions for every button. Key combos can be typed or recorded with **Record**.
- **Touchpad:** scroll or swipe-gesture mode, speeds, momentum, mouse mode, and edge-click actions.
- **Apps:** per-app overrides. Add an app, then switch on just the buttons or gestures that should behave differently in it.
- **Vocabulary:** words the recogniser should favour, one per line.

## Moving settings to another Mac

In Settings, **Export…** saves everything (buttons, gestures, per-app overrides, vocabulary, dictation and touchpad options) to one readable JSON file. On the other Mac, **Import…** that file. VoiceRemote:

- rejects files that aren't VoiceRemote settings, or that are damaged, and says why;
- lists what will change and asks before replacing anything;
- backs up your current settings first, to `~/.config/voiceremote/config.backup-<date>.json` (it keeps the newest 10). To undo an import, import that backup.

If the imported language differs, macOS downloads that language's on-device speech model. The capture daemon setup (`sudo ./scripts/setup-capture.sh`) is per-Mac and isn't part of the settings file.

From the command line, these are useful for scripts or checking a file before importing:

```bash
VoiceRemote --export-settings <file>
```

```bash
VoiceRemote --check-import <file>
```

The binary is at `~/Applications/VoiceRemote.app/Contents/MacOS/VoiceRemote`. The second command validates the file and lists what it would change, without writing anything.

## Configuration file

Settings are stored in `~/.config/voiceremote/config.json`. The Settings window writes it, and the app reloads it automatically when you edit it by hand. Errors show in the menu and in Settings, and the previous settings stay active.

| Key | Default | |
|---|---|---|
| `audioSource` | `"auto"` | `auto` (remote mic when capture runs, else Mac), `remote`, `mac` |
| `dictationMode` | `"hold"` | `hold`, `tap` or `toggle` (see Dictation modes) |
| `tapSilenceSeconds` | `1.3` | pause that ends a `tap` dictation |
| `locale` | `"en-US"` | speech model language; a new locale downloads Apple's model for it |
| `vocabulary` | jargon list | words the recogniser should favour |
| `insert` | `"paste"` | `paste` (fast; clipboard restored afterwards) or `type` |
| `sounds`, `showOverlay` | `true` | start/stop sounds; the floating live-transcript pill |
| `exclusive` | `true` | keep the remote's buttons away from macOS |
| `holdSeconds`, `doubleTapSeconds` | `0.45`, `0.3` | timing |
| `buttons` | | `siri`, `playPause`, `menu`, `tv`, `volumeUp`, `volumeDown`, `click` |
| `gestures` | | `clickUp/Down/Left/Right` (edge clicks); `swipeUp/Down/Left/Right` when `touch.swipe` is `gestures` |
| `touch` | | `swipe`: `scroll` (default) or `gestures` · `scrollSpeed`, `naturalScrolling`, `momentum`, `mouseSpeed` |
| `apps` | | per-app overrides keyed by bundle id: `{ "buttons": {…}, "gestures": {…} }` |

**Actions**

```jsonc
"cmd+shift+p"                         // key combo; also "return", "escape", "up", "f5", "ctrl+c", …
"dictate"  /  "dictate+submit"        // push-to-talk, optionally pressing Return afterwards
{ "text": "run the tests", "submit": true }
{ "shell": "open -a 'Visual Studio Code'" }
{ "open": "https://github.com" }      // app name, bundle id, file path or URL
{ "media": "playpause" }              // playpause | next | previous | volumeup | volumedown | mute
{ "mouse": "toggle" }                 // touchpad mouse mode: toggle | on | off
{ "menu": "View > Toggle Sidebar" }   // press a menu item of the frontmost app
{ "menuCycle": "Go", "items": ["Chat and Cowork", "Code"], "direction": "next" }
                                      // select the item after the checked one (wraps; missing names are skipped)
["cmd+s", { "text": "saved" }]        // a sequence
```

**Button bindings.** A bare action means "on tap"; otherwise use an object:

```jsonc
"tv": { "tap": "cmd+tab", "hold": "shift+tab", "double": "cmd+w" },
"volumeUp": { "tap": "up", "repeat": true }   // fires on press and repeats while held
```

Only the **Siri** button can use the remote's own mic, because the remote streams only while Siri is held. `dictate` on any other button records from the Mac's mic.

**Per-app example** (bundle ids come from `osascript -e 'id of app "Cursor"'`):

```json
"apps": {
  "com.apple.Terminal": { "buttons": { "tv": { "tap": "cmd+t" } } },
  "com.todesktop.230313mzl4w4u92": { "buttons": { "playPause": "cmd+return" } }
}
```

## Rebuilding

`./install.sh` rebuilds and reinstalls. For quick iterations while developing:

```bash
./scripts/build.sh --install
```

Builds are signed with your "VoiceRemote Local Signing" certificate if it exists, so macOS keeps VoiceRemote's Accessibility permission across rebuilds. The installer offers to create it, or run `./scripts/make-signing-cert.sh` (or set `VOICEREMOTE_SIGN_IDENTITY`). Without a certificate the app is ad-hoc signed. In that case, after each rebuild, remove VoiceRemote (−) in System Settings → Privacy & Security → Accessibility and add it again.

If you change `Sources/voiceremote-capture`, re-run `sudo ./scripts/setup-capture.sh`. It's idempotent and keeps the original backup state.

Protocol self-checks: `swift run selftest`. Settings save/load check: `VoiceRemote --config-roundtrip ~/.config/voiceremote/config.json`.

The app icon is drawn in code by `scripts/make-icon.swift`, with no image assets. There are three colourways: `paper` (the one in use), `midnight` and `ember`. To regenerate `Resources/AppIcon.icns`:

```bash
swiftc -O scripts/make-icon.swift -o .build/make-icon && .build/make-icon paper --icns Resources/AppIcon.icns
```

## Uninstalling

```bash
./uninstall.sh
```

This removes the app and its login item. It then asks before each of the rest:

- the remote-microphone setup: daemon, Apple's PacketLoggerHelper (if setup installed it), the Bluetooth debug preferences (restored from backup) and the NVRAM flag, then a Bluetooth restart;
- your settings and log;
- the signing certificate.

To turn off only the remote-microphone capture:

```bash
sudo ./scripts/uninstall-capture.sh
```

## Security and privacy

- **While VoiceRemote is running, all Bluetooth traffic on this Mac flows through PacketLogger inside the root daemon**, including Bluetooth keyboards. The daemon forwards only ATT notifications on handle `0x0023` with the remote's frame lengths (2/13/20/82/101 bytes), over a socket only your user can open. It writes nothing to disk except counters in `/var/log/voiceremote-capture.log`. PacketLogger runs only while a client is connected (it stops 20 s after the app quits).
- The setup turns on Bluetooth HCI tracing and sets the `SkipBluetoothPacketLogAuthorization` NVRAM flag system-wide until you run the uninstall script.
- Audio and transcription never leave the Mac. `~/Library/Logs/VoiceRemote.log` records timings and lengths, not your words. The menu keeps only the last transcript, in memory.
- In `paste` mode your clipboard is replaced for about 0.6 s, then restored.

## Troubleshooting

- **Logs:** `~/Library/Logs/VoiceRemote.log` and `/var/log/voiceremote-capture.log`.
- **"No audio from the remote":** check that the capture log shows `packetlogger started`. If the system log shows `Bluetooth Profile Required`, restart bluetoothd. Use `/usr/bin/log`; `log` may be aliased in your shell.
  ```bash
  /usr/bin/log show --last 5m --predicate 'category BEGINSWITH "PacketLogger"'
  ```
- **Touch debugging:**
  ```bash
  open --env VOICEREMOTE_TOUCH_DEBUG=1 ~/Applications/VoiceRemote.app
  ```
  This logs finger positions. The pad spans roughly x 0–107 and y 0–101, with y pointing up.
- **Keys don't fire:** re-grant Accessibility (see Rebuilding).
- **A `menu`/`menuCycle` action does nothing:** list the menu exactly as Accessibility sees it, then use those titles.
  ```bash
  open -n --stdout /dev/stdout ~/Applications/VoiceRemote.app --args --dump-menu Go com.anthropic.claudefordesktop
  ```
  Every click logs its detected region and action to `~/Library/Logs/VoiceRemote.log`.
- **Touch tuning:** scrolling and mouse mode run the pad through a One Euro filter. A lift is detected from the pressure-0 frame, so momentum starts immediately. In mouse mode the pointer holds still while pressure ramps up for a click, and the click lands where the pointer was before the press began.
- **Diagnostics:** `tools/hidprobe.swift` dumps raw HID reports. `tools/micprobe.swift` sends the mic-start command when Siri is pressed. Compile either with `swiftc -O <file> -o <name>`.

## Protocol reference (A1513)

All of the remote's input arrives as notifications on ATT handle `0x0023`:

| Length | Byte 0 | Meaning |
|---|---|---|
| 2 | `00` | button bitmask in byte 1: TV `01`, Vol+ `02`, Vol− `04`, Play `08`, Siri `10`, Menu `20`, click `80` |
| 13 / 20 | finger count | touch; finger records at `[6:13]`, `[13:20]` |
| 82 | `10` | `[10][buttons][70-byte Speex WB frame][len u16][4 bytes][f32 stream time]` |

The mic is started by writing feature `98 01` to the keyhole (on macOS: `IOHIDDeviceSetReport` on the `0xFF00/0x0B` interface) and stopped with `98 00`.

## Credits

The protocol knowledge comes from [The1TrueJoe/siri-remote](https://github.com/The1TrueJoe/siri-remote) (A1513 Speex framing, the `0x98` stream start), [mmmmmmarcus/VibeRemote](https://github.com/mmmmmmarcus/VibeRemote) (firmware audio state machine, the PacketLogger capture approach), [Yanndroid/SiriRemote-Linux](https://github.com/Yanndroid/SiriRemote-Linux) and [a-funk/open-appleremote](https://github.com/a-funk/open-appleremote). This repo contains no code from those projects.
