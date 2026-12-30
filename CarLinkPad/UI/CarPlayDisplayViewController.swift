import UIKit

/// Full-screen video with touch capture. Triple-tap the top-right corner for telemetry and the Disconnect button.
final class CarPlayDisplayViewController: UIViewController, UIGestureRecognizerDelegate {
    private static let cornerSize: CGFloat = 120
    private let receiver: ReceiverController
    private let touchView = TouchCaptureView()
    private let hud = TelemetryHUD()
    private var timer: Timer?

    init(receiver: ReceiverController) {
        self.receiver = receiver
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    required init?(coder: NSCoder) { fatalError("created in code only") }

    override var prefersStatusBarHidden: Bool { return true }
    override var prefersHomeIndicatorAutoHidden: Bool { return true }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { return .all }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { return .landscape }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        for layer in [receiver.videoView, touchView] {
            view.addSubview(layer)
            layer.pin(to: view)
        }
        hud.isHidden = true
        hud.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hud)
        NSLayoutConstraint.activate([
            hud.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
            hud.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16)])
        hud.disconnect.addTarget(self, action: #selector(disconnect), for: .touchUpInside)

        touchView.onReport = { [weak receiver] report, isMove in receiver?.send(report, isMove: isMove) }
        let tripleTap = UITapGestureRecognizer(target: self, action: #selector(toggleHUD))
        tripleTap.numberOfTapsRequired = 3
        tripleTap.cancelsTouchesInView = false
        tripleTap.delaysTouchesEnded = false   // otherwise every tap would reach the phone late
        tripleTap.delegate = self
        touchView.addGestureRecognizer(tripleTap)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: .receiverChanged, object: receiver)
        refresh()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        UIApplication.shared.isIdleTimerDisabled = true
        refresh()   // the stream may have ended during the transition
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        UIApplication.shared.isIdleTimerDisabled = false
        timer?.invalidate()
        timer = nil
    }

    @objc private func refresh() {
        touchView.videoSize = receiver.videoSize
        touchView.targetSize = CGSize(width: receiver.touchPreset.width, height: receiver.touchPreset.height)
        if !receiver.isStreaming && !isBeingPresented && !isBeingDismissed && presentingViewController != nil { dismiss(animated: true) }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        let point = touch.location(in: view)
        return point.x > view.bounds.width - CarPlayDisplayViewController.cornerSize && point.y < CarPlayDisplayViewController.cornerSize
    }

    @objc private func toggleHUD() {
        hud.isHidden.toggle()
        timer?.invalidate()
        timer = nil
        guard !hud.isHidden else { return }
        _ = receiver.telemetry.snapshot()   // start a fresh measuring interval
        hud.show(Telemetry.Snapshot())
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            self.hud.show(self.receiver.telemetry.snapshot())
        }
    }

    @objc private func disconnect() { receiver.disconnect() }
}

final class TelemetryHUD: UIView {
    let disconnect = Theme.button("Disconnect")
    private let label = Theme.label(size: 15)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = Theme.background.withAlphaComponent(0.78)
        layer.cornerRadius = 14
        layer.borderWidth = 1
        layer.borderColor = Theme.border.cgColor
        label.font = UIFont(name: "Menlo", size: 14)
        let stack = UIStackView(arrangedSubviews: [label, disconnect])
        stack.axis = .vertical
        stack.spacing = 12
        stack.isLayoutMarginsRelativeArrangement = true
        stack.layoutMargins = UIEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        addSubview(stack)
        stack.pin(to: self)
    }

    required init?(coder: NSCoder) { fatalError("created in code only") }

    func show(_ s: Telemetry.Snapshot) {
        var lines = [String(format: "FPS      %6.1f", s.fps),
                     String(format: "Frames   %6d", s.frames),
                     String(format: "Dropped  %6d", s.dropped),
                     String(format: "Resyncs  %6d", s.recoveries),
                     String(format: "Bitrate  %6.1f Mbps", s.megabits),
                     String(format: "Memory   %6.1f MB", s.memoryMB)]
        if let latency = s.touchLatency { lines.append(String(format: "Touch    %6.1f ms", latency * 1000)) }
        label.text = lines.joined(separator: "\n")
        label.textColor = s.fps >= 58 ? Theme.cyan : Theme.amber
    }
}
