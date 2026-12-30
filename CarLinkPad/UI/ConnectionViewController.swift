import UIKit

/// Dashboard: network and connection status, resolution, pairing PIN and the developer test mode.
final class ConnectionViewController: UIViewController {
    private let receiver: ReceiverController
    private let stateDot = UIView()
    private let stateLabel = Theme.label(size: 28, weight: .semibold)
    private let detailLabel = Theme.label(size: 15, color: Theme.secondary)
    private let addressLabel = Theme.label(size: 20, weight: .medium)
    private let wifiLabel = Theme.label(size: 17)
    private let bonjourLabel = Theme.label(size: 17)
    private let pinLabel = Theme.label(size: 34, weight: .bold, color: Theme.cyan)
    private let pinHelp = Theme.label(size: 14, color: Theme.secondary)
    private let presetPicker = UISegmentedControl(items: DisplayPreset.allCases.map { $0.title })
    private let loopbackSwitch = UISwitch()
    private let commandLabel = Theme.label(size: 13)
    private let feedButton = Theme.button("Start local 60 fps feed", filled: true)
    private let copyButton = Theme.button("Copy command")
    private let forgetButton = Theme.button("Forget paired devices")
    private let testTools = UIStackView()
    private let pairingTools = UIStackView()

    init(receiver: ReceiverController) {
        self.receiver = receiver
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("created in code only") }

