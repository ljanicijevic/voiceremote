import AppKit
import Carbon.HIToolbox
import Foundation

/// Synthesises keystrokes, media keys and text insertion. Needs Accessibility permission.
enum KeySender {
    static let keyCodes: [String: CGKeyCode] = {
        var m: [String: CGKeyCode] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
            "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
            "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34,
            "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46,
            ".": 47, "`": 50,
            "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51, "escape": 53, "esc": 53,
            "forwarddelete": 117, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
            "left": 123, "right": 124, "down": 125, "up": 126,
        ]
        let f: [CGKeyCode] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111]
        for (i, code) in f.enumerated() { m["f\(i + 1)"] = code }
        return m
    }()

    private static let modifiers: [String: CGEventFlags] = [
        "cmd": .maskCommand, "command": .maskCommand, "shift": .maskShift,
        "ctrl": .maskControl, "control": .maskControl,
        "alt": .maskAlternate, "opt": .maskAlternate, "option": .maskAlternate, "fn": .maskSecondaryFn,
    ]

    /// The combo string for a key event (used by the Settings key recorder), e.g. "cmd+shift+p".
    static func comboString(for event: NSEvent) -> String? {
        let preferred = ["return", "delete", "escape", "tab", "space", "left", "right", "up", "down",
                         "home", "end", "pageup", "pagedown", "forwarddelete"]
        var names: [CGKeyCode: String] = [:]
        for (name, code) in keyCodes where names[code] == nil || preferred.contains(name) { names[code] = name }
        guard let key = names[CGKeyCode(event.keyCode)] else { return nil }
        var parts: [String] = []
        let flags = event.modifierFlags
        if flags.contains(.command) { parts.append("cmd") }
        if flags.contains(.control) { parts.append("ctrl") }
        if flags.contains(.option) { parts.append("alt") }
        if flags.contains(.shift) { parts.append("shift") }
        return (parts + [key]).joined(separator: "+")
    }

    /// "cmd+shift+p", "return", "ctrl+c", "f5" ...
    @discardableResult
    static func press(_ combo: String) -> Bool {
        var flags: CGEventFlags = []
        var key: CGKeyCode?
        let parts = combo.lowercased().split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        for (i, raw) in parts.enumerated() {
            let p = raw.isEmpty && i == parts.count - 1 ? "=" : raw.trimmingCharacters(in: .whitespaces)
            if let m = modifiers[p] { flags.insert(m) }
            else if let k = keyCodes[p] { key = k }
            else { Log.info("unknown key \"\(p)\" in \"\(combo)\""); return false }
        }
        guard let key else { Log.info("no key in \"\(combo)\""); return false }
        let src = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: down)
            e?.flags = flags
            e?.post(tap: .cghidEventTap)
        }
        return true
    }

    /// Media keys: playpause, next, previous, volumeup, volumedown, mute.
    static func media(_ name: String) {
        let codes: [String: Int] = ["volumeup": 0, "volumedown": 1, "mute": 7, "playpause": 16, "play": 16, "next": 17, "previous": 18, "prev": 18]
        guard let code = codes[name.lowercased()] else { Log.info("unknown media key \(name)"); return }
        for down in [true, false] {
            let state = down ? 0xA : 0xB
            NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8)),
                               timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
                               data1: (code << 16) | (state << 8), data2: -1)?.cgEvent?.post(tap: .cghidEventTap)
        }
    }

    /// Insert text into the focused field, by pasting (default) or typing.
    static func insert(_ text: String, method: String) {
        guard !text.isEmpty else { return }
        if method == "type" { type(text); return }
        let pb = NSPasteboard.general
        let saved: [[NSPasteboard.PasteboardType: Data]] = (pb.pasteboardItems ?? []).map { item in
            var d: [NSPasteboard.PasteboardType: Data] = [:]
            for t in item.types { if let v = item.data(forType: t) { d[t] = v } }
            return d
        }
        pb.clearContents()
        pb.setString(text, forType: .string)
        let changeCount = pb.changeCount
        press("cmd+v")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            guard pb.changeCount == changeCount else { return }   // something else used the clipboard meanwhile
            pb.clearContents()
            let items = saved.map { d -> NSPasteboardItem in
                let item = NSPasteboardItem()
                for (t, v) in d { item.setData(v, forType: t) }
                return item
            }
            if !items.isEmpty { pb.writeObjects(items) }
        }
    }

    static func type(_ text: String) {
        let src = CGEventSource(stateID: .hidSystemState)
        let units = Array(text.utf16)
        var i = 0
        while i < units.count {
            let chunk = Array(units[i..<min(i + 16, units.count)])
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down)
                chunk.withUnsafeBufferPointer { e?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: $0.baseAddress) }
                e?.post(tap: .cghidEventTap)
            }
            i += 16
            usleep(2000)
        }
    }
}

