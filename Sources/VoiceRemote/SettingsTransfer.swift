import AppKit
import UniformTypeIdentifiers

/// Moving settings between Macs: export to a JSON file, import one back (validated, with a backup).
enum SettingsTransfer {
    enum Problem: LocalizedError {
        case notJSON
        case notSettings
        case unreadable(String)
        var errorDescription: String? {
            switch self {
            case .notJSON: "This file isn't valid JSON (it may be incomplete or damaged)."
            case .notSettings: "This file doesn't look like VoiceRemote settings."
            case .unreadable(let why): "The settings file couldn't be read: \(why)"
            }
        }
    }

    static let suggestedName = "VoiceRemote Settings.json"

    static func export(_ config: Config, to url: URL) throws {
        try ConfigStore.encode(config).write(to: url, options: .atomic)
    }

    /// Reads and validates a settings file. Plain JSON that isn't VoiceRemote settings is rejected,
    /// so an unrelated file can't silently reset everything to defaults.
    static func load(from url: URL) throws -> Config {
        let data = try Data(contentsOf: url)
        guard let parsed = try? JSONSerialization.jsonObject(with: data) else { throw Problem.notJSON }
        guard let object = parsed as? [String: Any],
              ["buttons", "gestures", "dictationMode", "audioSource", "touch"].contains(where: { object[$0] != nil }) else {
            throw Problem.notSettings
        }
        do {
            return try JSONDecoder().decode(Config.self, from: data)
        } catch let DecodingError.dataCorrupted(context) {
            throw Problem.unreadable("\(context.debugDescription) at \(context.codingPath.map(\.stringValue).joined(separator: "."))")
        } catch {
            throw Problem.unreadable("\(error)")
        }
    }

    /// Human-readable list of what an import would change.
    static func summary(from old: Config, to new: Config) -> [String] {
        var lines: [String] = []
        func changed(_ label: String, _ a: String, _ b: String) { if a != b { lines.append("\(label): \(a) → \(b)") } }
        changed("Dictation mode", old.dictationMode, new.dictationMode)
        changed("Microphone", old.audioSource, new.audioSource)
        changed("Language", old.locale, new.locale)
        changed("Insert text by", old.insert, new.insert)
        let buttons = ButtonName.displayOrder.filter { old.buttons[$0.rawValue] != new.buttons[$0.rawValue] }
        if !buttons.isEmpty { lines.append("Buttons: " + buttons.map(\.title).joined(separator: ", ")) }
        let gestures = Set(old.gestures.keys).union(new.gestures.keys).filter { old.gestures[$0] != new.gestures[$0] }
        if !gestures.isEmpty { lines.append("Touchpad actions: \(gestures.count) changed") }
        if old.touch != new.touch { lines.append("Touchpad settings") }
        let added = Set(new.apps.keys).subtracting(old.apps.keys), removed = Set(old.apps.keys).subtracting(new.apps.keys)
        let edited = Set(old.apps.keys).intersection(new.apps.keys).filter { old.apps[$0] != new.apps[$0] }
        if !added.isEmpty { lines.append("Apps added: " + added.map(AppInfo.name).sorted().joined(separator: ", ")) }
        if !removed.isEmpty { lines.append("Apps removed: " + removed.map(AppInfo.name).sorted().joined(separator: ", ")) }
        if !edited.isEmpty { lines.append("Apps changed: " + edited.map(AppInfo.name).sorted().joined(separator: ", ")) }
        if old.vocabulary != new.vocabulary { lines.append("Vocabulary: \(old.vocabulary.count) → \(new.vocabulary.count) entries") }
        if lines.isEmpty && old != new { lines.append("Timing, sound or overlay options") }
        return lines
    }
}

extension SettingsModel {
    func exportSettings() {
        let panel = NSSavePanel()
        panel.title = "Export VoiceRemote Settings"
        panel.nameFieldStringValue = SettingsTransfer.suggestedName
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try SettingsTransfer.export(config, to: url)
            Log.info("settings exported to \(url.path)")
        } catch {
            Self.alert("Couldn't export settings", error.localizedDescription)
        }
    }

    func importSettings() {
        let panel = NSOpenPanel()
        panel.title = "Import VoiceRemote Settings"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let imported: Config
        do { imported = try SettingsTransfer.load(from: url) } catch {
            Self.alert("Couldn't import settings", error.localizedDescription)
            return
        }
        let changes = SettingsTransfer.summary(from: config, to: imported)
        guard !changes.isEmpty else {
            Self.alert("Nothing to import", "These settings are the same as yours.", style: .informational)
            return
        }
        let confirm = NSAlert()
        confirm.messageText = "Replace your settings with “\(url.lastPathComponent)”?"
        confirm.informativeText = "This changes:\n• " + changes.joined(separator: "\n• ")
            + "\n\nYour current settings are backed up first, next to config.json."
        confirm.addButton(withTitle: "Import")
        confirm.addButton(withTitle: "Cancel")
        guard confirm.runModal() == .alertFirstButtonReturn else { return }
        let backup = ConfigStore.backupCurrent()
        replaceAll(with: imported)
        Log.info("settings imported from \(url.path); previous settings backed up to \(backup?.path ?? "nowhere")")
    }

    static func alert(_ title: String, _ message: String, style: NSAlert.Style = .warning) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        a.alertStyle = style
        a.runModal()
    }
}
