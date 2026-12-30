import AVFoundation
import UIKit

extension Notification.Name {
    static let receiverChanged = Notification.Name("CarLinkPad.receiverChanged")
}

/// Connects the network, video, audio and touch modules. Its own state lives on the main thread.
final class ReceiverController: ReceiverServerDelegate {
    let telemetry = Telemetry()
    let videoView = VideoView()
    let pin = PairingPIN()
    let wifi = WiFiMonitor()
    let bonjour = BonjourAdvertiser()
    private let store = DevicePairingStore()
    private let server: ReceiverServer
    private let decoder: H264StreamDecoder
    private let audio = CarAudioEngine()
    private let feed = TestFeedGenerator()
    private let defaults = UserDefaults.standard

    private(set) var linkState = LinkState.stopped
    private(set) var isFeedRunning = false
    private(set) var feedError: String?
    private(set) var videoSize: CGSize
    /// The size touches are reported in; a sender may pick a preset other than the one on the dashboard.
    private(set) var touchPreset: DisplayPreset
    private(set) var pinText: String

    init() {
        let preset = DisplayPreset(rawValue: UserDefaults.standard.integer(forKey: "preset")) ?? .p720
        touchPreset = preset
        videoSize = CGSize(width: preset.width, height: preset.height)
        pinText = pin.value
        server = ReceiverServer(store: store, pin: pin)
        decoder = H264StreamDecoder(layer: videoView.displayLayer, telemetry: telemetry)

        server.delegate = self
        pin.onChange = { [weak self] value in
            DispatchQueue.main.async {
                self?.pinText = value
                self?.changed()
            }
        }
        decoder.onNeedsKeyframe = { [weak self] in
            self?.server.requestKeyframe()
            self?.feed.requestKeyframe()
        }
        decoder.onVideoSize = { [weak self] size in
            self?.videoSize = size
            self?.changed()
        }
        audio.onMicrophone = { [weak self] in self?.server.sendMicrophone($0) }
        feed.onAccessUnit = { [weak self] in self?.decoder.decode($0) }
        feed.onTouchLatency = { [weak self] in self?.telemetry.measured(touchLatency: $0) }
        wifi.onChange = { [weak self] in self?.changed() }
        bonjour.onChange = { [weak self] in self?.changed() }
        wifi.start()

        // iOS closes listening sockets of suspended apps, so shut down cleanly and start again on return.
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(enterBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(enterForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
        start()
    }

    private func changed() { NotificationCenter.default.post(name: .receiverChanged, object: self) }

    // MARK: Settings

    var preset: DisplayPreset {
        get { return DisplayPreset(rawValue: defaults.integer(forKey: "preset")) ?? .p720 }
        set {
            defaults.set(newValue.rawValue, forKey: "preset")
            restart()
        }
    }

    var isLoopback: Bool {
        get { return defaults.bool(forKey: "loopback") }
        set {
            defaults.set(newValue, forKey: "loopback")
            restart()
        }
    }

    var credentialStatus: String {
        do {
            _ = try BundleCredentials()
            return "MFi credentials loaded"
        } catch {
            return "\(error)"
        }
    }

    var ffmpegCommand: String {
        return "ffmpeg -re -f lavfi -i testsrc2=size=\(preset.width)x\(preset.height):rate=60 -c:v libx264 -preset ultrafast "
            + "-tune zerolatency -profile:v baseline -pix_fmt yuv420p -b:v 8M -maxrate 8M -bufsize 1M -g 60 -f h264 "
            + "\"tcp://\(wifi.address ?? "IPAD_IP"):\(ReceiverPorts().rawVideo)?tcp_nodelay=1\""
    }

    func forgetPairings() {
        store.forgetAll()
        restart()
    }

    // MARK: Lifecycle

    private func start() {
        let info = ReceiverInfo(name: UIDevice.current.name, deviceID: store.identifier,
                                publicKey: Curve25519.ed25519PublicKey(seed: store.signingSeed),
                                preset: preset, requiresPairing: !isLoopback)
        server.start(info)
        bonjour.start(info)
        changed()
    }

    private func restart() {
        stopLocalFeed()
        start()
    }

    @objc private func enterBackground() {
        stopLocalFeed()
        server.stop()
        bonjour.stop()
    }

    @objc private func enterForeground() { start() }

    // MARK: Streaming

    var isStreaming: Bool {
        switch linkState {
        case .streaming, .rawStream: return true
        default: return isFeedRunning
        }
    }

    func startLocalFeed() {
        guard isLoopback, !isStreaming else { return }
        isFeedRunning = true
        feedError = nil
        prepareVideo(preset)
        feed.start(preset) { [weak self] status in
            guard let self = self, status != noErr else { return }
            self.isFeedRunning = false
            self.feedError = "The hardware encoder refused to start (\(status))"
            self.changed()
        }
        changed()
    }

    private func stopLocalFeed() {
        guard isFeedRunning else { return }
        isFeedRunning = false
        feed.stop()
        changed()
    }

    /// Called when the user leaves the display screen.
    func disconnect() {
        stopLocalFeed()
        server.dropSession()
    }

    func send(_ report: TouchReport, isMove: Bool) {
        if isFeedRunning { feed.touch(report) } else { server.send(report, isMove: isMove) }
    }

    private func prepareVideo(_ preset: DisplayPreset) {
        touchPreset = preset
        videoSize = CGSize(width: preset.width, height: preset.height)
        telemetry.reset()
        decoder.reset()
    }

    // MARK: ReceiverServerDelegate (network queue)

    func server(_ server: ReceiverServer, didChange state: LinkState) {
        if case .rawStream = state {
            telemetry.reset()
            decoder.reset()
        }
        DispatchQueue.main.async {
            self.linkState = state
            switch state {
            case .connected, .streaming, .rawStream: self.stopLocalFeed()   // a real sender takes over
            default: break
            }
            self.changed()
        }
    }

    func server(_ server: ReceiverServer, didStart session: SessionDescription) {
        telemetry.reset()
        decoder.reset()
        audio.start()
        DispatchQueue.main.async {
            self.touchPreset = session.preset
            self.changed()
        }
    }

    func server(_ server: ReceiverServer, didReceiveVideo data: Data, isAnnexB: Bool) { decoder.decode(data, isAnnexB: isAnnexB) }
    func server(_ server: ReceiverServer, didReceiveAudio frame: StreamFrame) { audio.play(frame) }
    func server(_ server: ReceiverServer, didLoseVideoFrames count: Int) { telemetry.frameDropped(count) }
    func server(_ server: ReceiverServer, didSetVolume decibels: Float) { audio.setVolume(decibels: decibels) }
    func server(_ server: ReceiverServer, didSetMicrophone enabled: Bool) {
        guard enabled else { return audio.setMicrophone(false) }
        AVAudioSession.sharedInstance().requestRecordPermission { granted in
            if granted { self.audio.setMicrophone(true) }
        }
    }
    func serverDidEndSession(_ server: ReceiverServer) { audio.stop() }
}
