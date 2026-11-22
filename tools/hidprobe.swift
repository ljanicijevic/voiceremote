// hidprobe: prints every HID device and every input value / raw report from
// non-built-in devices, so we can learn what the Siri Remote sends.
import Foundation
import IOKit.hid

let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
IOHIDManagerSetDeviceMatching(manager, nil)

func prop(_ d: IOHIDDevice, _ k: String) -> Any? { IOHIDDeviceGetProperty(d, k as CFString) }
func describe(_ d: IOHIDDevice) -> String {
    let name = prop(d, kIOHIDProductKey) as? String ?? "?"
    let vid = prop(d, kIOHIDVendorIDKey) as? Int ?? 0
    let pid = prop(d, kIOHIDProductIDKey) as? Int ?? 0
    let tr = prop(d, kIOHIDTransportKey) as? String ?? "?"
    let up = prop(d, kIOHIDPrimaryUsagePageKey) as? Int ?? 0
    let u = prop(d, kIOHIDPrimaryUsageKey) as? Int ?? 0
    return String(format: "%@ vid=0x%04x pid=0x%04x transport=%@ primaryUsage=0x%x/0x%x", name, vid, pid, tr, up, u)
}
let onlyExternal = !CommandLine.arguments.contains("--all")
var buffers: [UnsafeMutablePointer<UInt8>] = []

IOHIDManagerRegisterDeviceMatchingCallback(manager, { _, _, _, device in
    let builtIn = (IOHIDDeviceGetProperty(device, kIOHIDBuiltInKey as CFString) as? Bool) ?? false
    let tr = (IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String) ?? ""
    if onlyExternal && (builtIn || ["SPU", "FIFO", "SPMI", ""].contains(tr)) { return }
    print("+ device: \(describe(device))")
    let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 1024)
    buffers.append(buf)
    IOHIDDeviceRegisterInputReportCallback(device, buf, 1024, { _, _, sender, _, reportID, report, len in
        let bytes = (0..<len).map { String(format: "%02x", report[$0]) }.joined(separator: " ")
        print("  report id=0x\(String(reportID, radix: 16)) len=\(len): \(bytes)")
    }, nil)
    IOHIDDeviceRegisterInputValueCallback(device, { _, _, _, value in
        let el = IOHIDValueGetElement(value)
        let page = IOHIDElementGetUsagePage(el), usage = IOHIDElementGetUsage(el)
        let v = IOHIDValueGetIntegerValue(value)
        print(String(format: "  value page=0x%02x usage=0x%02x value=%ld", page, usage, v))
    }, nil)
}, nil)
IOHIDManagerRegisterDeviceRemovalCallback(manager, { _, _, _, device in
    print("- removed: \(describe(device))")
}, nil)
IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
let r = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
print("IOHIDManagerOpen -> 0x\(String(UInt32(bitPattern: r), radix: 16)) (0 = ok, 0xe00002e2 = not permitted)")
setvbuf(stdout, nil, _IOLBF, 0)
CFRunLoopRun()
