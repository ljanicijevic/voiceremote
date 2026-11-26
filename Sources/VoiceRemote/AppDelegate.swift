import AppKit
import ApplicationServices
import RemoteProtocol
import Speech

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = ConfigStore()
    private lazy var hid = RemoteHID(exclusive: store.config.exclusive)
    private let capture = CaptureClient()
    private lazy var dictation = Dictation(hid: hid, capture: capture, config: store.config)
    private lazy var mapper = ButtonMapper(config: store.config)
    private let touch = TouchController()
    private let ui = StatusUI()
    private let overlay = Overlay()
    private let status = AppStatus()
    private lazy var settingsModel = SettingsModel(store: store)
    private let settingsWindow = SettingsWindowController()
    private var config: Config { store.config }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Log.info("VoiceRemote starting")
        ui.configError = store.lastError
        status.configError = store.lastError
        store.onChange = { [weak self] cfg in self?.apply(cfg) }
        ui.onOpenSettings = { [weak self] in
            guard let self else { return }
            self.settingsWindow.show(model: self.settingsModel, status: self.status)
        }

        // Buttons
        hid.onButtons = { [weak self] mask in self?.mapper.update(mask) }
        hid.onConnection = { [weak self] up in
            guard let self else { return }
            self.ui.remoteConnected = up
            self.status.remoteConnected = up
            self.ui.buttonsExclusive = self.hid.seized
            if !up { self.mapper.reset(); self.touch.mode = .normal }
        }
        mapper.run = { [weak self] action in self?.perform(action) }
        mapper.dictationDown = { [weak self] button, submit in self?.dictation.press(button: button, submit: submit) }
        mapper.dictationUp = { [weak self] button in self?.dictation.release(button: button) }
        mapper.dictationTap = { [weak self] button, submit, autoStop in self?.dictation.tap(button: button, submit: submit, autoStop: autoStop) }
        mapper.clickRegion = { [weak self] in self?.touch.clickRegion() }
        mapper.touchAvailable = { [weak self] in self?.capture.connected ?? false }
        mapper.mouseMode = { [weak self] in self?.touch.mode == .mouse }
        mapper.mouseButton = { [weak self] down in self?.touch.setButton(down) }
        touch.settings = config.touch
        touch.onModeChange = { [weak self] mode in
            guard let self else { return }
            self.ui.mouseMode = mode == .mouse
            Log.info("mouse mode \(mode == .mouse ? "on" : "off")")
            if mode == .mouse {
                self.overlay.show("Mouse mode: touchpad moves the pointer, click to click", symbol: "cursorarrow.motionlines", tint: .systemBlue)
            } else {
                self.overlay.show("Mouse mode off", symbol: "cursorarrow", tint: .secondaryLabelColor)
            }
            self.overlay.hide(after: 1.8)
            self.sound(mode == .mouse ? "Morse" : "Bottle")
        }

        // Remote mic + touchpad via the capture daemon
        capture.onConnection = { [weak self] up in
            self?.ui.captureConnected = up
            self?.status.captureConnected = up
            if !up { self?.touch.mode = .normal }
        }
        capture.onFrame = { [weak self] frame in
            guard let self else { return }
            switch frame {
            case .speex: self.dictation.handle(frame: frame)
            case let .touch(fingers, buttons): if !self.ui.paused { self.touch.handle(fingers, buttons) }
            default: break
            }
        }
        touch.onSwipe = { [weak self] name in
            guard let self, !self.ui.paused else { return }
            let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            if let action = self.config.gesture(name, app: app) { self.perform(action) }
        }

        // Dictation feedback + insertion
        dictation.onPhase = { [weak self] phase in
            guard let self else { return }
            self.ui.phase = phase
            switch phase {
            case .listening:
                self.sound("Tink")
                let hint: String
                switch self.config.dictationMode.lowercased() {
                case "tap": hint = "Listening… stops when you pause"
                case "toggle": hint = "Listening… tap again to stop"
                default: hint = "Listening…"
                }
                if self.config.showOverlay { self.overlay.show(hint) }
            case .finishing:
                if self.config.showOverlay { self.overlay.show("Transcribing…", symbol: "ellipsis.circle", tint: .secondaryLabelColor) }
            case .idle: break
            }
        }
        dictation.onPartial = { [weak self] finalized, volatile, remote in
            guard let self, self.config.showOverlay, !(finalized + volatile).isEmpty else { return }
            self.overlay.show(finalized: finalized, volatile: volatile, symbol: remote ? "appletvremote.gen1.fill" : "mic.fill")
        }
        dictation.onResult = { [weak self] text, submit in
            guard let self else { return }
            self.ui.lastTranscript = text
            self.overlay.hide()
            KeySender.insert(text + (submit ? "" : " "), method: self.config.insert)
            if submit { DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { KeySender.press("return") } }
            self.sound("Pop")
        }
        dictation.onNotice = { [weak self] message in
            guard let self else { return }
            Log.info("notice: \(message)")
            self.overlay.show(message, symbol: "exclamationmark.triangle.fill", tint: .systemOrange)
            self.overlay.hide(after: 2.5)
            if message == "Didn't catch that" { self.sound("Basso") }
        }

        ui.onPause = { [weak self] paused in
            guard let self else { return }
            self.mapper.enabled = !paused
            self.mapper.reset()
            self.hid.applyExclusive(paused ? false : self.config.exclusive)
            self.ui.buttonsExclusive = self.hid.seized
            Log.info(paused ? "paused" : "resumed")
        }
        ui.onReloadConfig = { [weak self] in self?.store.load() }
        ui.onToggleMouse = { [weak self] in self?.setMouse("toggle") }

        hid.start()
        capture.start()
        checkAccessibility(prompt: true)
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.checkAccessibility(prompt: false) }
        Task { await self.prepareSpeech() }
        if store.isFirstRun {
            // First launch on this Mac: show the setup checklist.
            Log.info("first run: opening Settings")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self else { return }
                self.settingsWindow.show(model: self.settingsModel, status: self.status)
            }
        }
    }

    private func apply(_ cfg: Config) {
        ui.configError = store.lastError
        status.configError = store.lastError
        settingsModel.externalUpdate(cfg)
        mapper.config = cfg
        dictation.config = cfg
        touch.settings = cfg.touch
        if !ui.paused { hid.applyExclusive(cfg.exclusive); ui.buttonsExclusive = hid.seized }
        Task { await prepareSpeech() }
    }

    private func perform(_ action: Action) {
        guard !ui.paused else { return }
        if case let .mouse(how) = action { setMouse(how); return }
        ActionRunner.run(action, insertMethod: config.insert)
    }

    private func setMouse(_ how: String) {
        guard capture.connected else {
            overlay.show("Mouse mode needs the capture daemon (touchpad data)", symbol: "exclamationmark.triangle.fill", tint: .systemOrange)
            overlay.hide(after: 2.5)
            return
        }
        switch how.lowercased() {
        case "on": touch.mode = .mouse
        case "off": touch.mode = .normal
        default: touch.mode = touch.mode == .mouse ? .normal : .mouse
        }
    }

    private func sound(_ name: String) {
        guard config.sounds else { return }
        NSSound(named: NSSound.Name(name))?.play()
    }

    private func checkAccessibility(prompt: Bool) {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        if trusted != ui.accessibilityOK {
            ui.accessibilityOK = trusted
            status.accessibilityOK = trusted
            Log.info("accessibility: \(trusted ? "granted" : "not granted; keystrokes and text insertion won't work")")
        }
    }

    private func prepareSpeech() async {
        let locale = Locale(identifier: config.locale)
        var assets = await Transcriber.assetStatus(locale: locale)
        if assets == .supported || assets == .downloading {
            await MainActor.run { ui.speechStatus = "downloading \(locale.identifier)…"; self.status.speechStatus = "downloading \(locale.identifier)…" }
            Log.info("installing on-device speech model for \(locale.identifier)")
            do { try await Transcriber.installAssets(locale: locale) } catch { Log.info("speech model install failed: \(error)") }
            assets = await Transcriber.assetStatus(locale: locale)
        }
        let text: String
        switch assets {
        case .installed: text = "\(locale.identifier) on-device"
        case .unsupported: text = "\(locale.identifier) not supported"
        default: text = "\(locale.identifier) not installed"
        }
        await MainActor.run { ui.speechStatus = text; self.status.speechStatus = text }
        Log.info("speech model: \(text)")
    }
}
