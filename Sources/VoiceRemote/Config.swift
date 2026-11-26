import Foundation

/// Remote buttons, named as they appear in config.json.
enum ButtonName: String, CaseIterable {
    case menu, tv, siri, playPause, volumeUp, volumeDown, click

    var bit: UInt8 {
        switch self {
        case .tv: 0x01
        case .volumeUp: 0x02
        case .volumeDown: 0x04
        case .playPause: 0x08
        case .siri: 0x10
        case .menu: 0x20
        case .click: 0x80
        }
    }
}

/// What a button or gesture does. In JSON:
///   "cmd+shift+p"                      key combo (also "return", "escape", "up", "f5", ...)
///   "dictate" / "dictate+submit"       push-to-talk dictation (+ press Return afterwards)
///   {"text": "...", "submit": true}    type text
///   {"shell": "say hi"}                run a shell command
///   {"open": "Visual Studio Code"}     open an app, file or URL
///   {"media": "playpause"}             playpause | next | previous | volumeup | volumedown | mute
///   {"mouse": "toggle"}                touchpad mouse mode: toggle | on | off
///   {"menu": "Go > Code"}              press a menu item of the frontmost app
///   {"menuCycle": "Go", "items": ["Chat", "Chat and Cowork", "Cowork", "Code"], "direction": "next"}
///                                      select the item after the checked one (wraps around)
///   ["cmd+s", {"text": "done"}]        several actions in order
///   "none"
indirect enum Action: Codable, Equatable {
    case keys(String)
    case text(String, submit: Bool)
    case shell(String)
    case open(String)
    case media(String)
    case dictate(submit: Bool)
    case mouse(String)
    case menu([String])
    case menuCycle(menu: String, items: [String], forward: Bool)
    case sequence([Action])
    case none

    private enum Key: String, CodingKey { case keys, text, submit, shell, open, media, dictate, mouse, menu, menuCycle, items, direction }

    init(from decoder: Decoder) throws {
        if let s = try? decoder.singleValueContainer().decode(String.self) {
            switch s.lowercased().trimmingCharacters(in: .whitespaces) {
            case "dictate": self = .dictate(submit: false)
            case "dictate+submit", "dictate+return", "dictate+enter": self = .dictate(submit: true)
            case "none", "": self = .none
            default: self = .keys(s)
            }
            return
        }
        if let list = try? decoder.singleValueContainer().decode([Action].self) { self = .sequence(list); return }
        let c = try decoder.container(keyedBy: Key.self)
        let submit = try c.decodeIfPresent(Bool.self, forKey: .submit) ?? false
        if let v = try c.decodeIfPresent(String.self, forKey: .keys) { self = .keys(v) }
        else if let v = try c.decodeIfPresent(String.self, forKey: .text) { self = .text(v, submit: submit) }
        else if let v = try c.decodeIfPresent(String.self, forKey: .shell) { self = .shell(v) }
        else if let v = try c.decodeIfPresent(String.self, forKey: .open) { self = .open(v) }
        else if let v = try c.decodeIfPresent(String.self, forKey: .media) { self = .media(v) }
        else if c.contains(.dictate) { self = .dictate(submit: submit) }
        else if let v = try c.decodeIfPresent(String.self, forKey: .mouse) { self = .mouse(v) }
        else if let v = try c.decodeIfPresent(String.self, forKey: .menu) {
            self = .menu(v.split(separator: ">").map { $0.trimmingCharacters(in: .whitespaces) })
        }
        else if let v = try c.decodeIfPresent(String.self, forKey: .menuCycle) {
            let items = try c.decodeIfPresent([String].self, forKey: .items) ?? []
            let direction = try c.decodeIfPresent(String.self, forKey: .direction) ?? "next"
            self = .menuCycle(menu: v, items: items, forward: !["previous", "prev", "back"].contains(direction.lowercased()))
        }
        else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "Unknown action; expected keys, text, shell, open, media, dictate, mouse, menu or menuCycle"))
        }
    }

    func encode(to encoder: Encoder) throws {
        switch self {
        case .keys(let combo):
            // A bare string is the compact form, but "", "none" and "dictate…" mean other things when
            // read back, so those combos (e.g. one still being entered in Settings) use {"keys": …}.
            if Self.reservedStrings.contains(combo.lowercased().trimmingCharacters(in: .whitespaces)) {
                var c = encoder.container(keyedBy: Key.self)
                try c.encode(combo, forKey: .keys)
            } else {
                var c = encoder.singleValueContainer(); try c.encode(combo)
            }
        case .dictate(let submit): var c = encoder.singleValueContainer(); try c.encode(submit ? "dictate+submit" : "dictate")
        case .none: var c = encoder.singleValueContainer(); try c.encode("none")
        case .sequence(let list): var c = encoder.singleValueContainer(); try c.encode(list)
        case let .text(text, submit):
            var c = encoder.container(keyedBy: Key.self)
            try c.encode(text, forKey: .text)
            if submit { try c.encode(true, forKey: .submit) }
        case .shell(let v): var c = encoder.container(keyedBy: Key.self); try c.encode(v, forKey: .shell)
        case .open(let v): var c = encoder.container(keyedBy: Key.self); try c.encode(v, forKey: .open)
        case .media(let v): var c = encoder.container(keyedBy: Key.self); try c.encode(v, forKey: .media)
        case .mouse(let v): var c = encoder.container(keyedBy: Key.self); try c.encode(v, forKey: .mouse)
        case .menu(let path): var c = encoder.container(keyedBy: Key.self); try c.encode(path.joined(separator: " > "), forKey: .menu)
        case let .menuCycle(menu, items, forward):
            var c = encoder.container(keyedBy: Key.self)
            try c.encode(menu, forKey: .menuCycle)
            try c.encode(items, forKey: .items)
            try c.encode(forward ? "next" : "previous", forKey: .direction)
        }
    }

    /// Strings that decode as something other than a key combo.
    static let reservedStrings: Set<String> = ["", "none", "dictate", "dictate+submit", "dictate+return", "dictate+enter"]

    var isDictate: Bool { if case .dictate = self { return true } else { return false } }
}

