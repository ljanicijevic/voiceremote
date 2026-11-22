// Protocol self-checks (run with `swift run selftest`). Command Line Tools ship no XCTest/Testing.
import Foundation
import RemoteProtocol

var failures = 0
func expect(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { failures += 1; print("FAIL line \(line): \(what)") }
}

// PacketLogger line parsing
let line: Substring = "Nov 22 16:00:00.000  DL5Q83BAGQQT  0x0040  RECV  40 20 09 00 05 00 04 00 1B 23 00 00 10"
expect(PacketLoggerLine.recvBytes(line) == [0x40, 0x20, 0x09, 0x00, 0x05, 0x00, 0x04, 0x00, 0x1B, 0x23, 0x00, 0x00, 0x10], "recv bytes")
expect(PacketLoggerLine.recvBytes("Nov 22 SEND 01 02") == nil, "ignores SEND")

// Fragmented 82-byte Speex notification
var value = [UInt8](repeating: 0, count: 82)
value[0] = 0x10; value[1] = 0x10; value[2] = 0x36; value[72] = 70
let att: [UInt8] = [0x1B, 0x23, 0x00] + value
let l2: [UInt8] = [UInt8(att.count), 0x00, 0x04, 0x00] + att
let first = Array(l2.prefix(27)), rest = Array(l2.dropFirst(27))
var r = ACLReassembler()
expect(r.feed([0x40, 0x20, UInt8(first.count), 0x00] + first) == nil, "first fragment pending")
if let done = r.feed([0x40, 0x10, UInt8(rest.count), 0x00] + rest),
   let n = ATTNotification(cid: done.cid, payload: done.payload) {
    expect(n.handle == 0x0023, "handle 0x23")
    if case let .speex(frame, buttons, _) = SiriRemote.parse(n.value) {
        expect(frame.count == 70, "70-byte speex frame")
        expect(buttons.contains(.siri), "siri held")
    } else { expect(false, "speex frame parsed") }
} else { expect(false, "reassembled notification") }

// Buttons and touch
expect(SiriRemote.parse([0x00, 0x18]) == .buttons([.siri, .playPause]), "buttons")
let touch: [UInt8] = [1, 0x80, 50, 0, 0, 0, 20, 1, 200, 0, 0, 42, 0]
if case let .touch(fingers, buttons) = SiriRemote.parse(touch) {
    expect(buttons == .click && fingers.count == 1 && fingers[0].pressure == 42, "touch fields")
} else { expect(false, "touch parsed") }

print(failures == 0 ? "selftest: all passed" : "selftest: \(failures) failed")
exit(failures == 0 ? 0 : 1)
