import AVFAudio
import Foundation
import Speech

/// One push-to-talk utterance, transcribed on-device with Apple's SpeechAnalyzer (macOS 26).
final class Transcriber {
    struct Update { let finalized: String; let volatile: String }

    static let remoteFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!

    private let locale: Locale
    private let vocabulary: [String]
    private var analyzer: SpeechAnalyzer?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Error>?
    private var analyzerFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    private let lock = NSLock()
    private var finalized = ""
    private var volatile = ""
    private var pending: [AVAudioPCMBuffer] = []   // audio that arrives before the analyzer is ready
    var onUpdate: ((Update) -> Void)?

    init(locale: Locale, vocabulary: [String]) {
        self.locale = locale
        self.vocabulary = vocabulary
    }

    static func makeModule(locale: Locale) async -> SpeechTranscriber {
        let resolved = await SpeechTranscriber.supportedLocale(equivalentTo: locale) ?? locale
        return SpeechTranscriber(locale: resolved, transcriptionOptions: [],
                                 reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
    }

    static func assetStatus(locale: Locale) async -> AssetInventory.Status {
        await AssetInventory.status(forModules: [makeModule(locale: locale)])
    }

    /// Downloads Apple's on-device speech model for the locale if it is not installed yet.
    static func installAssets(locale: Locale) async throws {
        let module = await makeModule(locale: locale)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await request.downloadAndInstall()
        }
    }

    func start() async throws {
        let module = await Self.makeModule(locale: locale)
        let analyzer = SpeechAnalyzer(modules: [module])
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module], considering: Self.remoteFormat)
        if !vocabulary.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = vocabulary
            try? await analyzer.setContext(context)
        }
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        resultsTask = Task { [weak self] in
            for try await result in module.results {
                guard let self else { return }
                let text = String(result.text.characters)
                let update = self.lock.withLock {
                    if result.isFinal { self.finalized += text; self.volatile = "" } else { self.volatile = text }
                    return Update(finalized: self.finalized, volatile: self.volatile)
                }
                self.onUpdate?(update)
            }
        }
        try await analyzer.start(inputSequence: stream)
        let queued: [AVAudioPCMBuffer] = lock.withLock {
            self.analyzer = analyzer
            self.analyzerFormat = format
            self.input = continuation
            defer { pending.removeAll() }
            return pending
        }
        queued.forEach { feed($0) }
    }

    /// 16 kHz mono samples from the remote.
    func append(samples: [Int16]) {
        guard !samples.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: Self.remoteFormat, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { buffer.int16ChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        append(buffer: buffer)
    }

    /// Audio in any PCM format (e.g. the Mac microphone).
    func append(buffer: AVAudioPCMBuffer) {
        let queued: Bool = lock.withLock {
            if input == nil { pending.append(buffer); return true }
            return false
        }
        if !queued { feed(buffer) }
    }

    private func feed(_ buffer: AVAudioPCMBuffer) {
        guard let converted = convert(buffer) else { return }
        input?.yield(AnalyzerInput(buffer: converted))
    }

    private func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let target = analyzerFormat else { return buffer }
        if buffer.format == target { return buffer }
        if converter == nil || converter!.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: target)
            converter?.primeMethod = .none
        }
        guard let converter else { return nil }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * target.sampleRate / buffer.format.sampleRate + 64)
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var consumed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if consumed { status.pointee = .noDataNow; return nil }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil && out.frameLength > 0 ? out : nil
    }

    /// Ends the utterance and returns the full transcript.
    func finish() async -> String {
        let continuation = lock.withLock { input }
        continuation?.finish()
        do { try await analyzer?.finalizeAndFinishThroughEndOfInput() } catch { Log.info("transcriber finalize: \(error)") }
        _ = try? await resultsTask?.value
        return lock.withLock { Self.clean(finalized + volatile) }
    }

    func cancel() async {
        lock.withLock { input }?.finish()
        await analyzer?.cancelAndFinishNow()
        resultsTask?.cancel()
    }

    static func clean(_ s: String) -> String {
        s.split(whereSeparator: { $0 == " " || $0 == "\n" }).joined(separator: " ")
    }
}
