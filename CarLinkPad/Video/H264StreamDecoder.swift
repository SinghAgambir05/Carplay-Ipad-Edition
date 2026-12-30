import AVFoundation
import CoreMedia
import VideoToolbox

/// Feeds compressed H.264 to an AVSampleBufferDisplayLayer, which decodes in hardware and displays the result
/// without the app ever touching a decoded pixel.
final class H264StreamDecoder {
    private let layer: AVSampleBufferDisplayLayer
    private let telemetry: Telemetry
    private let queue = DispatchQueue(label: "carlink.video", qos: .userInteractive)
    private var format: CMVideoFormatDescription?
    private var sps = Data(), pps = Data()
    private var awaitingKeyframe = true
    private var notReadyStreak = 0
    private var lastKeyframeRequest: TimeInterval = 0

    /// Called on the video queue when the sender must produce an IDR frame.
    var onNeedsKeyframe: (() -> Void)?
    /// Called on the main queue with the cropped picture size.
    var onVideoSize: ((CGSize) -> Void)?

    init(layer: AVSampleBufferDisplayLayer, telemetry: Telemetry) {
        self.layer = layer
        self.telemetry = telemetry
        layer.videoGravity = .resizeAspect
        NotificationCenter.default.addObserver(self, selector: #selector(failedToDecode(_:)),
                                               name: .AVSampleBufferDisplayLayerFailedToDecode, object: layer)
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    /// Takes one complete access unit, Annex-B or AVCC.
    func decode(_ data: Data, isAnnexB: Bool = false) {
        queue.async {
            var data = data
            self.telemetry.received(data.count)
            if isAnnexB && !H264.convertAnnexBToAVCC(&data) { return self.telemetry.frameDropped() }
            guard let unit = H264.parseAVCC(data) else { return self.telemetry.frameDropped() }
            self.enqueue(unit)
        }
    }

    /// Clears the picture and waits for a new keyframe, for example when a new sender connects.
    func reset() {
        queue.async {
            self.layer.flushAndRemoveImage()
            self.format = nil
            self.sps = Data()
            self.pps = Data()
            self.awaitingKeyframe = true
            self.lastKeyframeRequest = 0
        }
    }

    @objc private func failedToDecode(_ note: Notification) {
        queue.async { self.recover() }
    }

    private func recover() {
        layer.flush()
        awaitingKeyframe = true
        notReadyStreak = 0
        telemetry.recovered()
        requestKeyframe()
    }

    private func requestKeyframe() {
        // One request per half second is enough: the reply takes a round trip and an encoded frame.
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastKeyframeRequest > 0.5 else { return }
        lastKeyframeRequest = now
        onNeedsKeyframe?()
    }

    private func enqueue(_ unit: AccessUnit) {
        updateFormat(sps: unit.sps, pps: unit.pps)
        guard !unit.pictureData.isEmpty else { return }   // parameter sets on their own
        if layer.status == .failed { recover() }
        if #available(iOS 14.0, *), layer.requiresFlushToResumeDecoding { recover() }
        if unit.isKeyframe { awaitingKeyframe = false }
        guard !awaitingKeyframe, let format = format else {
            // A P-frame without its reference would only show smearing.
            awaitingKeyframe = true
            telemetry.frameDropped()
            return requestKeyframe()
        }
        guard let sample = makeSampleBuffer(unit, format: format) else {
            awaitingKeyframe = true
            telemetry.frameDropped()
            return requestKeyframe()
        }
        layer.enqueue(sample)
        telemetry.frameEnqueued()
        // A layer that stays full for half a second is stuck, although it does not report .failed.
        notReadyStreak = layer.isReadyForMoreMediaData ? 0 : notReadyStreak + 1
        if notReadyStreak > 30 { recover() }
    }

    private func updateFormat(sps newSPS: Data?, pps newPPS: Data?) {
        guard newSPS != nil || newPPS != nil else { return }
        let nextSPS = newSPS ?? sps, nextPPS = newPPS ?? pps
        guard nextSPS != sps || nextPPS != pps || format == nil else { return }
        sps = nextSPS
        pps = nextPPS
        guard !sps.isEmpty, !pps.isEmpty else { return }
        var created: CMVideoFormatDescription?
        let spsBytes = [UInt8](sps), ppsBytes = [UInt8](pps)
        let status: OSStatus = spsBytes.withUnsafeBufferPointer { s in
            ppsBytes.withUnsafeBufferPointer { p in
                let pointers = [s.baseAddress!, p.baseAddress!]
                let sizes = [s.count, p.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: 2, parameterSetPointers: pointers,
                    parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &created)
            }
        }
        format = status == noErr ? created : nil
        guard let format = format else { return }
        let size = CMVideoFormatDescriptionGetPresentationDimensions(format, usePixelAspectRatio: true, useCleanAperture: true)
        DispatchQueue.main.async { self.onVideoSize?(size) }
    }

    private func makeSampleBuffer(_ unit: AccessUnit, format: CMVideoFormatDescription) -> CMSampleBuffer? {
        // The block buffer points straight at the received bytes and releases them when CoreMedia is done.
        let bytes = unit.pictureData as NSData
        let retained = Unmanaged.passRetained(bytes)
        var source = CMBlockBufferCustomBlockSource(
            version: kCMBlockBufferCustomBlockSourceVersion, AllocateBlock: nil,
            FreeBlock: { refCon, _, _ in
                if let refCon = refCon { Unmanaged<NSData>.fromOpaque(refCon).release() }
            },
            refCon: retained.toOpaque())
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: UnsafeMutableRawPointer(mutating: bytes.bytes), blockLength: bytes.length,
            blockAllocator: kCFAllocatorNull, customBlockSource: &source, offsetToData: 0, dataLength: bytes.length,
            flags: 0, blockBufferOut: &block) == kCMBlockBufferNoErr, let data = block else {
            retained.release()
            return nil
        }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var size = bytes.length
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault, dataBuffer: data, formatDescription: format, sampleCount: 1,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size,
            sampleBufferOut: &sample) == noErr, let result = sample else { return nil }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(result, createIfNecessary: true), CFArrayGetCount(attachments) > 0 {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            func set(_ key: CFString, _ value: CFBoolean) {
                CFDictionarySetValue(dictionary, Unmanaged.passUnretained(key).toOpaque(), Unmanaged.passUnretained(value).toOpaque())
            }
            set(kCMSampleAttachmentKey_DisplayImmediately, kCFBooleanTrue)
            set(kCMSampleAttachmentKey_NotSync, unit.isKeyframe ? kCFBooleanFalse : kCFBooleanTrue)
        }
        return result
    }
}
