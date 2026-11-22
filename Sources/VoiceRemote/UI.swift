import AppKit
import ServiceManagement

/// Menu bar icon + menu.
final class StatusUI: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    var remoteConnected = false { didSet { refreshIcon() } }
    var captureConnected = false
    var buttonsExclusive = false
    var accessibilityOK = false { didSet { refreshIcon() } }
    var speechStatus = "checking…"
    var configError: String?
    var paused = false { didSet { refreshIcon() } }
    var phase: Dictation.Phase = .idle { didSet { refreshIcon() } }
    var mouseMode = false { didSet { refreshIcon() } }
    var lastTranscript: String?

    var onPause: (Bool) -> Void = { _ in }
    var onReloadConfig: () -> Void = {}
    var onToggleMouse: () -> Void = {}

    override init() {
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        refreshIcon()
    }

    private func refreshIcon() {
        let symbol: String
        switch phase {
        case .listening: symbol = "mic.fill"
        case .finishing: symbol = "ellipsis.circle"
        case .idle:
            if paused { symbol = "pause.circle" }
            else if mouseMode { symbol = "cursorarrow.motionlines" }
            else { symbol = remoteConnected ? "appletvremote.gen1.fill" : "appletvremote.gen1" }
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "VoiceRemote")
            ?? NSImage(systemSymbolName: "av.remote", accessibilityDescription: "VoiceRemote")
        image?.isTemplate = phase != .listening
        item.button?.image = image
        item.button?.contentTintColor = phase == .listening ? .systemRed : nil
        item.button?.appearsDisabled = !remoteConnected && phase == .idle
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func info(_ title: String) { let i = NSMenuItem(title: title, action: nil, keyEquivalent: ""); i.isEnabled = false; menu.addItem(i) }
        func action(_ title: String, _ sel: Selector, key: String = "") -> NSMenuItem {
            let i = NSMenuItem(title: title, action: sel, keyEquivalent: key); i.target = self; menu.addItem(i); return i
        }
        info("Remote: " + (remoteConnected ? "connected" + (buttonsExclusive ? " (buttons exclusive)" : "") : "not connected"))
        info("Microphone: " + (captureConnected ? "Siri Remote (capture running)" : "Mac (remote capture not running)"))
        info("Speech model: \(speechStatus)")
        if !accessibilityOK { _ = action("⚠︎ Grant Accessibility access…", #selector(openAccessibility)) }
        if let configError { info("⚠︎ Config error: \(configError.prefix(60))…") }
        menu.addItem(.separator())
        if let t = lastTranscript {
            let shown = t.count > 50 ? String(t.prefix(50)) + "…" : t
            let i = action("Copy last: “\(shown)”", #selector(copyLast)); i.toolTip = t
            menu.addItem(.separator())
        }
        let p = action(paused ? "Resume Remote" : "Pause Remote", #selector(togglePause)); p.state = paused ? .on : .off
        let m = action("Mouse Mode", #selector(toggleMouse)); m.state = mouseMode ? .on : .off; m.isEnabled = captureConnected
        _ = action("Edit Config…", #selector(editConfig), key: ",")
        _ = action("Reload Config", #selector(reloadConfig))
        _ = action("Open Log", #selector(openLog))
        let login = action("Launch at Login", #selector(toggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(.separator())
        _ = action("Quit VoiceRemote", #selector(quit), key: "q")
    }

    @objc private func copyLast() {
        guard let t = lastTranscript else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(t, forType: .string)
    }
    @objc private func togglePause() { paused.toggle(); onPause(paused) }
    @objc private func toggleMouse() { onToggleMouse() }
    @objc private func editConfig() { NSWorkspace.shared.open(ConfigStore.url) }
    @objc private func reloadConfig() { onReloadConfig() }
    @objc private func openLog() { NSWorkspace.shared.open(Log.url) }
    @objc private func openAccessibility() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() }
        } catch { Log.info("launch at login: \(error)") }
    }
    @objc private func quit() { NSApp.terminate(nil) }
}

/// Floating panel that shows what you're saying. It grows to fit up to `maxLines`, then keeps
/// the most recent words in view. Finalized words are solid; words still being recognised are grey.
/// It never takes focus, so text still goes to the app you're dictating into.
final class Overlay {
    private let panel: NSPanel
    private let label = NSTextField(wrappingLabelWithString: "")
    private let icon = NSImageView()
    private var hideWork: DispatchWorkItem?
    private let width: CGFloat = 640
    private let maxLines = 6
    private let font = NSFont.systemFont(ofSize: 15, weight: .medium)
    private var textWidth: CGFloat { width - 66 }

    init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: 56),
                        styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        let bg = NSVisualEffectView(frame: panel.contentView!.bounds)
        bg.material = .hudWindow
        bg.blendingMode = .behindWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 16
        bg.autoresizingMask = [.width, .height]
        panel.contentView?.addSubview(bg)

        bg.addSubview(icon)
        label.font = font
        label.isSelectable = false
        label.maximumNumberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        bg.addSubview(label)
    }

    func show(_ text: String, symbol: String = "mic.fill", tint: NSColor = .systemRed) {
        show(finalized: text, volatile: "", symbol: symbol, tint: tint)
    }

    func show(finalized: String, volatile: String, symbol: String = "mic.fill", tint: NSColor = .systemRed) {
        hideWork?.cancel()
        let text = fitted(finalized: finalized, volatile: volatile)
        label.attributedStringValue = text
        let textHeight = ceil(measure(text))
        let height = max(56, textHeight + 24)
        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            panel.setFrame(NSRect(x: f.midX - width / 2, y: f.minY + 90, width: width, height: height), display: false)
        }
        label.frame = NSRect(x: 50, y: (height - textHeight) / 2, width: textWidth, height: textHeight)
        icon.frame = NSRect(x: 16, y: height - 40, width: 24, height: 24)
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = tint
        panel.orderFrontRegardless()
    }

    func hide(after delay: TimeInterval = 0) {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.panel.orderOut(nil) }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func styled(_ finalized: String, _ volatile: String, ellipsis: Bool) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let solid: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
        let grey: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
        if ellipsis { out.append(NSAttributedString(string: "… ", attributes: grey)) }
        out.append(NSAttributedString(string: finalized, attributes: solid))
        out.append(NSAttributedString(string: volatile, attributes: grey))
        return out
    }

    private func measure(_ text: NSAttributedString) -> CGFloat {
        label.attributedStringValue = text
        return label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: textWidth, height: .greatestFiniteMagnitude)).height ?? 20
    }

    /// The whole text if it fits in `maxLines`, otherwise the shortest word-aligned tail that does.
    private func fitted(finalized: String, volatile: String) -> NSAttributedString {
        let full = styled(finalized, volatile, ellipsis: false)
        let lineHeight = ceil(font.ascender - font.descender + font.leading)
        let maxHeight = lineHeight * CGFloat(maxLines) + 6
        if measure(full) <= maxHeight { return full }

        let chars = Array(finalized + volatile)
        let split = finalized.count
        var starts: [Int] = []
        for i in 1..<chars.count where chars[i - 1] == " " && chars[i] != " " { starts.append(i) }
        func tail(_ from: Int) -> NSAttributedString {
            let fin = from < split ? String(chars[from..<split]) : ""
            let vol = String(chars[max(from, split)...])
            return styled(fin, vol, ellipsis: true)
        }
        var lo = 0, hi = starts.count - 1, best = starts.last ?? 0
        while lo <= hi {
            let mid = (lo + hi) / 2
            if measure(tail(starts[mid])) <= maxHeight { best = starts[mid]; hi = mid - 1 } else { lo = mid + 1 }
        }
        return tail(best)
    }
}
