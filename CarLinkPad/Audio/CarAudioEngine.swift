import AVFoundation

/// Plays the media and navigation streams through separate player nodes and captures the microphone.
final class CarAudioEngine {
    private final class Channel {
        var node = AVAudioPlayerNode()
        var code: AudioFormatCode?
        var policy = JitterPolicy()
        /// Bumped on every reset so that completions from discarded buffers are ignored.
        var epoch = 0
    }
    private static let duckedVolume: Float = 0.2

    /// 16 kHz mono s16le, called on the audio tap's thread.
    var onMicrophone: ((Data) -> Void)?

    private let queue = DispatchQueue(label: "carlink.audio", qos: .userInteractive)
    private var engine = AVAudioEngine()
    private let media = Channel(), navigation = Channel()
    private var isActive = false
    private var wantsMicrophone = false
    private var hasTap = false
    private var volume: Float = 1
    private var duckTarget: Float = 1
    private var rampTimer: DispatchSourceTimer?

    init() {
        attachNodes()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(interrupted(_:)), name: AVAudioSession.interruptionNotification, object: nil)
        center.addObserver(self, selector: #selector(servicesReset), name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        center.addObserver(self, selector: #selector(configurationChanged(_:)), name: .AVAudioEngineConfigurationChange, object: nil)
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    // MARK: Control

    func start() {
        queue.async {
            self.isActive = true
            self.restart()
        }
    }

    func stop() {
        queue.async {
            guard self.isActive else { return }
            self.isActive = false
            self.wantsMicrophone = false
            self.engine.stop()
            self.updateTap()
            self.resetChannels()
            self.setDucking(false)
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// AirPlay-style volume: 0 dB is full, -30 dB is quiet, -144 is mute.
    func setVolume(decibels: Float) {
        queue.async {
            self.volume = decibels <= -144 ? 0 : min(1, pow(10, decibels / 20))
            self.engine.mainMixerNode.outputVolume = self.volume
        }
    }

    func setMicrophone(_ enabled: Bool) {
        queue.async {
            guard self.wantsMicrophone != enabled else { return }
            self.wantsMicrophone = enabled
            if self.isActive { self.restart() }
        }
    }

    // MARK: Playback

    func play(_ frame: StreamFrame) {
        queue.async {
            guard self.isActive, self.engine.isRunning, let code = AudioFormatCode(rawValue: frame.flags) else { return }
            let isNavigation = frame.kind == .audioNavigation
            let channel = isNavigation ? self.navigation : self.media
            guard let format = AVAudioFormat(standardFormatWithSampleRate: code.sampleRate, channels: AVAudioChannelCount(code.channels)) else { return }
            if channel.code != code {
                self.reset(channel)
                self.engine.connect(channel.node, to: self.engine.mainMixerNode, format: format)
                channel.code = code
            }
            let frames = frame.payload.count / (2 * code.channels)
            guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
                  let planes = buffer.floatChannelData else { return }
            buffer.frameLength = AVAudioFrameCount(PCM.deinterleave(frame.payload, channels: code.channels, capacity: frames,
                                                                    into: (0..<code.channels).map { planes[$0] }))
            let duration = Double(frames) / code.sampleRate
            let action = channel.policy.received(duration)
            if action == .drop { return }
            if isNavigation { self.setDucking(true) }
            let epoch = channel.epoch
            channel.node.scheduleBuffer(buffer, completionCallbackType: .dataConsumed) { [weak self, weak channel] _ in
                self?.queue.async {
                    guard let self = self, let channel = channel, channel.epoch == epoch, channel.policy.played(duration) else { return }
                    if self.engine.isRunning { channel.node.pause() }
                    if isNavigation { self.unduckSoon(epoch) }
                }
            }
            if action == .start { channel.node.play() }
        }
    }

    // MARK: Ducking

    private func unduckSoon(_ epoch: Int) {
        queue.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self = self, !self.navigation.policy.isPlaying else { return }
            self.setDucking(false)
        }
    }

    /// Ramps the media volume over about 200 ms, because a jump is audible as a click.
    private func setDucking(_ ducked: Bool) {
        duckTarget = ducked ? CarAudioEngine.duckedVolume : 1
        guard rampTimer == nil, media.node.volume != duckTarget else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(20))
        timer.setEventHandler { [weak self] in
            guard let self = self else { return }
            let gap = self.duckTarget - self.media.node.volume
            if abs(gap) <= 0.08 {
                self.media.node.volume = self.duckTarget
                self.rampTimer?.cancel()
                self.rampTimer = nil
            } else {
                self.media.node.volume += gap > 0 ? 0.08 : -0.08
            }
        }
        rampTimer = timer
        timer.resume()
    }

    // MARK: Engine

    private func attachNodes() {
        for channel in [media, navigation] {
            engine.attach(channel.node)
            engine.connect(channel.node, to: engine.mainMixerNode, format: AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
            channel.code = .stereo48000
        }
    }

    private func restart() {
        engine.stop()
        resetChannels()
        guard isActive else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP, .mixWithOthers])
            try session.setPreferredSampleRate(48000)
            try session.setPreferredIOBufferDuration(0.005)
            try session.setActive(true)
            updateTap()
            engine.mainMixerNode.outputVolume = volume
            engine.prepare()
            try engine.start()
        } catch {
            NSLog("CarLinkPad audio start failed: %@", error.localizedDescription)
            queue.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self = self, self.isActive, !self.engine.isRunning else { return }
                self.restart()
            }
        }
    }

    private func reset(_ channel: Channel) {
        channel.epoch += 1
        channel.policy.reset()
        channel.node.stop()
    }

    private func resetChannels() {
        reset(media)
        reset(navigation)
    }

    // MARK: Microphone

    /// The engine must be stopped. The input node is only touched when needed, since using it without permission fails.
    private func updateTap() {
        if hasTap {
            engine.inputNode.removeTap(onBus: 0)
            hasTap = false
        }
        guard wantsMicrophone, AVAudioSession.sharedInstance().recordPermission == .granted else { return }
        let input = engine.inputNode
        let source = input.outputFormat(forBus: 0)
        guard source.sampleRate > 0, source.channelCount > 0,
              let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: source, to: target) else { return }
        // iOS may round this up to 100 ms; the taps that avoid it (AVAudioSinkNode) need iOS 13.
        input.installTap(onBus: 0, bufferSize: 1024, format: source) { [weak self] buffer, _ in
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * 16000 / source.sampleRate) + 16
            guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            var supplied = false
            var error: NSError?
            converter.convert(to: output, error: &error) { _, status in
                status.pointee = supplied ? .noDataNow : .haveData
                defer { supplied = true }
                return supplied ? nil : buffer
            }
            guard error == nil, output.frameLength > 0, let samples = output.int16ChannelData else { return }
            self?.onMicrophone?(Data(bytes: samples[0], count: Int(output.frameLength) * 2))
        }
        hasTap = true
    }

    // MARK: System events

    @objc private func interrupted(_ note: Notification) {
        guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
        queue.async { if self.isActive { self.restart() } }
    }

    @objc private func configurationChanged(_ note: Notification) {
        // A headset or Bluetooth speaker came or went, and iOS stopped the engine.
        queue.async {
            guard self.isActive, note.object as? AVAudioEngine === self.engine, !self.engine.isRunning else { return }
            self.restart()
        }
    }

    @objc private func servicesReset() {
        queue.async {
            self.engine = AVAudioEngine()
            self.hasTap = false
            for channel in [self.media, self.navigation] {
                channel.node = AVAudioPlayerNode()
                channel.epoch += 1
                channel.policy.reset()
            }
            self.attachNodes()
            if self.isActive { self.restart() }
        }
    }
}
