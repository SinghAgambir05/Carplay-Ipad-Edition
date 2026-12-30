// SPDX-License-Identifier: GPL-3.0-or-later
// Minimal iOS 12 receiver UI for the backported TDS Car Kit engine. Replaces the original iPhone-companion
// view controller (which used iOS 13-16-only UIKit: UIScene, UIButton.Configuration, UIMenu, SF Symbols,
// sheet presentation). The streaming engine (NativeReceiver and below) is tds-car-kit's, unchanged.
import AVFoundation
import Network
import UIKit

final class ReceiverViewController: UIViewController {
    private let receiver = NativeReceiver()
    private let videoSurface = H264Surface()
    private var identity: AccessoryIdentity?
    private var directMode = DirectH264Listener()
    private var running = false
    private var displayedVideo = false

    private let statusLabel = make(size: 20, weight: .semibold)
    private let addressLabel = make(size: 15, color: UIColor(white: 0.68, alpha: 1))
    private let logLabel = make(size: 12, color: UIColor(white: 0.6, alpha: 1))
    private let resolution = UISegmentedControl(items: ["1280×720", "1024×600"])
    private let directSwitch = UISwitch()
    private let startButton = button("Start CarPlay display", filled: true)
    private let fullscreenButton = button("Full screen")
    private var logLines: [String] = []

    private static let charcoal = UIColor(red: 0x11/255, green: 0x13/255, blue: 0x18/255, alpha: 1)
    private static let cyan = UIColor(red: 0.20, green: 0.84, blue: 0.95, alpha: 1)

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .landscape }
    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }
    override var prefersStatusBarHidden: Bool { running && displayedVideo }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Self.charcoal
        videoSurface.backgroundColor = .black
        videoSurface.isHidden = true
        videoSurface.onTouch = { [weak self] point, down in
            self?.receiver.touch(x: UInt16(clamping: Int(point.x)), y: UInt16(clamping: Int(point.y)), down: down)
        }
        videoSurface.onLog = { [weak self] in self?.log($0) }
        directMode.onUnit = { [weak self] unit in
            DispatchQueue.main.async {
                guard let self = self, self.running else { return }
                try? self.videoSurface.enqueue(accessUnit: unit)
                self.revealVideo("Receiving test video")
            }
        }
        directMode.onLog = { [weak self] in self?.log($0) }

        resolution.selectedSegmentIndex = 0
        resolution.tintColor = Self.cyan
        directSwitch.onTintColor = Self.cyan
        directSwitch.addTarget(self, action: #selector(toggleDirect), for: .valueChanged)
        startButton.addTarget(self, action: #selector(toggleStart), for: .touchUpInside)
        fullscreenButton.addTarget(self, action: #selector(enterFullscreen), for: .touchUpInside)
        fullscreenButton.isHidden = true

        let directRow = UIStackView(arrangedSubviews: [make("Direct TCP H.264 test (no pairing)", size: 15), directSwitch])
        directRow.alignment = .center
        let panel = UIStackView(arrangedSubviews: [
            make("TDS Car Kit — iPad receiver", size: 30, weight: .bold),
            statusLabel, addressLabel, resolution, directRow, startButton, fullscreenButton, logLabel])
        panel.axis = .vertical
        panel.spacing = 14
        panel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(videoSurface)
        view.addSubview(panel)
        videoSurface.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            panel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            panel.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 32),
            panel.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -32),
            videoSurface.topAnchor.constraint(equalTo: view.topAnchor),
            videoSurface.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            videoSurface.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            videoSurface.trailingAnchor.constraint(equalTo: view.trailingAnchor)])
        loadIdentity()
    }

    private func loadIdentity() {
        guard let folder = Bundle.main.resourceURL?.appendingPathComponent("Identity") else { return }
        do {
            identity = try AccessoryIdentity(certificateChain: Data(contentsOf: folder.appendingPathComponent("certificate.p7b")),
                leafCertificate: Data(contentsOf: folder.appendingPathComponent("leaf.cer")),
                privateKeyX963: Data(contentsOf: folder.appendingPathComponent("private.x963")))
            statusLabel.text = "Ready — waiting for your iPhone"
        } catch {
            statusLabel.text = "Accessory identity missing — use Direct TCP test mode"
            log("Add certificate.p7b, leaf.cer and private.x963 to .local/Identity before building to enable pairing.")
        }
    }

    @objc private func toggleDirect() {
        guard !running else { return }
        statusLabel.text = directSwitch.isOn ? "Direct TCP test mode" : (identity == nil ? "Accessory identity missing" : "Ready — waiting for your iPhone")
        startButton.setTitle(directSwitch.isOn ? "Start test listener" : "Start CarPlay display", for: .normal)
    }

    @objc private func toggleStart() {
        running ? stop() : start()
    }

    private func start() {
        let (width, height) = resolution.selectedSegmentIndex == 0 ? (1280, 720) : (1024, 600)
        videoSurface.reset()
        displayedVideo = false
        if directSwitch.isOn {
            directMode.start(port: 7010)
            running = true
            addressLabel.text = "Send H.264 to \(ipAddress()):7010 over TCP"
            statusLabel.text = "Listening for a raw H.264 stream"
        } else {
            guard let identity = identity else { statusLabel.text = "Cannot pair without accessory identity"; return }
            var config = ReceiverConfiguration(name: UIDevice.current.name,
                                               address: ipAddress(), ssid: "", password: "",
                                               deviceID: ReceiverConfiguration.persistentDeviceID())
            config.width = width
            config.height = height
            config.audioEnabled = true
            receiver.onLog = { [weak self] in self?.log($0) }
            receiver.onListening = { [weak self] port in
                DispatchQueue.main.async { self?.addressLabel.text = "\(self?.ipAddress() ?? "")  ·  port \(port)" }
            }
            receiver.onVideo = { [weak self] data in
                DispatchQueue.main.async {
                    guard let self = self, self.running else { return }
                    try? self.videoSurface.enqueue(accessUnit: data)
                    self.revealVideo("Receiving CarPlay video")
                }
            }
            receiver.onFailure = { [weak self] in DispatchQueue.main.async { self?.stop() } }
            receiver.start(configuration: config, identity: identity)
            running = true
            statusLabel.text = "Advertising over Bonjour — open TDS Car Kit on your iPhone"
        }
        startButton.setTitle("Stop", for: .normal)
        resolution.isEnabled = false
        directSwitch.isEnabled = false
        UIApplication.shared.isIdleTimerDisabled = true
    }

    private func stop() {
        running = false
        receiver.onListening = nil
        receiver.stop()
        directMode.stop()
        videoSurface.isHidden = true
        videoSurface.reset()
        fullscreenButton.isHidden = true
        UIApplication.shared.isIdleTimerDisabled = false
        resolution.isEnabled = true
        directSwitch.isEnabled = true
        startButton.setTitle(directSwitch.isOn ? "Start test listener" : "Start CarPlay display", for: .normal)
        statusLabel.text = identity == nil && !directSwitch.isOn ? "Accessory identity missing" : "Stopped"
    }

    private func revealVideo(_ message: String) {
        videoSurface.isHidden = false
        guard !displayedVideo else { return }
        displayedVideo = true
        statusLabel.text = message
        fullscreenButton.isHidden = false
        enterFullscreen()
    }

    @objc private func enterFullscreen() {
        view.bringSubviewToFront(videoSurface)
        setNeedsStatusBarAppearanceUpdate()
        let exit = UITapGestureRecognizer(target: self, action: #selector(leaveFullscreen))
        exit.numberOfTapsRequired = 3
        videoSurface.addGestureRecognizer(exit)
        videoSurface.isUserInteractionEnabled = true
    }

    @objc private func leaveFullscreen() {
        videoSurface.gestureRecognizers?.forEach(videoSurface.removeGestureRecognizer)
        view.sendSubviewToBack(videoSurface)
        if displayedVideo { videoSurface.isHidden = false }
    }

    private func ipAddress() -> String { ReceiverConfiguration.localIPv4Addresses().first ?? "this iPad" }

    private func log(_ message: String) {
        DispatchQueue.main.async {
            self.logLines.append(message)
            if self.logLines.count > 6 { self.logLines.removeFirst(self.logLines.count - 6) }
            self.logLabel.text = self.logLines.joined(separator: "\n")
        }
    }

    private static func make(_ text: String = "", size: CGFloat, weight: UIFont.Weight = .regular, color: UIColor = UIColor(white: 0.96, alpha: 1)) -> UILabel {
        let label = UILabel()
        label.text = text
        label.textColor = color
        label.numberOfLines = 0
        label.font = .systemFont(ofSize: size, weight: weight)
        return label
    }
    private func make(_ text: String, size: CGFloat, weight: UIFont.Weight = .regular) -> UILabel { Self.make(text, size: size, weight: weight) }
    private static func button(_ title: String, filled: Bool = false) -> UIButton {
        let b = UIButton(type: .system)
        b.setTitle(title, for: .normal)
        b.titleLabel?.font = .systemFont(ofSize: 18, weight: .semibold)
        b.backgroundColor = filled ? cyan : UIColor(white: 1, alpha: 0.10)
        b.setTitleColor(filled ? charcoal : .white, for: .normal)
        b.layer.cornerRadius = 10
        b.heightAnchor.constraint(equalToConstant: 50).isActive = true
        return b
    }
    private func button(_ t: String, filled: Bool = false) -> UIButton { Self.button(t, filled: filled) }
}

