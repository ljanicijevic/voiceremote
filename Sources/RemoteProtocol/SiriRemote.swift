import Foundation

/// Wire protocol of the 1st-generation Siri Remote (A1513 / A1962).
/// Everything arrives as notifications on ATT handle 0x0023; length and byte 0 tell them apart.
/// Sources: github.com/The1TrueJoe/siri-remote PROTOCOL.md, github.com/mmmmmmarcus/VibeRemote.
public enum SiriRemote {
    public static let inputHandle: UInt16 = 0x0023
    /// Value lengths the remote sends on 0x0023. Anything else is not ours.
    public static let frameLengths: Set<Int> = [2, 13, 20, 82, 101]

    public struct Buttons: OptionSet, Hashable, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let tv        = Buttons(rawValue: 0x01)
        public static let volumeUp  = Buttons(rawValue: 0x02)
        public static let volumeDown = Buttons(rawValue: 0x04)
        public static let playPause = Buttons(rawValue: 0x08)
        public static let siri      = Buttons(rawValue: 0x10)
        public static let menu      = Buttons(rawValue: 0x20)
        public static let click     = Buttons(rawValue: 0x80)
    }

    public struct Finger: Equatable, Sendable {
        /// Roughly 0...100 left to right.
        public let x: Double
        /// Roughly 0...100 bottom to top.
        public let y: Double
        public let pressure: Int
    }

    public enum Frame: Equatable, Sendable {
        case buttons(Buttons)
        case touch([Finger], Buttons)
        /// A1513: one 20 ms Speex wideband frame. `streamTime` advances by 0.02 per frame.
        case speex(frame: [UInt8], buttons: Buttons, streamTime: Float)
        /// A1962: one 20 ms Opus frame.
        case opus(frame: [UInt8], buttons: Buttons)
        case voiceEnd
        case unknown([UInt8])
    }

    public static func parse(_ v: [UInt8]) -> Frame {
        switch v.count {
        case 2 where v[0] == 0x00:
            return .buttons(Buttons(rawValue: v[1]))
        case 2 where v[0] == 0x10:
            return .voiceEnd
        case 13, 20:
            let count = min(Int(v[0]), (v.count - 6) / 7)
            var fingers: [Finger] = []
            for i in 0..<count {
                let f = Array(v[(6 + i * 7)..<(13 + i * 7)])
                let x = (Double(f[0]) + 255 * Double(f[1] & 7) - 230) / 15
                let y = Double((f[2] & 0x80) != 0 ? Int(f[2]) : Int(f[2]) + 255) - 188
                fingers.append(Finger(x: x, y: y, pressure: Int(f[5])))
            }
            return .touch(fingers, Buttons(rawValue: v[1]))
        case 82 where v[0] == 0x10:
            // [0x10][buttons][70-byte Speex][len u16 = 70][4 bytes][f32 LE stream time]
            let len = Int(v[72]) | Int(v[73]) << 8
            guard len > 0, len <= 70 else { return .unknown(v) }
            let t = UInt32(v[78]) | UInt32(v[79]) << 8 | UInt32(v[80]) << 16 | UInt32(v[81]) << 24
            return .speex(frame: Array(v[2..<(2 + len)]), buttons: Buttons(rawValue: v[1]), streamTime: Float(bitPattern: t))
        case 101 where v[0] == 0x10:
            // [0x10][buttons][level u16][seq u16][len][Opus...]
            let len = Int(v[6])
            guard len > 0, 7 + len <= v.count else { return .unknown(v) }
            return .opus(frame: Array(v[7..<(7 + len)]), buttons: Buttons(rawValue: v[1]))
        default:
            return .unknown(v)
        }
    }
}
