// voiceremote-capture — root daemon that turns Apple's PacketLogger HCI stream into a
// private feed of Siri Remote frames.
//
// It runs `packetlogger convert -s -f nhdr` only while at least one client is connected,
// reassembles HCI ACL -> L2CAP -> ATT, and forwards ONLY notifications on the remote's
// input handle (0x0023) with the remote's frame lengths. Nothing else (keyboards, headphones,
// other devices) ever leaves this process. Clients receive frames as [u16 LE length][bytes]
// on a Unix socket owned by one user with mode 0600.
import Foundation
import RemoteProtocol

setvbuf(stdout, nil, _IOLBF, 0)
setvbuf(stderr, nil, _IOLBF, 0)

func log(_ s: String) {
    let ts = ISO8601DateFormatter().string(from: Date())
    FileHandle.standardError.write("\(ts) \(s)\n".data(using: .utf8)!)
}

// MARK: - Arguments
var uid: uid_t = 0
var packetLogger = "/Applications/PacketLogger.app/Contents/Resources/packetlogger"
var socketPath = "/var/run/voiceremote/capture.sock"
var dumpToStdout = false
var runFor: Double? = nil
var fakeFrames = false   // --fake-frames: socket self-test without root or PacketLogger
var it = CommandLine.arguments.dropFirst().makeIterator()
while let a = it.next() {
    switch a {
    case "--uid": uid = uid_t(it.next().flatMap { UInt32($0) } ?? 0)
    case "--packetlogger": packetLogger = it.next() ?? packetLogger
    case "--socket": socketPath = it.next() ?? socketPath
    case "--stdout": dumpToStdout = true          // debug: print forwarded frames, no socket needed
    case "--seconds": runFor = it.next().flatMap(Double.init)
    case "--fake-frames": fakeFrames = true
    default: log("unknown argument \(a)"); exit(64)
    }
}
guard getuid() == 0 || fakeFrames else { log("must run as root"); exit(77) }

@Sendable func appleSigned(_ path: String) -> Bool {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
    p.arguments = ["--verify", "--strict", "-R=identifier \"com.apple.packetlogger\" and anchor apple", path]
    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return false }
    p.waitUntilExit()
    return p.terminationStatus == 0
}

// MARK: - Clients
let queue = DispatchQueue(label: "capture")
var clients: [Int32: DispatchSourceRead] = [:]
var listener: DispatchSourceRead?
var forwarded = 0, aclFrames = 0, lines = 0

func broadcast(_ value: [UInt8]) {
    forwarded += 1
    if dumpToStdout {
        print("frame len=\(value.count): " + value.map { String(format: "%02x", $0) }.joined(separator: " "))
    }
    var msg = [UInt8(value.count & 0xff), UInt8(value.count >> 8)] + value
    for fd in Array(clients.keys) {
        let n = msg.withUnsafeMutableBytes { send(fd, $0.baseAddress, $0.count, Int32(MSG_DONTWAIT)) }
        if n != msg.count { dropClient(fd, reason: n < 0 ? String(cString: strerror(errno)) : "short write") }
    }
}

@Sendable func dropClient(_ fd: Int32, reason: String) {
    guard let src = clients.removeValue(forKey: fd) else { return }
    src.cancel()
    log("client \(fd) disconnected (\(reason)); \(clients.count) left")
    if clients.isEmpty && !dumpToStdout { scheduleIdleStop() }
}

// MARK: - PacketLogger process
var logger: Process?
var loggerStdin: Pipe?
var reassembler = ACLReassembler()
var lineBuffer = Data()
var wantRunning = false
var restartDelay = 1.0
var idleStop: DispatchWorkItem?

func handle(line: Substring) {
    lines += 1
    guard let acl = PacketLoggerLine.recvBytes(line), let l2 = reassembler.feed(acl) else { return }
    aclFrames += 1
    guard let att = ATTNotification(cid: l2.cid, payload: l2.payload),
          att.handle == SiriRemote.inputHandle,
          SiriRemote.frameLengths.contains(att.value.count) else { return }
    broadcast(att.value)
}

