import Foundation

/// Appends to ~/Library/Logs/VoiceRemote.log (and stderr). Never logs audio or transcripts' audio.
enum Log {
    static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/VoiceRemote.log")
    private static let queue = DispatchQueue(label: "voiceremote.log")
    private static let handle: FileHandle? = {
        if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
        let h = try? FileHandle(forWritingTo: url)
        _ = try? h?.seekToEnd()
        return h
    }()
    private static let stamp: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"; return f
    }()

    static func info(_ message: String) {
        let line = "\(stamp.string(from: Date())) \(message)\n"
        queue.async {
            let data = Data(line.utf8)
            FileHandle.standardError.write(data)
            handle?.write(data)
        }
    }
}
