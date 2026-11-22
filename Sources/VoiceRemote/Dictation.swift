import AppKit
import AVFAudio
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
        /// Tap mode: end automatically after a pause. Toggle mode: wait for another tap.
        var autoStop = false
        var latched = false                       // tap/toggle: the button release doesn't end it
        var heardSpeech = false
        var noiseFloor: Float = -60               // dBFS, adapts to the room
        /// Tap-mode voice tracking, on the audio timeline (seconds of Mac-mic audio captured).
        var audioSeconds = 0.0
        var levels: [(t: Double, db: Float)] = []
        var userLevel: Float?                     // loudness of *your* speech; quieter talk is background
        var lastUserSpeech = 0.0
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

    /// True while an utterance is still recording.
    var isListening: Bool { current?.acceptingAudio == true }

    /// Hold mode: called on press; `release` ends it.
    func press(button: ButtonName, submit: Bool) {
        start(button: button, submit: submit, latched: false, autoStop: false)
    }

    /// Tap and toggle modes: a tap starts dictation on the Mac mic, or stops the one in progress.
    func tap(button: ButtonName, submit: Bool, autoStop: Bool) {
        if let u = current, u.acceptingAudio { finish(u); return }
        start(button: button, submit: submit, latched: true, autoStop: autoStop)
    }

    private func start(button: ButtonName, submit: Bool, latched: Bool, autoStop: Bool) {
        if let u = current, u.acceptingAudio { finish(u) }
        let wantRemote: Bool
        switch config.audioSource.lowercased() {
        case "mac": wantRemote = false
        case "remote": wantRemote = true
        default: wantRemote = capture.connected
        }
        // The remote only streams while Siri is physically held, so tap/toggle always use the Mac mic.
        var usesRemote = wantRemote && capture.connected && button == .siri && !latched
        if wantRemote && !capture.connected && !latched { onNotice?("Remote mic capture isn't running; using the Mac mic") }
        if wantRemote && capture.connected && button != .siri {
            Log.info("the remote only streams its mic while Siri is held; using the Mac mic for \(button.rawValue)")
        }
        if usesRemote && !hid.setMicrophoneStreaming(true) {
            onNotice?("Couldn't start the remote mic; using the Mac mic")
            usesRemote = false
        }

        let transcriber = Transcriber(locale: Locale(identifier: config.locale), vocabulary: config.vocabulary,
                                      detectSpeech: latched && autoStop)
        let u = Utterance(id: nextID, transcriber: transcriber, usesRemote: usesRemote, submit: submit)
        nextID += 1
        current = u
        transcriber.onUpdate = { [weak self, weak u] update in
            DispatchQueue.main.async {
                guard let self, let u, self.current === u else { return }
                self.onPartial?(update.finalized, update.volatile, u.usesRemote)
            }
        }
        transcriber.onSpeechActivity = { [weak self, weak u] start, end, speech in
            DispatchQueue.main.async { if let self, let u { self.noteSpeech(start: start, end: end, speech: speech, for: u) } }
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
                do {
                    try self.mic.start { [weak self] buffer in
                        transcriber.append(buffer: buffer)
                        let level = Self.level(buffer)
                        let seconds = Double(buffer.frameLength) / buffer.format.sampleRate
                        DispatchQueue.main.async { self?.noteLevel(level, seconds: seconds, for: u) }
                    }
                } catch {
                    Log.info("mac mic failed: \(error)"); self.onNotice?("Couldn't open the Mac microphone")
                }
            }
        }
        Log.info("utterance \(u.id): listening via \(usesRemote ? "remote mic" : "Mac mic")\(latched ? (autoStop ? " (tap)" : " (toggle)") : "")")
        phase = .listening
        startWatchdog()
    }

    func release(button: ButtonName) {
        guard let u = current, u.releasedAt == nil, !u.latched else { return }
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

    /// RMS level of a buffer in dBFS.
    private static func level(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return -100 }
        var sum: Float = 0
        for i in 0..<Int(buffer.frameLength) { sum += data[i] * data[i] }
        return 10 * log10(max(sum / Float(buffer.frameLength), 1e-10))
    }

    /// Mac-mic loudness, for tap mode. Builds the level history the speech detector's results are checked
    /// against; if the detector isn't running, loudness alone decides (relative to your own voice).
    private func noteLevel(_ db: Float, seconds: Double, for u: Utterance) {
        guard u.acceptingAudio else { return }
        u.audioSeconds += seconds
        u.levels.append((u.audioSeconds, db))
        u.levels.removeAll { u.audioSeconds - $0.t > 15 }
        u.noiseFloor = db < u.noiseFloor ? db : u.noiseFloor + 0.01 * (db - u.noiseFloor)
        guard u.autoStop, !u.transcriber.detectorActive else { return }
        if isUserSpeech(level: db, for: u) {
            u.heardSpeech = true
            u.lastUserSpeech = u.audioSeconds
        }
    }

    /// Apple's speech detector found speech in [start, end]. Count it only if it's as loud as your voice.
    private func noteSpeech(start: Double, end: Double, speech: Bool, for u: Utterance) {
        guard u.acceptingAudio, u.autoStop else { return }
        guard speech else { return }
        let peak = u.levels.filter { $0.t > start && $0.t <= end + 0.05 }.map(\.db).max() ?? -100
        guard isUserSpeech(level: peak, for: u) else { return }
        u.heardSpeech = true
        u.lastUserSpeech = max(u.lastUserSpeech, end)
    }

    /// Speech close to the mic is 15-25 dB louder than voices or noise across the room, so after the
    /// first loud segment sets your level, anything more than 12 dB below it is treated as background.
    private func isUserSpeech(level: Float, for u: Utterance) -> Bool {
        guard level > max(u.noiseFloor + 10, -52) else { return false }
        if let ref = u.userLevel {
            guard level >= ref - 12 else { return false }
            u.userLevel = max(level, ref - 0.5)       // follow you if you get quieter, slowly
        } else {
            u.userLevel = level
        }
        return true
    }

    private func startWatchdog() {
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] t in
            guard let self, let u = self.current, u.acceptingAudio else { t.invalidate(); return }
            let now = Date()
            if u.latched {
                let elapsed = now.timeIntervalSince(u.startedAt)
                if u.autoStop {
                    let silence = u.audioSeconds - u.lastUserSpeech
                    let reason: String?
                    if u.heardSpeech, silence > self.config.tapSilenceSeconds { reason = String(format: "%.1fs pause", silence) }
                    else if !u.heardSpeech, elapsed > 8 { reason = "no speech" }
                    else if elapsed > 90 { reason = "90s limit" }
                    else { reason = nil }
                    if let reason {
                        Log.info(String(format: "tap stop: %@ (detector %@, your level %.0f dB, room %.0f dB)", reason,
                                        u.transcriber.detectorActive ? "on" : "off", u.userLevel ?? -100, u.noiseFloor))
                        self.finish(u)
                    }
                }
                if elapsed > 180 { self.finish(u) }               // safety net for a forgotten toggle
                return
            }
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