/// A button's behaviour. A bare action means "on tap". In JSON:
///   {"tap": "return", "hold": "shift+tab", "double": "cmd+z", "repeat": false}
/// "repeat": true fires `tap` on press and keeps repeating it while held (like a keyboard key).
struct ButtonBinding: Codable, Equatable {
    var tap: Action?
    var hold: Action?
    var double: Action?
    var `repeat`: Bool = false

    private enum Key: String, CodingKey { case tap, hold, double, `repeat` }

    init(tap: Action? = nil, hold: Action? = nil, double: Action? = nil, repeat r: Bool = false) {
        self.tap = tap; self.hold = hold; self.double = double; self.repeat = r
    }

    init(from decoder: Decoder) throws {
        if let c = try? decoder.container(keyedBy: Key.self),
           c.contains(.tap) || c.contains(.hold) || c.contains(.double) || c.contains(.repeat) {
            tap = try c.decodeIfPresent(Action.self, forKey: .tap)
            hold = try c.decodeIfPresent(Action.self, forKey: .hold)
            double = try c.decodeIfPresent(Action.self, forKey: .double)
            self.repeat = try c.decodeIfPresent(Bool.self, forKey: .repeat) ?? false
        } else {
            tap = try Action(from: decoder)
        }
    }

    func encode(to encoder: Encoder) throws {
        if hold == nil, double == nil, !self.repeat, let tap {   // plain tap: write the bare action
            try tap.encode(to: encoder)
            return
        }
        var c = encoder.container(keyedBy: Key.self)
        try c.encodeIfPresent(tap, forKey: .tap)
        try c.encodeIfPresent(hold, forKey: .hold)
        try c.encodeIfPresent(double, forKey: .double)
        if self.repeat { try c.encode(true, forKey: .repeat) }
    }

    /// The dictation action, if this button dictates (see Config.dictationMode for how).
    var dictation: Action? {
        if let tap, tap.isDictate { return tap }
        if tap == nil, let hold, hold.isDictate { return hold }
        return nil
    }
}

/// Touchpad behaviour.
struct TouchSettings: Codable, Equatable {
    /// "scroll": dragging a finger scrolls whatever is under the pointer (with momentum).
    /// "gestures": quick swipes trigger the swipeUp/Down/Left/Right actions instead.
    var swipe = "scroll"
    var scrollSpeed = 1.0
    /// Content follows your finger, like a Mac trackpad with natural scrolling.
    var naturalScrolling = true
    var momentum = true
    /// Pointer speed in mouse mode.
    var mouseSpeed = 1.0

    private enum Key: String, CodingKey { case swipe, scrollSpeed, naturalScrolling, momentum, mouseSpeed }
    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        swipe = try c.decodeIfPresent(String.self, forKey: .swipe) ?? swipe
        scrollSpeed = try c.decodeIfPresent(Double.self, forKey: .scrollSpeed) ?? scrollSpeed
        naturalScrolling = try c.decodeIfPresent(Bool.self, forKey: .naturalScrolling) ?? naturalScrolling
        momentum = try c.decodeIfPresent(Bool.self, forKey: .momentum) ?? momentum
        mouseSpeed = try c.decodeIfPresent(Double.self, forKey: .mouseSpeed) ?? mouseSpeed
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(swipe, forKey: .swipe)
        try c.encode(scrollSpeed, forKey: .scrollSpeed)
        try c.encode(naturalScrolling, forKey: .naturalScrolling)
        try c.encode(momentum, forKey: .momentum)
        try c.encode(mouseSpeed, forKey: .mouseSpeed)
    }
}