/// Runs configured actions. Dictation is handled by the caller (it needs press/release).
enum ActionRunner {
    static func run(_ action: Action, insertMethod: String) {
        switch action {
        case .keys(let combo): KeySender.press(combo)
        case .text(let text, let submit):
            KeySender.insert(text, method: insertMethod)
            if submit { DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { KeySender.press("return") } }
        case .shell(let command):
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/zsh")
            p.arguments = ["-lc", command]
            p.terminationHandler = { Log.info("shell \"\(command)\" exited \($0.terminationStatus)") }
            do { try p.run() } catch { Log.info("shell failed: \(error)") }
        case .open(let target): open(target)
        case .media(let key): KeySender.media(key)
        case .sequence(let list):
            for (i, a) in list.enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05 * Double(i)) { run(a, insertMethod: insertMethod) }
            }
        case .menu(let path): AppMenu.press(path)
        case let .menuCycle(menu, items, forward): AppMenu.cycle(menu: menu, items: items, forward: forward)
        case .dictate, .mouse, .none: break   // handled by the app (they need press/release or touch state)
        }
    }

    private static func open(_ target: String) {
        let ws = NSWorkspace.shared
        if target.contains("://"), let url = URL(string: target) { ws.open(url); return }
        let path = (target as NSString).expandingTildeInPath
        if FileManager.default.fileExists(atPath: path) { ws.open(URL(fileURLWithPath: path)); return }
        if let url = ws.urlForApplication(withBundleIdentifier: target) {
            ws.openApplication(at: url, configuration: .init()); return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-a", target]
        try? p.run()
    }
}

/// Synthetic pointer and scroll events (mouse mode and touchpad scrolling). Needs Accessibility.
enum Pointer {
    static var location: CGPoint { CGEvent(source: nil)?.location ?? .zero }

    /// Union of all displays in global (top-left origin) coordinates.
    private static var desktop: CGRect {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        return ids.map(CGDisplayBounds).reduce(CGRect.null) { $0.union($1) }
    }

    /// Moves the pointer to `target` (clamped to the screens) and returns where it went.
    @discardableResult
    static func move(to target: CGPoint, dragging: Bool) -> CGPoint {
        let d = desktop
        let p = CGPoint(x: min(max(target.x, d.minX), d.maxX - 1), y: min(max(target.y, d.minY), d.maxY - 1))
        CGEvent(mouseEventSource: nil, mouseType: dragging ? .leftMouseDragged : .mouseMoved,
                mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        return p
    }

    static func button(down: Bool, clickCount: Int) {
        let e = CGEvent(mouseEventSource: nil, mouseType: down ? .leftMouseDown : .leftMouseUp,
                        mouseCursorPosition: location, mouseButton: .left)
        e?.setIntegerValueField(.mouseEventClickState, value: Int64(clickCount))
        e?.post(tap: .cghidEventTap)
    }

    /// Pixel scroll. Positive `vertical` moves content down (shows what's above), like a wheel rolled up.
    static func scroll(vertical: Double, horizontal: Double) {
        let v = Int32(vertical.rounded()), h = Int32(horizontal.rounded())
        guard v != 0 || h != 0 else { return }
        CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: v, wheel2: h, wheel3: 0)?
            .post(tap: .cghidEventTap)
    }
}

