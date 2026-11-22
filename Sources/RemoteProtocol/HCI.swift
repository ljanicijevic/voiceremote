import Foundation

/// PacketLogger `convert -s -f nhdr` prints one packet per line:
/// `<timestamp>  <name>  <conn handle>  RECV  <raw HCI ACL bytes as hex>`.
public enum PacketLoggerLine {
    /// Raw bytes of an incoming (RECV) packet, or nil for anything else.
    public static func recvBytes(_ line: Substring) -> [UInt8]? {
        guard let marker = line.range(of: " RECV ") else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(128)
        var value: UInt8 = 0
        var digits = 0
        for c in line[marker.upperBound...].utf8 {
            let nibble: UInt8
            switch c {
            case 48...57: nibble = c - 48
            case 65...70: nibble = c - 55
            case 97...102: nibble = c - 87
            case 32, 9, 13:
                if digits == 2 { bytes.append(value) } else if digits != 0 { return nil }
                value = 0; digits = 0
                continue
            default: return nil
            }
            guard digits < 2 else { return nil }
            value = value &* 16 &+ nibble
            digits += 1
        }
        if digits == 2 { bytes.append(value) } else if digits != 0 { return nil }
        return bytes.isEmpty ? nil : bytes
    }
}

/// Reassembles HCI ACL fragments into whole L2CAP frames, per connection handle.
public struct ACLReassembler {
    private struct Pending { let cid: UInt16; let expected: Int; var bytes: [UInt8] }
    private var pending: [UInt16: Pending] = [:]

    public init() {}

    /// Feed one HCI ACL packet (no H4 type byte). Returns a complete L2CAP payload when one finishes.
    public mutating func feed(_ acl: [UInt8]) -> (connection: UInt16, cid: UInt16, payload: [UInt8])? {
        guard acl.count >= 4 else { return nil }
        let connection = UInt16(acl[0]) | UInt16(acl[1] & 0x0F) << 8
        let boundary = (acl[1] >> 4) & 0x03
        let length = Int(acl[2]) | Int(acl[3]) << 8
        guard acl.count == 4 + length else { return nil }   // not an ACL packet (e.g. an HCI event line)
        let data = acl[4...]

        if boundary == 0x02 || boundary == 0x00 {           // first fragment
            pending.removeValue(forKey: connection)
            guard data.count >= 4 else { return nil }
            let l2len = Int(data[data.startIndex]) | Int(data[data.startIndex + 1]) << 8
            let cid = UInt16(data[data.startIndex + 2]) | UInt16(data[data.startIndex + 3]) << 8
            let body = Array(data.dropFirst(4))
            if body.count >= l2len { return (connection, cid, Array(body.prefix(l2len))) }
            pending[connection] = Pending(cid: cid, expected: l2len, bytes: body)
            return nil
        }
        if boundary == 0x01, var p = pending[connection] {  // continuation
            p.bytes.append(contentsOf: data)
            if p.bytes.count >= p.expected {
                pending.removeValue(forKey: connection)
                return (connection, p.cid, Array(p.bytes.prefix(p.expected)))
            }
            pending[connection] = p
        }
        return nil
    }
}

/// An ATT Handle Value Notification (0x1B) or Indication (0x1D).
public struct ATTNotification: Equatable {
    public let handle: UInt16
    public let value: [UInt8]

    public init?(cid: UInt16, payload: [UInt8]) {
        guard cid == 0x0004, payload.count >= 3, payload[0] == 0x1B || payload[0] == 0x1D else { return nil }
        handle = UInt16(payload[1]) | UInt16(payload[2]) << 8
        value = Array(payload[3...])
    }
}
