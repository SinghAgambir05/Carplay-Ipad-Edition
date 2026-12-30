import Foundation

/// One H.264 access unit in AVCC form (4-byte big-endian length before every NAL unit).
struct AccessUnit {
    var sps: Data?
    var pps: Data?
    var isKeyframe: Bool
    /// Leading parameter sets, SEI and delimiters are sliced off without copying the picture data.
    var pictureData: Data
}

enum H264 {
    enum NALType {
        static let slice: UInt8 = 1, idr: UInt8 = 5, sei: UInt8 = 6, sps: UInt8 = 7, pps: UInt8 = 8
        static let delimiter: UInt8 = 9, filler: UInt8 = 12
    }

    /// Validates an AVCC buffer and splits off its parameter sets. Nil if a length runs past the end.
    static func parseAVCC(_ data: Data) -> AccessUnit? {
        var unit = AccessUnit(sps: nil, pps: nil, isKeyframe: false, pictureData: Data())
        var firstPicture: Int?
        var valid = true
        data.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            var i = 0
            while i < p.count {
                guard i + 4 < p.count else { valid = false; return }
                let length = Int(p[i]) << 24 | Int(p[i + 1]) << 16 | Int(p[i + 2]) << 8 | Int(p[i + 3])
                guard length > 0, length <= p.count - i - 4 else { valid = false; return }
                let nal = (i + 4)..<(i + 4 + length)
                switch p[i + 4] & 0x1f {
                case NALType.sps: unit.sps = Data(p[nal])
                case NALType.pps: unit.pps = Data(p[nal])
                case NALType.idr:
                    unit.isKeyframe = true
                    firstPicture = firstPicture ?? i
                case NALType.slice: firstPicture = firstPicture ?? i
                default: break
                }
                i = nal.upperBound
            }
        }
        guard valid, !data.isEmpty else { return nil }
        if let first = firstPicture { unit.pictureData = data[(data.startIndex + first)...] }
        return unit
    }

    /// Rewrites one complete Annex-B access unit as AVCC. When every start code is 4 bytes the lengths are written
    /// over them in place, with no copy. 3-byte start codes have no room for a length, so those force a rebuild.
    static func convertAnnexBToAVCC(_ data: inout Data) -> Bool {
        var codes: [(start: Int, payload: Int)] = []
        data.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            var i = 0
            while i + 3 < p.count {
                if p[i + 2] > 1 { i += 3; continue }
                if p[i] == 0, p[i + 1] == 0, p[i + 2] == 1 {
                    let four = i > 0 && p[i - 1] == 0 && i - 1 >= (codes.last?.payload ?? 0)
                    codes.append((four ? i - 1 : i, i + 3))
                    i += 3
                } else {
                    i += 1
                }
            }
        }
        guard let first = codes.first, first.start == 0 else { return false }
        let count = data.count
        func end(_ k: Int) -> Int { return k + 1 < codes.count ? codes[k + 1].start : count }
        if codes.allSatisfy({ $0.payload - $0.start == 4 }) {
            data.withUnsafeMutableBytes { (p: UnsafeMutableRawBufferPointer) in
                for (k, code) in codes.enumerated() {
                    let length = end(k) - code.payload
                    for i in 0..<4 { p[code.start + i] = UInt8(length >> (24 - 8 * i) & 0xff) }
                }
            }
        } else {
            var out = Data(capacity: count + codes.count)
            for (k, code) in codes.enumerated() {
                out.appendNAL(data[(data.startIndex + code.payload)..<(data.startIndex + end(k))])
            }
            data = out
        }
        return true
    }
}

private extension Data {
    mutating func appendNAL<C: Collection>(_ nal: C) where C.Element == UInt8 {
        let n = nal.count
        append(contentsOf: [UInt8(n >> 24 & 0xff), UInt8(n >> 16 & 0xff), UInt8(n >> 8 & 0xff), UInt8(n & 0xff)])
        append(contentsOf: nal)
    }
}

/// Splits a raw Annex-B byte stream (what `ffmpeg -f h264` sends) into AVCC access units.
/// A raw stream has no frame lengths, so a frame is only known to be complete when the next one starts:
/// this path adds one frame of latency that the framed CarLink video channel does not have.
final class AnnexBAssembler {
    private static let maxNAL = 4 << 20
    private var buffer = [UInt8]()
    private var scan = 0
    private var nalStart: Int?
    private var unit = Data()
    private var hasPicture = false

    func append(_ chunk: Data, emit: (Data) -> Void) {
        buffer.append(contentsOf: chunk)
        while let code = nextStartCode() {
            let header = code + 3
            closeNAL(at: code > (nalStart ?? 0) && buffer[code - 1] == 0 ? code - 1 : code)
            let type = buffer[header] & 0x1f
            let isPicture = type == H264.NALType.slice || type == H264.NALType.idr
            // first_mb_in_slice is ue(v): a leading 1 bit means zero, so this slice starts a new picture.
            let startsUnit = isPicture ? buffer[header + 1] & 0x80 != 0 : (6...9).contains(type)
            if hasPicture && startsUnit { flush(emit) }
            hasPicture = hasPicture || isPicture
            nalStart = header
            scan = header
        }
        let consumed = nalStart ?? scan
        buffer.removeFirst(consumed)
        scan -= consumed
        if nalStart != nil { nalStart = 0 }
        if buffer.count > AnnexBAssembler.maxNAL { reset() }
    }

    /// Emits the last frame once the stream has ended.
    func finish(emit: (Data) -> Void) {
        closeNAL(at: buffer.count)
        if hasPicture { flush(emit) }
        reset()
    }

    private func reset() {
        buffer = []
        scan = 0
        nalStart = nil
        unit = Data()
        hasPicture = false
    }

    private func flush(_ emit: (Data) -> Void) {
        emit(unit)
        unit = Data()
        hasPicture = false
    }

    private func closeNAL(at end: Int) {
        guard let start = nalStart, end > start else { return }
        let type = buffer[start] & 0x1f
        if type != H264.NALType.delimiter && type != H264.NALType.filler { unit.appendNAL(buffer[start..<end]) }
        nalStart = nil
    }

    /// Finds 00 00 01 with at least two bytes after it (NAL header and first slice byte).
    private func nextStartCode() -> Int? {
        let found: Int? = buffer.withUnsafeBufferPointer { p in
            var i = scan
            while i + 4 < p.count {
                if p[i + 2] > 1 { i += 3 } else if p[i] == 0 && p[i + 1] == 0 && p[i + 2] == 1 { return i } else { i += 1 }
            }
            return nil
        }
        if found == nil { scan = max(scan, buffer.count - 4) }
        return found
    }
}
