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
indirect enum Action: Decodable, Equatable {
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
                debugDescription: "Unknown action; expected keys/text/shell/open/media/dictate"))
        }
    }

    var isDictate: Bool { if case .dictate = self { return true } else { return false } }
}

/// A button's behaviour. A bare action means "on tap". In JSON:
///   {"tap": "return", "hold": "shift+tab", "double": "cmd+z", "repeat": false}
/// "repeat": true fires `tap` on press and keeps repeating it while held (like a keyboard key).
struct Binding: Decodable, Equatable {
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

    /// Push-to-talk: dictation starts on press and ends on release.
    var dictation: Action? {
        if let tap, tap.isDictate { return tap }
        if tap == nil, let hold, hold.isDictate { return hold }
        return nil
    }
}

/// Touchpad behaviour.
struct TouchSettings: Decodable {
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
}

struct Profile: Decodable {
    var buttons: [String: Binding]?
    var gestures: [String: Action]?
}

struct Config: Decodable {
    /// "auto" uses the remote's mic when the capture daemon is running, otherwise the Mac's mic.
    var audioSource = "auto"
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
    var buttons: [String: Binding] = [:]
    var gestures: [String: Action] = [:]
    var touch = TouchSettings()
    /// Per-app overrides, keyed by bundle id (e.g. "com.microsoft.VSCode").
    var apps: [String: Profile] = [:]

    private enum Key: String, CodingKey {
        case audioSource, locale, vocabulary, insert, sounds, showOverlay, exclusive, holdSeconds, doubleTapSeconds, buttons, gestures, touch, apps
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        audioSource = try c.decodeIfPresent(String.self, forKey: .audioSource) ?? audioSource
        locale = try c.decodeIfPresent(String.self, forKey: .locale) ?? locale
        vocabulary = try c.decodeIfPresent([String].self, forKey: .vocabulary) ?? vocabulary
        insert = try c.decodeIfPresent(String.self, forKey: .insert) ?? insert
        sounds = try c.decodeIfPresent(Bool.self, forKey: .sounds) ?? sounds
        showOverlay = try c.decodeIfPresent(Bool.self, forKey: .showOverlay) ?? showOverlay
        exclusive = try c.decodeIfPresent(Bool.self, forKey: .exclusive) ?? exclusive
        holdSeconds = try c.decodeIfPresent(Double.self, forKey: .holdSeconds) ?? holdSeconds
        doubleTapSeconds = try c.decodeIfPresent(Double.self, forKey: .doubleTapSeconds) ?? doubleTapSeconds
        buttons = try c.decodeIfPresent([String: Binding].self, forKey: .buttons) ?? buttons
        gestures = try c.decodeIfPresent([String: Action].self, forKey: .gestures) ?? gestures
        touch = try c.decodeIfPresent(TouchSettings.self, forKey: .touch) ?? touch
        apps = try c.decodeIfPresent([String: Profile].self, forKey: .apps) ?? apps
        for name in buttons.keys where ButtonName(rawValue: name) == nil {
            Log.info("config: unknown button \"\(name)\" (valid: \(ButtonName.allCases.map(\.rawValue).joined(separator: ", ")))")
        }
    }

    func binding(for button: ButtonName, app: String?) -> Binding? {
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

    init() {
        let dir = Self.url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: Self.url.path) {
            try? Config.defaultJSON.write(to: Self.url, atomically: true, encoding: .utf8)
        }
        load()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.reloadIfChanged() }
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
