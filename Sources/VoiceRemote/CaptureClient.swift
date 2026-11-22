import Foundation
import RemoteProtocol

/// Connects to the root capture daemon and delivers the remote's frames (audio, touch, buttons) on the main queue.
final class CaptureClient {
    static let socketPath = "/var/run/voiceremote/capture.sock"

    var onFrame: ((SiriRemote.Frame) -> Void)?
    var onConnection: ((Bool) -> Void)?
    private(set) var connected = false
    private var stopped = false
    private var fd: Int32 = -1

    var daemonInstalled: Bool { FileManager.default.fileExists(atPath: Self.socketPath) }

    func start() {
        Thread.detachNewThread { [weak self] in self?.loop() }
    }

    func stop() {
        stopped = true
        if fd >= 0 { shutdown(fd, SHUT_RDWR) }
    }

    private func loop() {
        var announcedMissing = false
        while !stopped {
            let s = socket(AF_UNIX, SOCK_STREAM, 0)
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            _ = withUnsafeMutableBytes(of: &addr.sun_path) { raw in
                Self.socketPath.utf8CString.withUnsafeBytes { memcpy(raw.baseAddress, $0.baseAddress, min(raw.count - 1, $0.count)) }
            }
            let ok = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            guard ok == 0 else {
                if !announcedMissing { Log.info("capture daemon not reachable (\(String(cString: strerror(errno)))); using the Mac mic until it is"); announcedMissing = true }
                close(s)
                Thread.sleep(forTimeInterval: 3)
                continue
            }
            announcedMissing = false
            fd = s
            setConnected(true)
            read(from: s)
            close(s)
            fd = -1
            setConnected(false)
            if !stopped { Thread.sleep(forTimeInterval: 1) }
        }
    }

    private func read(from s: Int32) {
        var buffer = [UInt8]()
        var chunk = [UInt8](repeating: 0, count: 8192)
        while !stopped {
            let n = recv(s, &chunk, chunk.count, 0)
            if n <= 0 { return }
            buffer.append(contentsOf: chunk[0..<n])
            var offset = 0
            while buffer.count - offset >= 2 {
                let len = Int(buffer[offset]) | Int(buffer[offset + 1]) << 8
                guard buffer.count - offset - 2 >= len else { break }
                let frame = SiriRemote.parse(Array(buffer[(offset + 2)..<(offset + 2 + len)]))
                offset += 2 + len
                DispatchQueue.main.async { [weak self] in self?.onFrame?(frame) }
            }
            if offset > 0 { buffer.removeFirst(offset) }
        }
    }

    private func setConnected(_ value: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.connected != value else { return }
            self.connected = value
            Log.info(value ? "capture daemon connected: remote mic + touchpad available" : "capture daemon disconnected")
            self.onConnection?(value)
        }
    }
}
