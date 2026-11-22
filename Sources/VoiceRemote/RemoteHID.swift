import Foundation
import IOKit.hid
import RemoteProtocol

/// The remote's IOHID side: button reports (report 0xFA) and the microphone stream switch.
/// Works as a normal user; no capture daemon needed for buttons.
final class RemoteHID {
    static let vendorID = 0x004C
    static let productIDs = [0x0266, 0x026D]   // A1513, A1962

    var onButtons: ((SiriRemote.Buttons) -> Void)?
    var onConnection: ((Bool) -> Void)?
    var exclusive: Bool
    private(set) var connected = false
    private(set) var seized = false

    private let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    private var buttonDevice: IOHIDDevice?
    private var managementDevice: IOHIDDevice?
    private var reportBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)

    init(exclusive: Bool) { self.exclusive = exclusive }

    func start() {
        let matches = Self.productIDs.map { [kIOHIDVendorIDKey: Self.vendorID, kIOHIDProductIDKey: $0] as CFDictionary }
        IOHIDManagerSetDeviceMatchingMultiple(manager, matches as CFArray)
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { ctx, _, _, device in
            Unmanaged<RemoteHID>.fromOpaque(ctx!).takeUnretainedValue().attach(device)
        }, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { ctx, _, _, device in
            Unmanaged<RemoteHID>.fromOpaque(ctx!).takeUnretainedValue().detach(device)
        }, ctx)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
    }

    private static func usage(_ d: IOHIDDevice) -> (Int, Int) {
        let page = (IOHIDDeviceGetProperty(d, kIOHIDPrimaryUsagePageKey as CFString) as? Int) ?? 0
        let usage = (IOHIDDeviceGetProperty(d, kIOHIDPrimaryUsageKey as CFString) as? Int) ?? 0
        return (page, usage)
    }

    private func attach(_ device: IOHIDDevice) {
        switch Self.usage(device) {
        case (0x0C, 0x01):   // Consumer Control: the buttons
            reopenButtons(device)
        case (0xFF00, 0x0B): // Apple device management: accepts the stream start/stop feature report
            if IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess {
                managementDevice = device
            }
        default: return
        }
        if buttonDevice != nil, !connected {
            connected = true
            Log.info("remote connected (exclusive buttons: \(seized))")
            onConnection?(true)
        }
    }

    private func reopenButtons(_ device: IOHIDDevice) {
        if let old = buttonDevice { IOHIDDeviceClose(old, IOOptionBits(kIOHIDOptionsTypeNone)) }
        seized = false
        var rc = kIOReturnError
        if exclusive {
            rc = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeSeizeDevice))
            seized = rc == kIOReturnSuccess
            if !seized { Log.info(String(format: "could not take exclusive control of remote buttons (0x%08x); macOS will also see them", UInt32(bitPattern: rc))) }
        }
        if !seized { rc = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone)) }
        guard rc == kIOReturnSuccess else {
            Log.info(String(format: "could not open remote buttons (0x%08x)", UInt32(bitPattern: rc)))
            return
        }
        buttonDevice = device
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(device, reportBuffer, 64, { ctx, _, _, _, reportID, report, length in
            guard reportID == 0xFA, length >= 2 else { return }
            Unmanaged<RemoteHID>.fromOpaque(ctx!).takeUnretainedValue().onButtons?(SiriRemote.Buttons(rawValue: report[1]))
        }, ctx)
        IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
    }

    /// Re-open the buttons when the "exclusive" setting changes.
    func applyExclusive(_ value: Bool) {
        guard value != exclusive else { return }
        exclusive = value
        if let d = buttonDevice { reopenButtons(d) }
    }

    private func detach(_ device: IOHIDDevice) {
        if device === buttonDevice { buttonDevice = nil }
        if device === managementDevice { managementDevice = nil }
        if buttonDevice == nil, connected {
            connected = false
            Log.info("remote disconnected")
            onConnection?(false)
        }
    }

    /// Feature report 0x98: 1 = start streaming the microphone (only while Siri is held), 0 = stop.
    /// This is the same command an Apple TV sends; it is not persistent.
    @discardableResult
    func setMicrophoneStreaming(_ on: Bool) -> Bool {
        guard let d = managementDevice else { return false }
        var report: [UInt8] = [0x98, on ? 1 : 0]
        let rc = IOHIDDeviceSetReport(d, kIOHIDReportTypeFeature, 0x98, &report, report.count)
        if rc != kIOReturnSuccess { Log.info(String(format: "mic stream %@ failed (0x%08x)", on ? "start" : "stop", UInt32(bitPattern: rc))) }
        return rc == kIOReturnSuccess
    }
}