struct Profile: Codable, Equatable {
    var buttons: [String: ButtonBinding]?
    var gestures: [String: Action]?
}

struct Config: Codable, Equatable {
    /// "auto" uses the remote's mic when the capture daemon is running, otherwise the Mac's mic.
    var audioSource = "auto"
    /// How a dictation button behaves:
    ///   "hold"   hold while speaking (the only mode that can use the Siri Remote's own mic)
    ///   "tap"    tap once; stops by itself when you pause (Mac mic)
    ///   "toggle" tap to start, tap again to stop (Mac mic)
    var dictationMode = "hold"
    /// Pause length that ends a "tap" dictation.
    var tapSilenceSeconds = 1.3
    var locale = "en-US"
    /// Words the recogniser should favour (product names, jargon).
    var vocabulary: [String] = []
    /// "paste" (fast, works everywhere) or "type" (keystrokes; leaves the clipboard alone).
    var insert = "paste"
    var sounds = true
    var showOverlay = true
    /// Take the remote's buttons away from macOS so they only do what this file says.
    var exclusive = true
    var holdSeconds = 0.45
    var doubleTapSeconds = 0.3
    var buttons: [String: ButtonBinding] = [:]
    var gestures: [String: Action] = [:]
    var touch = TouchSettings()
    /// Per-app overrides, keyed by bundle id (e.g. "com.microsoft.VSCode").
    var apps: [String: Profile] = [:]

    private enum Key: String, CodingKey {
        case audioSource, dictationMode, tapSilenceSeconds, locale, vocabulary, insert, sounds, showOverlay, exclusive,
             holdSeconds, doubleTapSeconds, buttons, gestures, touch, apps
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        audioSource = try c.decodeIfPresent(String.self, forKey: .audioSource) ?? audioSource
        dictationMode = try c.decodeIfPresent(String.self, forKey: .dictationMode) ?? dictationMode
        tapSilenceSeconds = try c.decodeIfPresent(Double.self, forKey: .tapSilenceSeconds) ?? tapSilenceSeconds
        locale = try c.decodeIfPresent(String.self, forKey: .locale) ?? locale
        vocabulary = try c.decodeIfPresent([String].self, forKey: .vocabulary) ?? vocabulary
        insert = try c.decodeIfPresent(String.self, forKey: .insert) ?? insert
        sounds = try c.decodeIfPresent(Bool.self, forKey: .sounds) ?? sounds
        showOverlay = try c.decodeIfPresent(Bool.self, forKey: .showOverlay) ?? showOverlay
        exclusive = try c.decodeIfPresent(Bool.self, forKey: .exclusive) ?? exclusive
        holdSeconds = try c.decodeIfPresent(Double.self, forKey: .holdSeconds) ?? holdSeconds
        doubleTapSeconds = try c.decodeIfPresent(Double.self, forKey: .doubleTapSeconds) ?? doubleTapSeconds
        buttons = try c.decodeIfPresent([String: ButtonBinding].self, forKey: .buttons) ?? buttons
        gestures = try c.decodeIfPresent([String: Action].self, forKey: .gestures) ?? gestures
        touch = try c.decodeIfPresent(TouchSettings.self, forKey: .touch) ?? touch
        apps = try c.decodeIfPresent([String: Profile].self, forKey: .apps) ?? apps
        for name in buttons.keys where ButtonName(rawValue: name) == nil {
            Log.info("config: unknown button \"\(name)\" (valid: \(ButtonName.allCases.map(\.rawValue).joined(separator: ", ")))")
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(audioSource, forKey: .audioSource)
        try c.encode(dictationMode, forKey: .dictationMode)
        try c.encode(tapSilenceSeconds, forKey: .tapSilenceSeconds)
        try c.encode(locale, forKey: .locale)
        try c.encode(vocabulary, forKey: .vocabulary)
        try c.encode(insert, forKey: .insert)
        try c.encode(sounds, forKey: .sounds)
        try c.encode(showOverlay, forKey: .showOverlay)
        try c.encode(exclusive, forKey: .exclusive)
        try c.encode(holdSeconds, forKey: .holdSeconds)
        try c.encode(doubleTapSeconds, forKey: .doubleTapSeconds)
        try c.encode(buttons, forKey: .buttons)
        try c.encode(gestures, forKey: .gestures)
        try c.encode(touch, forKey: .touch)
        try c.encode(apps, forKey: .apps)
    }

    func binding(for button: ButtonName, app: String?) -> ButtonBinding? {
        if let app, let b = apps[app]?.buttons?[button.rawValue] { return b }
        return buttons[button.rawValue]
    }

    func gesture(_ name: String, app: String?) -> Action? {
        if let app, let g = apps[app]?.gestures?[name] { return g }
        return gestures[name]
    }

