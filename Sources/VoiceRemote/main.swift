import AppKit
import Foundation
import RemoteProtocol
import ServiceManagement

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
        // Every action the Settings picker can create must survive a save/load, alone and inside a binding.
        var failures = 0
        for kind in ActionKind.allCases where kind != .sequence {
            for action in [kind.newAction(replacing: nil), Action.keys("none"), Action.keys("dictate")].compactMap({ $0 }) {
                for binding in [ButtonBinding(tap: action), ButtonBinding(tap: action, repeat: true)] {
                    let back = try! JSONDecoder().decode(ButtonBinding.self, from: encoder.encode(binding))
                    if back != binding { failures += 1; print("  lost: \(kind.title) \(action) repeat=\(binding.repeat) -> \(String(describing: back.tap))") }
                }
            }
        }
        print(failures == 0 ? "action round-trips OK" : "\(failures) action round-trip failures")
        if args.contains("--print") { print(String(decoding: encoded, as: UTF8.self)) }
        return first == second && failures == 0 ? 0 : 1
    }
    if args.contains("--login-item-status") {
        print(SMAppService.mainApp.status == .enabled ? "enabled" : "disabled")
        return 0
    }
    if let i = args.firstIndex(of: "--login-item"), args.count > i + 1 {
        do {
            if args[i + 1] == "on" { try SMAppService.mainApp.register() } else { try await SMAppService.mainApp.unregister() }
            print(SMAppService.mainApp.status == .enabled ? "enabled" : "disabled")
            return 0
        } catch { print("failed: \(error.localizedDescription)"); return 1 }
    }
    if let i = args.firstIndex(of: "--export-settings"), args.count > i + 1 {
        do { try SettingsTransfer.export(ConfigStore().config, to: URL(fileURLWithPath: args[i + 1])); print("exported") }
        catch { print("export failed: \(error.localizedDescription)"); return 1 }
        return 0
    }
    if let i = args.firstIndex(of: "--check-import"), args.count > i + 1 {
        // Validate a settings file and show what importing it would change (nothing is written).
        do {
            let new = try SettingsTransfer.load(from: URL(fileURLWithPath: args[i + 1]))
            let changes = SettingsTransfer.summary(from: ConfigStore().config, to: new)
            print(changes.isEmpty ? "valid; no changes" : "valid; would change:\n  " + changes.joined(separator: "\n  "))
        } catch { print("rejected: \(error.localizedDescription)"); return 1 }
        return 0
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
    SettingsSnapshot.run(to: args[i + 1], useDefaults: args.contains("--snapshot-defaults"), fresh: args.contains("--snapshot-fresh"))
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