func startLogger() {
    if fakeFrames {
        for i in 0..<5 { queue.asyncAfter(deadline: .now() + 0.1 * Double(i + 1)) { broadcast([0x00, UInt8(i)]) } }
        return
    }
    guard logger == nil else { return }
    wantRunning = true
    guard appleSigned(packetLogger) else { log("PacketLogger missing or not Apple-signed at \(packetLogger)"); return }
    let p = Process()
    // `script` gives PacketLogger a pseudo-terminal so it line-buffers its output.
    p.executableURL = URL(fileURLWithPath: "/usr/bin/script")
    p.arguments = ["-q", "/dev/null", packetLogger, "convert", "-s", "-f", "nhdr"]
    let input = Pipe(), output = Pipe()
    p.standardInput = input          // never written and never closed: EOF would end the capture
    p.standardOutput = output
    p.standardError = output
    output.fileHandleForReading.readabilityHandler = { fh in
        let chunk = fh.availableData
        queue.async {
            if chunk.isEmpty { return }
            lineBuffer.append(chunk)
            while let nl = lineBuffer.firstIndex(of: 0x0A) {
                let lineData = lineBuffer[lineBuffer.startIndex..<nl]
                lineBuffer.removeSubrange(lineBuffer.startIndex...nl)
                if let s = String(data: lineData, encoding: .utf8) {
                    let trimmed = s.hasSuffix("\r") ? s.dropLast() : Substring(s)
                    if trimmed.contains("Disconnected from") || trimmed.contains("rror") { log("packetlogger: \(trimmed)") }
                    handle(line: trimmed)
                }
            }
            if lineBuffer.count > 1 << 20 { lineBuffer.removeAll() }
        }
    }
    p.terminationHandler = { proc in
        queue.async {
            output.fileHandleForReading.readabilityHandler = nil
            log("packetlogger exited (status \(proc.terminationStatus))")
            logger = nil; loggerStdin = nil
            reassembler = ACLReassembler()
            guard wantRunning else { return }
            let delay = restartDelay
            restartDelay = min(restartDelay * 2, 30)
            queue.asyncAfter(deadline: .now() + delay) { if wantRunning { startLogger() } }
        }
    }
    do {
        try p.run()
        logger = p; loggerStdin = input
        log("packetlogger started (pid \(p.processIdentifier))")
        queue.asyncAfter(deadline: .now() + 10) { if logger === p { restartDelay = 1 } }
    } catch {
        log("could not start packetlogger: \(error)")
    }
}

func stopLogger() {
    wantRunning = false
    guard logger != nil else { return }
    log("stopping packetlogger")
    killLogger()
}

/// Kills the running PacketLogger; if `wantRunning` is still set, its termination handler starts a new one.
@Sendable func killLogger() {
    guard let p = logger else { return }
    kill(p.processIdentifier, SIGTERM)
    // `script` forwards the signal; make sure the child is gone too.
    let killer = Process()
    killer.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
    killer.arguments = ["-f", "\(packetLogger) convert"]
    try? killer.run()
}

// MARK: - bluetoothd watch
// PacketLogger's live trace comes from bluetoothd. When bluetoothd restarts (Bluetooth toggled, a crash,
// `pkill bluetoothd`, some wake-ups), the running PacketLogger stays alive but never prints another line,
// so touch and mic frames stop silently. Watch bluetoothd's pid and start a fresh PacketLogger when it changes.
var bluetoothdPid: pid_t?
var bluetoothdWatch: DispatchSourceProcess?

@Sendable func currentBluetoothdPid() -> pid_t? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    p.arguments = ["-x", "bluetoothd"]
    let out = Pipe()
    p.standardOutput = out; p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return nil }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return String(data: data, encoding: .utf8)?.split(separator: "\n").first.flatMap { pid_t($0) }
}

