import AppKit
import RemoteProtocol

/// Push-to-talk dictation. With the capture daemon running, audio comes from the remote's own
/// microphone (Speex frames sniffed from Bluetooth); otherwise from the Mac's microphone.
final class Dictation {
    enum Phase { case idle, listening, finishing }

    private final class Utterance {
        let id: Int
        let transcriber: Transcriber
        let usesRemote: Bool
        let submit: Bool
        let startedAt = Date()
        var decoder: SpeexDecoder?
        var lastStreamTime: Float?
        var releaseStreamTime: Float?
        var lastFrameAt = Date()
        var releasedAt: Date?
        var acceptingAudio = true
        var frames = 0
        var warnedNoAudio = false
        init(id: Int, transcriber: Transcriber, usesRemote: Bool, submit: Bool) {
            self.id = id; self.transcriber = transcriber; self.usesRemote = usesRemote; self.submit = submit
        }
    }

    /// Audio the remote recorded after Siri was released that is still worth keeping (last syllable).
    static let releaseTail: Float = 0.35

    private(set) var phase: Phase = .idle { didSet { if phase != oldValue { onPhase?(phase) } } }
    var onPhase: ((Phase) -> Void)?
    var onPartial: ((_ finalized: String, _ volatile: String, _ remoteMic: Bool) -> Void)?
    var onResult: ((String, _ submit: Bool) -> Void)?
    var onNotice: ((String) -> Void)?
    var config: Config

    private let hid: RemoteHID
    private let capture: CaptureClient
    private let mic = MacMic()
    private var current: Utterance?
    private var nextID = 1
    private var watchdog: Timer?

    init(hid: RemoteHID, capture: CaptureClient, config: Config) {
        self.hid = hid; self.capture = capture; self.config = config
    }

    // MARK: press / release

    func press(button: ButtonName, submit: Bool) {
        if let u = current, u.acceptingAudio { finish(u) }
        let wantRemote: Bool
        switch config.audioSource.lowercased() {
        case "mac": wantRemote = false
        case "remote": wantRemote = true
        default: wantRemote = capture.connected
        }
        var usesRemote = wantRemote && capture.connected && button == .siri
        if wantRemote && !capture.connected { onNotice?("Remote mic capture isn't running; using the Mac mic") }
        if wantRemote && capture.connected && button != .siri {
            Log.info("the remote only streams its mic while Siri is held; using the Mac mic for \(button.rawValue)")
        }
        if usesRemote && !hid.setMicrophoneStreaming(true) {
            onNotice?("Couldn't start the remote mic; using the Mac mic")
            usesRemote = false
        }

        let transcriber = Transcriber(locale: Locale(identifier: config.locale), vocabulary: config.vocabulary)
        let u = Utterance(id: nextID, transcriber: transcriber, usesRemote: usesRemote, submit: submit)
        nextID += 1
        current = u
        transcriber.onUpdate = { [weak self, weak u] update in
            DispatchQueue.main.async {
                guard let self, let u, self.current === u else { return }
                self.onPartial?(update.finalized, update.volatile, u.usesRemote)
            }
        }
        Task {
            do { try await transcriber.start() } catch {
                Log.info("speech engine failed to start: \(error)")
                await MainActor.run { self.onNotice?("Speech engine error: \(error.localizedDescription)") }
            }
        }
        if usesRemote {
            u.decoder = SpeexDecoder()
        } else {
            MacMic.ensurePermission { [weak self] granted in
                guard let self, u.acceptingAudio else { return }
                guard granted else { self.onNotice?("Microphone access is off for VoiceRemote (System Settings › Privacy)"); return }
                do { try self.mic.start { buffer in transcriber.append(buffer: buffer) } } catch {
                    Log.info("mac mic failed: \(error)"); self.onNotice?("Couldn't open the Mac microphone")
                }
            }
        }
        Log.info("utterance \(u.id): listening via \(usesRemote ? "remote mic" : "Mac mic")")
        phase = .listening
        startWatchdog()
    }

    func release(button: ButtonName) {
        guard let u = current, u.releasedAt == nil else { return }
        u.releasedAt = Date()
        if !u.usesRemote {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.finish(u) }
        }
        // Remote: frames keep arriving for a moment; the frames' own button byte marks the release.
    }

    // MARK: remote audio

    func handle(frame: SiriRemote.Frame) {
        guard let u = current, u.usesRemote, u.acceptingAudio, let decoder = u.decoder,
              case let .speex(data, buttons, time) = frame else { return }
        if let last = u.lastStreamTime {
            if time <= last { return }
            let missing = Int(((time - last) / 0.02).rounded()) - 1
            for _ in 0..<min(max(missing, 0), 10) { u.transcriber.append(samples: decoder.conceal()) }
        }
        u.lastStreamTime = time
        u.lastFrameAt = Date()
        u.frames += 1
        if !buttons.contains(.siri), u.releaseStreamTime == nil { u.releaseStreamTime = time }
        if let r = u.releaseStreamTime, time > r + Self.releaseTail { finish(u); return }
        u.transcriber.append(samples: decoder.decode(data))
    }

    private func startWatchdog() {
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] t in
            guard let self, let u = self.current, u.acceptingAudio else { t.invalidate(); return }
            let now = Date()
            guard u.usesRemote else { return }
            if let released = u.releasedAt {
                let quiet = now.timeIntervalSince(u.lastFrameAt) > 0.6 && now.timeIntervalSince(released) > 0.3
                if quiet || now.timeIntervalSince(released) > 5 { self.finish(u) }
            } else if u.frames == 0, !u.warnedNoAudio, now.timeIntervalSince(u.startedAt) > 1.5 {
                u.warnedNoAudio = true
                self.onNotice?("No audio from the remote yet. Is the capture daemon running?")
            }
        }
    }

    private func finish(_ u: Utterance) {
        guard u.acceptingAudio else { return }
        u.acceptingAudio = false
        if u.usesRemote { hid.setMicrophoneStreaming(false) } else { mic.stop() }
        if current === u { phase = .finishing }
        Task {
            let text = await u.transcriber.finish()
            await MainActor.run {
                Log.info("utterance \(u.id): \(u.frames) remote frames, \(String(format: "%.1f", Date().timeIntervalSince(u.startedAt)))s, \(text.count) chars")
                if self.current === u { self.current = nil; self.phase = .idle }
                if text.isEmpty { self.onNotice?("Didn't catch that") } else { self.onResult?(text, u.submit) }
            }
        }
    }
}
