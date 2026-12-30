import Foundation

/// Framing shared by the video, audio and event sockets. 16-byte big-endian header, then the payload:
/// length u32 | kind u8 | flags u8 | sequence u16 | timestamp in microseconds u64
struct StreamFrame {
    enum Kind: UInt8 {
        case hello = 0
        case videoAVCC = 1, videoAnnexB = 2
        case audioMedia = 16, audioNavigation = 17, microphone = 18
        case hidTouch = 32, requestKeyframe = 33
    }
    static let headerSize = 16
    static let maxPayload = 4 << 20

    var kind: Kind
    var flags: UInt8 = 0
    var sequence: UInt16 = 0
    var timestamp: UInt64 = 0
    var payload = Data()

    init(kind: Kind, flags: UInt8 = 0, sequence: UInt16 = 0, timestamp: UInt64 = 0, payload: Data = Data()) {
        self.kind = kind
        self.flags = flags
        self.sequence = sequence
        self.timestamp = timestamp
        self.payload = payload
    }

    /// Parses a 16-byte header; the caller then reads `length` bytes into `payload`. Nil on a bad peer.
    static func parseHeader(_ data: Data) -> (frame: StreamFrame, length: Int)? {
        let b = [UInt8](data)
        guard b.count == headerSize, let kind = Kind(rawValue: b[4]) else { return nil }
        let length = b[0..<4].reduce(0) { $0 << 8 | Int($1) }
        guard length <= maxPayload else { return nil }
        let frame = StreamFrame(kind: kind, flags: b[5], sequence: UInt16(b[6]) << 8 | UInt16(b[7]),
                                timestamp: b[8..<16].reduce(0) { $0 << 8 | UInt64($1) })
        return (frame, length)
    }

    var encoded: Data {
        var out = Data(capacity: StreamFrame.headerSize + payload.count)
        for shift in [24, 16, 8, 0] { out.append(UInt8(payload.count >> shift & 0xff)) }
        out.append(contentsOf: [kind.rawValue, flags, UInt8(sequence >> 8), UInt8(sequence & 0xff)])
        for shift: UInt64 in [56, 48, 40, 32, 24, 16, 8, 0] { out.append(UInt8(timestamp >> shift & 0xff)) }
        out.append(payload)
        return out
    }
}