/// Runs on `queue`. Event-driven via the exit of bluetoothd; the stats timer also calls it as a fallback.
func checkBluetoothd() {
    guard let pid = currentBluetoothdPid() else {
        bluetoothdWatch?.cancel(); bluetoothdWatch = nil
        queue.asyncAfter(deadline: .now() + 1) { checkBluetoothd() }   // between exit and relaunch
        return
    }
    guard pid != bluetoothdPid || bluetoothdWatch == nil else { return }
    if let old = bluetoothdPid, old != pid, logger != nil {
        log("bluetoothd restarted (pid \(old) -> \(pid)); restarting packetlogger")
        restartDelay = 2          // give the new bluetoothd a moment before attaching
        killLogger()
    }
    bluetoothdPid = pid
    bluetoothdWatch?.cancel()
    let src = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
    src.setEventHandler { checkBluetoothd() }
    src.resume()
    bluetoothdWatch = src
}

func scheduleIdleStop() {
    idleStop?.cancel()
    let w = DispatchWorkItem { if clients.isEmpty { stopLogger() } }
    idleStop = w
    queue.asyncAfter(deadline: .now() + 20, execute: w)
}

// MARK: - Socket server
func startServer() {
    let dir = (socketPath as NSString).deletingLastPathComponent
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                             attributes: [.posixPermissions: 0o755, .ownerAccountID: 0])
    unlink(socketPath)
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    _ = withUnsafeMutableBytes(of: &addr.sun_path) { raw in
        socketPath.utf8CString.withUnsafeBytes { src in memcpy(raw.baseAddress, src.baseAddress, min(raw.count - 1, src.count)) }
    }
    let size = socklen_t(MemoryLayout<sockaddr_un>.size)
    let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) } }
    guard ok == 0 else { log("bind \(socketPath) failed: \(String(cString: strerror(errno)))"); exit(1) }
    chown(socketPath, uid, 0)
    chmod(socketPath, 0o600)
    listen(fd, 4)
    let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    src.setEventHandler {
        let c = accept(fd, nil, nil)
        guard c >= 0 else { return }
        var on: Int32 = 1
        setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let r = DispatchSource.makeReadSource(fileDescriptor: c, queue: queue)
        r.setEventHandler {
            var buf = [UInt8](repeating: 0, count: 64)
            if recv(c, &buf, buf.count, 0) <= 0 { dropClient(c, reason: "closed") }
        }
        r.setCancelHandler { close(c) }
        r.resume()
        clients[c] = r
        idleStop?.cancel()
        log("client \(c) connected; \(clients.count) total")
        startLogger()
    }
    src.resume()
    listener = src
    log("listening on \(socketPath) for uid \(uid)")
}

signal(SIGPIPE, SIG_IGN)
for sig in [SIGTERM, SIGINT] {
    signal(sig, SIG_IGN)
    let s = DispatchSource.makeSignalSource(signal: sig, queue: queue)
    s.setEventHandler { stopLogger(); unlink(socketPath); exit(0) }
    s.resume()
    _ = Unmanaged.passRetained(s as AnyObject)
}

queue.async {
    if !fakeFrames { checkBluetoothd() }
    if dumpToStdout { startLogger() } else { startServer() }
}
let stats = DispatchSource.makeTimerSource(queue: queue)
stats.schedule(deadline: .now() + 60, repeating: 60)
stats.setEventHandler {
    if !fakeFrames { checkBluetoothd() }
    if logger != nil { log("stats: \(lines) lines, \(aclFrames) L2CAP frames, \(forwarded) remote frames forwarded") }
}
stats.resume()
if let secs = runFor {
    queue.asyncAfter(deadline: .now() + secs) {
        log("done: \(lines) lines, \(aclFrames) L2CAP frames, \(forwarded) remote frames forwarded")
        stopLogger(); exit(0)
    }
}
dispatchMain()
