import CSpeex

/// Decodes the A1513's 20 ms Speex wideband frames to 16 kHz mono Int16 PCM.
final class SpeexDecoder {
    private let state: OpaquePointer
    let frameSize: Int

    init?() {
        guard let s = cspeex_wb_create() else { return nil }
        state = s
        frameSize = Int(cspeex_frame_size(s))
    }

    deinit { cspeex_destroy(state) }

    func decode(_ frame: [UInt8]) -> [Int16] {
        var out = [Int16](repeating: 0, count: frameSize)
        let rc = frame.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                cspeex_decode(state, src.baseAddress, Int32(frame.count), dst.baseAddress)
            }
        }
        return rc == 0 ? out : [Int16](repeating: 0, count: frameSize)
    }

    /// Packet-loss concealment for one missing frame.
    func conceal() -> [Int16] {
        var out = [Int16](repeating: 0, count: frameSize)
        _ = out.withUnsafeMutableBufferPointer { cspeex_decode(state, nil, 0, $0.baseAddress) }
        return out
    }
}