/// Direct TCP H.264 test input: accepts a raw Annex-B byte stream and emits whole access units, split on the
/// access-unit delimiter (00 00 00 01 09) that `ffmpeg -bsf:v h264_metadata=aud=insert` prepends to each frame.
final class DirectH264Listener {
    var onUnit: ((Data) -> Void)?
    var onLog: ((String) -> Void)?
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "tds.direct")
    private var buffer = Data()
    private static let marker = Data([0, 0, 0, 1, 9])

    func start(port: UInt16) {
        stop()
        let options = NWProtocolTCP.Options()
        options.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: options)
        parameters.allowLocalEndpointReuse = true
        guard let endpoint = NWEndpoint.Port(rawValue: port), let listener = try? NWListener(using: parameters, on: endpoint) else {
            onLog?("Could not open the test port")
            return
        }
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            self?.buffer = Data()
            connection.start(queue: self!.queue)
            self?.read(connection)
        }
        listener.start(queue: queue)
    }

    func stop() {
        listener?.cancel()
        listener = nil
        buffer = Data()
    }

    private func read(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self else { return }
            if let data = data, !data.isEmpty {
                self.buffer.append(data)
                while let range = self.buffer.range(of: DirectH264Listener.marker, in: self.buffer.index(self.buffer.startIndex, offsetBy: 1)..<self.buffer.endIndex) {
                    self.onUnit?(Data(self.buffer[self.buffer.startIndex..<range.lowerBound]))
                    self.buffer = Data(self.buffer[range.lowerBound...])
                }
                if self.buffer.count > 8 << 20 { self.buffer = Data() }   // guard a sender that never sends a delimiter
            }
            if isComplete || error != nil { connection.cancel(); return }
            self.read(connection)
        }
    }
}
