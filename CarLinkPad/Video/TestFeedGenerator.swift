import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Encodes a live 60 fps H.264 pattern on the iPad itself: a sweeping bar, plus a square under your finger.
/// Its output goes through the same decoder path as network video.
final class TestFeedGenerator {
    var onAccessUnit: ((Data) -> Void)?
    /// Time from a touch event until the first encoded frame that shows it was ready for the decoder.
    var onTouchLatency: ((TimeInterval) -> Void)?

    private let queue = DispatchQueue(label: "carlink.testfeed", qos: .userInteractive)
    private var session: VTCompressionSession?
    private var timer: DispatchSourceTimer?
    private var frame = 0
    private var forceKeyframe = false
    private var finger: (x: Int, y: Int)?
    private var touchedAt: TimeInterval?

    func start(_ preset: DisplayPreset, completion: @escaping (OSStatus) -> Void) {
        queue.async {
            self.stopLocked()
            let status = self.makeSession(preset)
            if status == noErr {
                let timer = DispatchSource.makeTimerSource(flags: .strict, queue: self.queue)
                timer.schedule(deadline: .now(), repeating: 1.0 / Double(preset.fps), leeway: .microseconds(500))
                timer.setEventHandler { [weak self] in self?.encodeFrame(preset) }
                self.timer = timer
                timer.resume()
            }
            DispatchQueue.main.async { completion(status) }
        }
    }

    func stop() { queue.async { self.stopLocked() } }
    func requestKeyframe() { queue.async { self.forceKeyframe = true } }

    func touch(_ report: TouchReport) {
        let now = ProcessInfo.processInfo.systemUptime
        queue.async {
            let contact = report.contacts.first { $0.isDown }
            self.finger = contact.map { (Int($0.x), Int($0.y)) }
            if contact != nil && self.touchedAt == nil { self.touchedAt = now }
        }
    }

    private func stopLocked() {
        timer?.cancel()
        timer = nil
        if let session = session {
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(session)
        }
        session = nil
        frame = 0
        finger = nil
        touchedAt = nil
    }

    private func makeSession(_ preset: DisplayPreset) -> OSStatus {
        let source: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey: preset.width, kCVPixelBufferHeightKey: preset.height,
            kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()]
        var created: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault, width: Int32(preset.width), height: Int32(preset.height), codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil, imageBufferAttributes: source as CFDictionary, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &created)
        guard status == noErr, let session = created else { return status }
        let properties: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_Baseline_AutoLevel,
            kVTCompressionPropertyKey_ExpectedFrameRate: preset.fps,
            kVTCompressionPropertyKey_MaxKeyFrameInterval: preset.fps * 2,
            kVTCompressionPropertyKey_AverageBitRate: 8_000_000]
        let set = VTSessionSetProperties(session, propertyDictionary: properties as CFDictionary)
        guard set == noErr else { return set }
        self.session = session
        return VTCompressionSessionPrepareToEncodeFrames(session)
    }

    private func encodeFrame(_ preset: DisplayPreset) {
        guard let session = session, let pool = VTCompressionSessionGetPixelBufferPool(session) else { return }
        var created: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &created) == kCVReturnSuccess, let pixels = created else { return }
        draw(into: pixels)
        let touched = touchedAt
        touchedAt = nil
        let options = forceKeyframe ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        forceKeyframe = false
        let time = CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(preset.fps))
        frame += 1
        VTCompressionSessionEncodeFrame(session, imageBuffer: pixels, presentationTimeStamp: time, duration: .invalid,
                                        frameProperties: options, infoFlagsOut: nil) { [weak self] status, _, sample in
            guard status == noErr, let sample = sample, let unit = TestFeedGenerator.accessUnit(from: sample) else { return }
            self?.onAccessUnit?(unit)
            if let touched = touched { self?.onTouchLatency?(ProcessInfo.processInfo.systemUptime - touched) }
        }
    }

    private func draw(into pixels: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(pixels, [])
        defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
        guard let luma = CVPixelBufferGetBaseAddressOfPlane(pixels, 0), let chroma = CVPixelBufferGetBaseAddressOfPlane(pixels, 1) else { return }
        let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(pixels, 0)
        memset(luma, 0x28, stride * height)
        memset(chroma, 0x80, CVPixelBufferGetBytesPerRowOfPlane(pixels, 1) * CVPixelBufferGetHeightOfPlane(pixels, 1))
        func fill(x: Int, y: Int, width w: Int, height h: Int, value: Int32) {
            let left = max(0, x), right = min(width, x + w)
            guard left < right else { return }
            for row in max(0, y)..<max(max(0, y), min(height, y + h)) { memset(luma + row * stride + left, value, right - left) }
        }
        for x in Swift.stride(from: 0, to: width, by: 128) { fill(x: x, y: 0, width: 2, height: height, value: 0x40) }
        // 8 pixels per frame: at a steady 60 fps the bar glides, and any dropped frame is a visible jump.
        fill(x: frame * 8 % width, y: 0, width: 24, height: height, value: 0xEB)
        if let finger = finger { fill(x: finger.x - 40, y: finger.y - 40, width: 80, height: 80, value: 0xB0) }
    }

    /// Copies the encoder's AVCC output, putting SPS and PPS in front of keyframes like a network sender does.
    private static func accessUnit(from sample: CMSampleBuffer) -> Data? {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        var out = Data()
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        let isKeyframe = !(attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
        if isKeyframe, let format = CMSampleBufferGetFormatDescription(sample) {
            for index in 0..<2 {
                var pointer: UnsafePointer<UInt8>?
                var size = 0
                guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    format, parameterSetIndex: index, parameterSetPointerOut: &pointer, parameterSetSizeOut: &size,
                    parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let set = pointer else { return nil }
                out.append(contentsOf: [0, 0, UInt8(size >> 8), UInt8(size & 0xff)])
                out.append(set, count: size)
            }
        }
        let offset = out.count, length = CMBlockBufferGetDataLength(block)
        out.count += length
        let status = out.withUnsafeMutableBytes { (p: UnsafeMutableRawBufferPointer) -> OSStatus in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: p.baseAddress! + offset)
        }
        return status == kCMBlockBufferNoErr ? out : nil
    }
}