/// Presses items in an app's menu bar through Accessibility (no visible menu).
enum AppMenu {
    private static func attribute(_ e: AXUIElement, _ name: String) -> (AnyObject?, AXError) {
        var value: AnyObject?
        let err = AXUIElementCopyAttributeValue(e, name as CFString, &value)
        return (err == .success ? value : nil, err)
    }
    private static func children(_ e: AXUIElement) -> [AXUIElement] { attribute(e, kAXChildrenAttribute).0 as? [AXUIElement] ?? [] }
    private static func title(_ e: AXUIElement) -> String { attribute(e, kAXTitleAttribute).0 as? String ?? "" }
    private static func mark(_ e: AXUIElement) -> String { attribute(e, kAXMenuItemMarkCharAttribute).0 as? String ?? "" }
    private static func enabled(_ e: AXUIElement) -> Bool { attribute(e, kAXEnabledAttribute).0 as? Bool ?? true }

    /// Items of a top-level menu ("Go") of an app (the frontmost one by default).
    private static func items(of menuTitle: String, app: NSRunningApplication? = NSWorkspace.shared.frontmostApplication) -> [AXUIElement]? {
        guard let app else { Log.info("menu: no frontmost app"); return nil }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        let (bar, err) = attribute(axApp, kAXMenuBarAttribute)
        guard let bar else {
            Log.info("menu: can't read \(app.localizedName ?? "app")'s menu bar (AXError \(err.rawValue), trusted: \(AXIsProcessTrusted()))")
            return nil
        }
        let barItems = children(bar as! AXUIElement)
        guard let barItem = barItems.first(where: { title($0).caseInsensitiveCompare(menuTitle) == .orderedSame }),
              let menu = children(barItem).first else {
            Log.info("menu \"\(menuTitle)\" not found in \(app.localizedName ?? "app"); menus: \(barItems.map(title))")
            return nil
        }
        return children(menu)
    }

    @discardableResult
    static func press(_ path: [String]) -> Bool {
        guard let top = path.first, var level = items(of: top) else { return false }
        for (i, name) in path.dropFirst().enumerated() {
            guard let item = level.first(where: { title($0).caseInsensitiveCompare(name) == .orderedSame }) else {
                Log.info("menu item \"\(name)\" not found; available: \(level.map(title).filter { !$0.isEmpty })")
                return false
            }
            if i == path.count - 2 {
                let err = AXUIElementPerformAction(item, kAXPressAction as CFString)
                Log.info("menu press \(path.joined(separator: " > ")): AXError \(err.rawValue)")
                return err == .success
            }
            level = children(item).first.map(children) ?? []
        }
        return false
    }

    /// Select the item after (or before) whichever of `names` currently has a checkmark.
    @discardableResult
    static func cycle(menu: String, items names: [String], forward: Bool) -> Bool {
        guard let all = items(of: menu) else { return false }
        let present = names.compactMap { name in all.first { title($0).caseInsensitiveCompare(name) == .orderedSame } }
            .filter(enabled)
        guard !present.isEmpty else {
            Log.info("menu cycle: none of \(names) in \"\(menu)\"; available: \(all.map(title).filter { !$0.isEmpty })")
            return false
        }
        let checked = present.firstIndex { !mark($0).isEmpty }
        let next = checked.map { (($0 + (forward ? 1 : -1)) % present.count + present.count) % present.count } ?? 0
        let err = AXUIElementPerformAction(present[next], kAXPressAction as CFString)
        Log.info("menu cycle \(menu): \(present.map(title)) checked=\(checked.map { present.map(title)[$0] } ?? "none") -> \(title(present[next])) AXError \(err.rawValue)")
        return err == .success
    }

    /// Debug listing: `VoiceRemote --dump-menu Go com.anthropic.claudefordesktop`.
    static func dump(menu: String, bundleID: String) -> String {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return "\(bundleID) is not running" }
        guard let list = items(of: menu, app: app) else { return "could not read menu \(menu) (trusted: \(AXIsProcessTrusted()))" }
        return list.map { e in
            let t = title(e)
            return t.isEmpty ? "  ----" : "  [\(mark(e).isEmpty ? " " : mark(e))] \(t)\(enabled(e) ? "" : " (disabled)")"
        }.joined(separator: "\n")
    }
}
