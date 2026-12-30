import Foundation

/// Carried in StreamFrame.flags. All audio is interleaved signed 16-bit little-endian PCM.
enum AudioFormatCode: UInt8, CaseIterable {
    case stereo44100 = 0, stereo48000 = 1, mono16000 = 2, mono24000 = 3

    var sampleRate: Double { return [44100, 48000, 16000, 24000][Int(rawValue)] }
    var channels: Int { return rawValue < 2 ? 2 : 1 }
}

enum PCM {
    /// De-interleaves into float planes. Returns the number of frames written per channel.
    static func deinterleave(_ data: Data, channels: Int, capacity: Int, into planes: [UnsafeMutablePointer<Float>]) -> Int {
        let frames = min(data.count / (2 * channels), capacity)
        data.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
            for frame in 0..<frames {
                for channel in 0..<channels {
                    let i = 2 * (frame * channels + channel)
                    let sample = Int16(bitPattern: UInt16(p[i]) | UInt16(p[i + 1]) << 8)
                    planes[channel][frame] = Float(sample) / 32768
                }
            }
        }
        return frames
    }
}

/// Decides whether to play, hold or drop a packet, so Wi-Fi jitter neither starves nor delays the output.
struct JitterPolicy {
    enum Action: Equatable { case hold, start, play, drop }
    let prebuffer: TimeInterval
    let limit: TimeInterval
    private(set) var queued: TimeInterval = 0
    private(set) var isPlaying = false

    init(prebuffer: TimeInterval = 0.04, limit: TimeInterval = 0.25) {
        self.prebuffer = prebuffer
        self.limit = limit
    }

    mutating func received(_ duration: TimeInterval) -> Action {
        if queued + duration > limit { return .drop }
        queued += duration
        if isPlaying { return .play }
        if queued < prebuffer { return .hold }
        isPlaying = true
        return .start
    }

    /// Returns true when the queue ran dry, meaning the player must pause and prebuffer again.
    mutating func played(_ duration: TimeInterval) -> Bool {
        queued = max(0, queued - duration)
        guard queued < 0.001, isPlaying else { return false }
        isPlaying = false
        queued = 0
        return true
    }

    mutating func reset() {
        queued = 0
        isPlaying = false
    }
}