    static let defaultJSON = """
    {
      "audioSource": "auto",
      "dictationMode": "hold",
      "tapSilenceSeconds": 1.3,
      "locale": "en-US",
      "vocabulary": ["Claude", "Claude Code", "TypeScript", "JavaScript", "Python", "Swift", "React",
                     "Next.js", "Tailwind", "async", "await", "API", "JSON", "README", "repo", "PR", "refactor"],
      "insert": "paste",
      "sounds": true,
      "showOverlay": true,
      "exclusive": true,
      "holdSeconds": 0.45,
      "doubleTapSeconds": 0.3,

      "buttons": {
        "siri":       "dictate",
        "playPause":  { "tap": "return", "hold": { "mouse": "toggle" } },
        "menu":       { "tap": "escape", "hold": "ctrl+c" },
        "tv":         { "tap": "cmd+tab", "hold": "shift+tab" },
        "volumeUp":   { "tap": { "media": "volumeup" }, "repeat": true },
        "volumeDown": { "tap": { "media": "volumedown" }, "repeat": true },
        "click":      "return"
      },

      "gestures": {
        "swipeUp": "up",
        "swipeDown": "down",
        "swipeLeft": "left",
        "swipeRight": "right",
        "clickUp": "up",
        "clickDown": "down",
        "clickLeft": "left",
        "clickRight": "right"
      },

      "touch": {
        "swipe": "scroll",
        "scrollSpeed": 1.0,
        "naturalScrolling": true,
        "momentum": true,
        "mouseSpeed": 1.0
      },

      "apps": {
        "com.anthropic.claudefordesktop": {
          "gestures": {
            "clickUp": "cmd+shift+[",
            "clickDown": "cmd+shift+]",
            "clickLeft": { "menuCycle": "Go", "items": ["Chat", "Chat and Cowork", "Cowork", "Code"], "direction": "previous" },
            "clickRight": { "menuCycle": "Go", "items": ["Chat", "Chat and Cowork", "Cowork", "Code"], "direction": "next" }
          }
        },
        "com.microsoft.VSCode": {
          "buttons": { "tv": { "tap": "cmd+shift+p", "hold": "cmd+j" } }
        }
      }
    }
    """
}

/// Loads ~/.config/voiceremote/config.json, creating it with defaults, and reloads it when it changes.
final class ConfigStore {
    static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/voiceremote/config.json")
    private(set) var config = Config()
    private(set) var lastError: String?
    var onChange: ((Config) -> Void)?
    private var modified: Date?
    private var timer: Timer?

    /// True when this launch created config.json, i.e. VoiceRemote's first run on this Mac.
    private(set) var isFirstRun = false

    init() {
        let dir = Self.url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: Self.url.path) {
            try? Config.defaultJSON.write(to: Self.url, atomically: true, encoding: .utf8)
            isFirstRun = true
        }
        load()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.reloadIfChanged() }
    }

    static var defaults: Config { (try? JSONDecoder().decode(Config.self, from: Data(Config.defaultJSON.utf8))) ?? Config() }

    /// The JSON written for a config (config.json and settings exports share it).
    static func encode(_ config: Config) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(config)
    }

    /// Copies config.json to config.backup-<date>.json next to it (keeping the newest 10). Returns the copy.
    @discardableResult
    static func backupCurrent() -> URL? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return nil }
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        let dir = url.deletingLastPathComponent()
        let backup = dir.appendingPathComponent("config.backup-\(stamp.string(from: Date())).json")
        try? fm.removeItem(at: backup)
        guard (try? fm.copyItem(at: url, to: backup)) != nil else { return nil }
        let old = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasPrefix("config.backup-") && $0.hasSuffix(".json") }.sorted().dropLast(10)
        for name in old { try? fm.removeItem(at: dir.appendingPathComponent(name)) }
        return backup
    }

    /// Writes the config (used by the Settings window) and applies it immediately.
    func save(_ new: Config) {
        do {
            let data = try Self.encode(new)
            try data.write(to: Self.url, options: .atomic)
        } catch {
            Log.info("config save failed: \(error)")
            return
        }
        load()
    }

    func load() {
        modified = (try? FileManager.default.attributesOfItem(atPath: Self.url.path))?[.modificationDate] as? Date
        do {
            let data = try Data(contentsOf: Self.url)
            config = try JSONDecoder().decode(Config.self, from: data)
            lastError = nil
            Log.info("config loaded from \(Self.url.path)")
        } catch {
            lastError = "\(error)"
            Log.info("config error (keeping previous settings): \(error)")
        }
        onChange?(config)
    }

    private func reloadIfChanged() {
        let m = (try? FileManager.default.attributesOfItem(atPath: Self.url.path))?[.modificationDate] as? Date
        if m != modified { load() }
    }
}
