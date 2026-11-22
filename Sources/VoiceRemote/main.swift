import AppKit
import Foundation
import RemoteProtocol

setvbuf(stdout, nil, _IOLBF, 0)
let args = CommandLine.arguments

/// Developer commands, so the audio pipeline can be checked without the UI.
func runCLI() async -> Int32? {
    if args.contains("--asset-status") {
        let locale = Locale(identifier: args.last.flatMap { $0.hasPrefix("--") ? nil : $0 } ?? "en-US")
        print("speech assets for \(locale.identifier): \(await Transcriber.assetStatus(locale: locale))")
        return 0
    }
    if let i = args.firstIndex(of: "--config-roundtrip"), args.count > i + 1 {
        // Decode -> encode -> decode a config file and check nothing is lost.
        let data = try! Data(contentsOf: URL(fileURLWithPath: args[i + 1]))
        let first = try! JSONDecoder().decode(Config.self, from: data)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let encoded = try! encoder.encode(first)
        let second = try! JSONDecoder().decode(Config.self, from: encoded)
        print(first == second ? "round-trip OK (\(encoded.count) bytes)" : "ROUND-TRIP MISMATCH")
        if args.contains("--print") { print(String(decoding: encoded, as: UTF8.self)) }
        return first == second ? 0 : 1
    }
    if let i = args.firstIndex(of: "--dump-menu"), args.count > i + 2 {
        print(AppMenu.dump(menu: args[i + 1], bundleID: args[i + 2]))   // not MainActor: main is blocked waiting for this
        return 0
    }
    if let i = args.firstIndex(of: "--install-assets") {
        let locale = Locale(identifier: args.count > i + 1 ? args[i + 1] : "en-US")
        do { try await Transcriber.installAssets(locale: locale); print("installed") } catch { print("failed: \(error)"); return 1 }
        return 0
    }
    if let i = args.firstIndex(of: "--transcribe-frames"), args.count > i + 1 {
        // File of [u16 LE length][frame] records, as forwarded by voiceremote-capture.
        let data = try! Data(contentsOf: URL(fileURLWithPath: args[i + 1]))
        let bytes = [UInt8](data)
        guard let decoder = SpeexDecoder() else { print("speex init failed"); return 1 }
        let t = Transcriber(locale: Locale(identifier: "en-US"), vocabulary: [])
        t.onUpdate = { u in print("  … \(u.finalized)\(u.volatile)") }
        let started = Date()
        do { try await t.start() } catch { print("start failed: \(error)"); return 1 }
        var off = 0, frames = 0
        while off + 2 <= bytes.count {
            let len = Int(bytes[off]) | Int(bytes[off + 1]) << 8
            guard off + 2 + len <= bytes.count else { break }
            if case let .speex(frame, _, _) = SiriRemote.parse(Array(bytes[(off + 2)..<(off + 2 + len)])) {
                t.append(samples: decoder.decode(frame)); frames += 1
            }
            off += 2 + len
        }
        let text = await t.finish()
        print("frames: \(frames)  time: \(String(format: "%.2f", Date().timeIntervalSince(started)))s")
        print("TRANSCRIPT: \(text)")
        return 0
    }
    return nil
}

if let i = args.firstIndex(of: "--snapshot-settings"), args.count > i + 1 {
    SettingsSnapshot.run(to: args[i + 1], useDefaults: args.contains("--snapshot-defaults"))
    exit(0)
}

let semaphore = DispatchSemaphore(value: 0)
var cliStatus: Int32? = nil
Task { cliStatus = await runCLI(); semaphore.signal() }
semaphore.wait()
if let status = cliStatus { exit(status) }

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
