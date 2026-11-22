// micprobe: when Siri goes down, ask the remote to start streaming audio
// (feature report 0x98 = 1, what an Apple TV sends) and log every report.
import Foundation
import IOKit.hid

setvbuf(stdout, nil, _IOLBF, 0)
let outPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "frames.bin"
FileManager.default.createFile(atPath: outPath, contents: nil)
let out = FileHandle(forWritingAtPath: outPath)!

let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
IOHIDManagerSetDeviceMatching(mgr, [kIOHIDVendorIDKey: 0x4c, kIOHIDProductIDKey: 0x266] as CFDictionary)
IOHIDManagerScheduleWithRunLoop(mgr, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
let rc = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
print(String(format: "manager open 0x%08x", UInt32(bitPattern: rc)))
guard let devs = IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice> else { print("no remote"); exit(1) }

func ip(_ d: IOHIDDevice, _ k: String) -> Int { (IOHIDDeviceGetProperty(d, k as CFString) as? NSNumber)?.intValue ?? -1 }
func tag(_ d: IOHIDDevice) -> Int { ip(d, kIOHIDPrimaryUsagePageKey) << 16 | ip(d, kIOHIDPrimaryUsageKey) }
let mgmt = devs.first { tag($0) == (0xff00 << 16 | 0x0b) }
let mic = devs.first { tag($0) == (0x0c << 16 | 0x04) }
var target = CommandLine.arguments.contains("--mic") ? mic : mgmt
print("target interface: \(target.map { String(format: "0x%x", tag($0)) } ?? "none")")

var siriDown = false
var lastSend = Date.distantPast
var frames = 0

func send98(_ on: UInt8) {
    guard let t = target else { return }
    var buf: [UInt8] = [0x98, on]
    let r = IOHIDDeviceSetReport(t, kIOHIDReportTypeFeature, 0x98, &buf, buf.count)
    print(String(format: ">> SetReport feature 98 %02x -> 0x%08x", on, UInt32(bitPattern: r)))
}

for d in devs {
    let size = 512
    let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
    IOHIDDeviceRegisterInputReportCallback(d, buf, size, { ctx, _, _, _, rid, rep, len in
        let t = Int(bitPattern: ctx)
        let bytes = Array(UnsafeBufferPointer(start: rep, count: len))
        if rid == 0xfa && len == 2 {
            let down = bytes[1] & 0x10 != 0
            if down && !siriDown { print("-- Siri down"); siriDown = true; send98(1) }
            if !down && siriDown { print("-- Siri up"); siriDown = false }
            return
        }
        frames += 1
        var hdr = [UInt8(len & 0xff), UInt8(len >> 8)]
        out.write(Data(hdr)); out.write(Data(bytes)); _ = hdr
        if frames <= 12 || frames % 25 == 0 {
            let hex = bytes.prefix(24).map { String(format: "%02x", $0) }.joined(separator: " ")
            print(String(format: "[if 0x%x] id=0x%02x len=%d #%d: %@", t, rid, len, frames, hex))
        }
    }, UnsafeMutableRawPointer(bitPattern: tag(d)))
}
print("ready: hold Siri and talk for a few seconds")
CFRunLoopRunInMode(.defaultMode, Double(ProcessInfo.processInfo.environment["SECS"] ?? "90")!, false)
print("total non-button reports: \(frames)")