    override var preferredStatusBarStyle: UIStatusBarStyle { return .lightContent }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { return .landscape }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.background
        buildLayout()
        presetPicker.selectedSegmentIndex = receiver.preset.rawValue
        loopbackSwitch.isOn = receiver.isLoopback
        presetPicker.addTarget(self, action: #selector(presetChanged), for: .valueChanged)
        loopbackSwitch.addTarget(self, action: #selector(loopbackChanged), for: .valueChanged)
        feedButton.addTarget(self, action: #selector(startFeed), for: .touchUpInside)
        copyButton.addTarget(self, action: #selector(copyCommand), for: .touchUpInside)
        forgetButton.addTarget(self, action: #selector(forgetPairings), for: .touchUpInside)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: .receiverChanged, object: receiver)
        refresh()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        refresh()   // a stream may have started while the display screen was still closing
    }

    // MARK: Layout

    private func row(_ title: String, _ value: UILabel) -> UIView {
        let name = Theme.label(title, size: 15, color: Theme.secondary)
        name.setContentHuggingPriority(.required, for: .horizontal)
        name.widthAnchor.constraint(equalToConstant: 96).isActive = true
        let row = UIStackView(arrangedSubviews: [name, value])
        row.alignment = .firstBaseline
        return row
    }

    private func buildLayout() {
        stateDot.layer.cornerRadius = 7
        stateDot.widthAnchor.constraint(equalToConstant: 14).isActive = true
        stateDot.heightAnchor.constraint(equalToConstant: 14).isActive = true
        let stateRow = UIStackView(arrangedSubviews: [stateDot, stateLabel])
        stateRow.spacing = 12
        stateRow.alignment = .center

        presetPicker.tintColor = Theme.cyan
        presetPicker.setTitleTextAttributes([.font: UIFont.systemFont(ofSize: 16, weight: .medium)], for: .normal)
        if #available(iOS 13.0, *) {
            presetPicker.selectedSegmentTintColor = Theme.cyan
            presetPicker.setTitleTextAttributes([.foregroundColor: Theme.text], for: .normal)
            presetPicker.setTitleTextAttributes([.foregroundColor: Theme.background], for: .selected)
        }
        presetPicker.heightAnchor.constraint(equalToConstant: 44).isActive = true

        pinLabel.font = .monospacedDigitSystemFont(ofSize: 34, weight: .bold)
        commandLabel.font = UIFont(name: "Menlo", size: 12.5)
        commandLabel.textColor = Theme.amber
        loopbackSwitch.onTintColor = Theme.amber
        loopbackSwitch.accessibilityLabel = "Developer Loopback"

        pairingTools.addArrangedSubview(Theme.label("Pairing PIN", size: 15, color: Theme.secondary))
        [pinLabel, pinHelp, forgetButton].forEach(pairingTools.addArrangedSubview)
        testTools.addArrangedSubview(Theme.label("Stream from a Mac or PC on the same Wi-Fi", size: 15, color: Theme.secondary))
        let buttons = UIStackView(arrangedSubviews: [feedButton, copyButton])
        buttons.spacing = 12
        buttons.distribution = .fillEqually
        [commandLabel, buttons].forEach(testTools.addArrangedSubview)
        for stack in [pairingTools, testTools] {
            stack.axis = .vertical
            stack.spacing = 12
        }

        let titleRow = UIStackView(arrangedSubviews: [Theme.label("Developer Loopback", size: 20, weight: .semibold), loopbackSwitch])
        titleRow.alignment = .center
        let loopbackHelp = Theme.label("Skips pairing. Anyone on this network can send video while this is on.", size: 14, color: Theme.secondary)

        let left = UIStackView(arrangedSubviews: [
            Theme.card([stateRow, detailLabel]),
            Theme.card([row("IP address", addressLabel), row("Wi-Fi", wifiLabel), row("Bonjour", bonjourLabel)]),
            Theme.card([Theme.label("Display", size: 20, weight: .semibold), presetPicker])])
        let right = UIStackView(arrangedSubviews: [Theme.card([titleRow, loopbackHelp, testTools, pairingTools])])
        for column in [left, right] {
            column.axis = .vertical
            column.spacing = 16
        }
        let columns = UIStackView(arrangedSubviews: [left, right])
        columns.spacing = 16
        columns.distribution = .fillEqually
        columns.alignment = .top
        let page = UIStackView(arrangedSubviews: [Theme.label("CarLinkPad", size: 34, weight: .bold), columns])
        page.axis = .vertical
        page.spacing = 20
        page.translatesAutoresizingMaskIntoConstraints = false

        let scroll = UIScrollView()
        view.addSubview(scroll)
        scroll.pin(to: view)
        scroll.addSubview(page)
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 28),
            page.bottomAnchor.constraint(equalTo: scroll.bottomAnchor, constant: -28),
            page.leadingAnchor.constraint(equalTo: scroll.leadingAnchor, constant: 28),
            page.trailingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: -28),
            page.widthAnchor.constraint(equalTo: scroll.widthAnchor, constant: -56)])
    }

    // MARK: State

    @objc private func refresh() {
        let (title, detail, color) = describe(receiver.linkState)
        stateLabel.text = title
        detailLabel.text = receiver.feedError ?? detail
        stateDot.backgroundColor = color
        addressLabel.text = receiver.wifi.address ?? "None"
        wifiLabel.text = receiver.wifi.isConnected ? "Connected" : "Not connected"
        wifiLabel.textColor = receiver.wifi.isConnected ? Theme.text : Theme.amber
        bonjourLabel.text = receiver.bonjour.status
        pinLabel.text = receiver.pinText
        pinHelp.text = "Enter this on the sending device. It changes after every use.\n\(receiver.credentialStatus)"
        commandLabel.text = receiver.ffmpegCommand
        testTools.isHidden = !receiver.isLoopback
        pairingTools.isHidden = receiver.isLoopback
        if receiver.isStreaming && presentedViewController == nil && view.window != nil {
            present(CarPlayDisplayViewController(receiver: receiver), animated: true)
        }
    }

    private func describe(_ state: LinkState) -> (String, String, UIColor) {
        switch state {
        case .stopped: return ("Stopped", "The receiver is off.", Theme.secondary)
        case .starting: return ("Starting", "Opening network ports.", Theme.amber)
        case .waiting: return ("Ready", "Waiting for a sender on port \(ReceiverPorts().control).", Theme.cyan)
        case .connected(let peer): return ("Connected", peer, Theme.cyan)
        case .streaming(let peer), .rawStream(let peer): return ("Streaming", peer, Theme.cyan)
        case .failed(let reason): return ("Can’t listen", "\(reason). Trying again.", Theme.amber)
        }
    }

    // MARK: Actions

    @objc private func presetChanged() { DisplayPreset(rawValue: presetPicker.selectedSegmentIndex).map { receiver.preset = $0 } }
    @objc private func loopbackChanged() { receiver.isLoopback = loopbackSwitch.isOn }
    @objc private func startFeed() { receiver.startLocalFeed() }

    @objc private func copyCommand() {
        UIPasteboard.general.string = receiver.ffmpegCommand
        copyButton.setTitle("Copied", for: .normal)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.copyButton.setTitle("Copy command", for: .normal) }
    }

    @objc private func forgetPairings() {
        let alert = UIAlertController(title: "Forget paired devices?", message: "Each one will need the PIN again.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Forget", style: .destructive) { [receiver] _ in receiver.forgetPairings() })
        present(alert, animated: true)
    }
}
