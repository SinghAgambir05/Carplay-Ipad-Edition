import Foundation
import Network

enum LinkState: Equatable {
    case stopped, starting, waiting
    case connected(String), streaming(String), rawStream(String)
    case failed(String)
}

/// Every method is called on the server's network queue.
protocol ReceiverServerDelegate: AnyObject {
    func server(_ server: ReceiverServer, didChange state: LinkState)
    func server(_ server: ReceiverServer, didStart session: SessionDescription)
    func server(_ server: ReceiverServer, didReceiveVideo data: Data, isAnnexB: Bool)
    func server(_ server: ReceiverServer, didReceiveAudio frame: StreamFrame)
    func server(_ server: ReceiverServer, didLoseVideoFrames count: Int)
    func server(_ server: ReceiverServer, didSetVolume decibels: Float)
    func server(_ server: ReceiverServer, didSetMicrophone enabled: Bool)
    func serverDidEndSession(_ server: ReceiverServer)
}

/// Owns every listening socket and connection. One serial queue protects all of its state.
/// shortcut: pairing maths runs on the same queue, move it off if a new device must pair while another is streaming.
final class ReceiverServer: RTSPEngineDelegate {
    private final class Control {
        let connection: NWConnection
        let engine: RTSPEngine
        var watchdog: Watchdog
        init(_ connection: NWConnection, _ engine: RTSPEngine, now: TimeInterval) {
            self.connection = connection
            self.engine = engine
            watchdog = Watchdog(timeout: ReceiverServer.idleTimeout, now: now)
        }
    }
    private static let idleTimeout: TimeInterval = 60, sessionTimeout: TimeInterval = 10
    private static let maxControlConnections = 8, maxUnauthorizedStreams = 8

    weak var delegate: ReceiverServerDelegate?
    private let queue = DispatchQueue(label: "carlink.network", qos: .userInteractive)
    private let store: PairingStore
    private let pin: PairingPIN
    private var info: ReceiverInfo?
    private var listeners: [UInt16: NWListener] = [:]
    private var controls: [ObjectIdentifier: Control] = [:]
    private var streams: [StreamFrame.Kind: FramedConnection] = [:]   // keyed .videoAVCC, .audioMedia, .hidTouch
    private var unauthorized: [ObjectIdentifier: FramedConnection] = [:]
    private var rawConnection: NWConnection?
    private weak var owner: RTSPEngine?
    private var token: Data?
    private var watchdogTimer: DispatchSourceTimer?
    private var lastVideoSequence: UInt16?
    private var controlListenerReady = false
    private var state = LinkState.stopped {
        didSet { if state != oldValue { delegate?.server(self, didChange: state) } }
    }

    init(store: PairingStore, pin: PairingPIN) {
        self.store = store
        self.pin = pin
    }

    private var now: TimeInterval { return ProcessInfo.processInfo.systemUptime }

    // MARK: Lifecycle

    func start(_ info: ReceiverInfo) {
        queue.async {
            self.stopLocked()
            self.info = info
            self.state = .starting
            self.listen(info.ports.control, .signaling) { [weak self] in self?.acceptControl($0) }
            self.listen(info.ports.video, .interactiveVideo) { [weak self] in self?.acceptStream($0, .videoAVCC) }
            self.listen(info.ports.audio, .interactiveVoice) { [weak self] in self?.acceptStream($0, .audioMedia) }
            self.listen(info.ports.event, .signaling) { [weak self] in self?.acceptStream($0, .hidTouch) }
            if !info.requiresPairing {
                self.listen(info.ports.rawVideo, .interactiveVideo) { [weak self] in self?.acceptRaw($0) }
            }
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now() + 2, repeating: 2)
            timer.setEventHandler { [weak self] in self?.checkWatchdogs() }
            timer.resume()
            self.watchdogTimer = timer
        }
    }

    func stop() { queue.async { self.stopLocked() } }

    /// Disconnects the current sender but keeps listening.
    func dropSession() {
        queue.async {
            self.controls.values.first { $0.engine === self.owner }.map(self.close)
            self.closeRaw()
        }
    }

    private func stopLocked() {
        info = nil
        watchdogTimer?.cancel()
        watchdogTimer = nil
        listeners.values.forEach { $0.cancel() }
        listeners = [:]
        controlListenerReady = false
        controls.values.forEach(close)
        unauthorized.values.forEach { $0.close() }
        closeRaw()
        state = .stopped
    }

    private func listen(_ port: UInt16, _ service: NWParameters.ServiceClass, _ accept: @escaping (NWConnection) -> Void) {
        guard info != nil else { return }
        func retry(_ reason: String) {
            listeners[port] = nil
            if port == info?.ports.control { controlListenerReady = false }
            if owner == nil { state = .failed("Port \(port): \(reason)") }
            queue.asyncAfter(deadline: .now() + 1) { [weak self] in
                if self?.listeners[port] == nil { self?.listen(port, service, accept) }
            }
        }
        guard let endpoint = NWEndpoint.Port(rawValue: port) else { return }
        do {
            let listener = try NWListener(using: .lowLatencyTCP(service), on: endpoint)
            listener.newConnectionHandler = accept
            listener.stateUpdateHandler = { [weak self, weak listener] newState in
                guard let self = self, let listener = listener, self.listeners[port] === listener else { return }
                switch newState {
                case .ready:
                    if port == self.info?.ports.control { self.controlListenerReady = true }
                    self.updateIdleState()
                case .failed(let error):
                    listener.cancel()
                    retry(error.localizedDescription)
                default: break
                }
            }
            listeners[port] = listener
            listener.start(queue: queue)
        } catch {
            retry(error.localizedDescription)
        }
    }

    private func updateIdleState() {
        guard info != nil, owner == nil, rawConnection == nil else { return }
        state = controlListenerReady ? .waiting : .starting
    }

    // MARK: Control connections

    private func acceptControl(_ connection: NWConnection) {
        guard let info = info, controls.count < ReceiverServer.maxControlConnections else { return connection.cancel() }
        let engine = RTSPEngine(info: info, pairing: HAPPairing(store: store, pin: pin)) {
            IAP2Authenticator(credentials: try BundleCredentials())
        }
        engine.delegate = self
        let control = Control(connection, engine, now: now)
        controls[ObjectIdentifier(control)] = control
        connection.stateUpdateHandler = { [weak self, weak control] newState in
            guard let self = self, let control = control else { return }
            switch newState {
            case .failed, .cancelled: self.close(control)
            default: break
            }
        }
        connection.start(queue: queue)
        read(control)
    }

    private func read(_ control: Control) {
        control.connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self, weak control] data, _, isComplete, error in
            guard let self = self, let control = control, self.controls[ObjectIdentifier(control)] != nil else { return }
            if let data = data, !data.isEmpty {
                control.watchdog.beat(self.now)
                do {
                    let reply = try control.engine.consume(data)
                    if !reply.isEmpty {
                        control.connection.send(content: reply, completion: .contentProcessed { [weak self, weak control] error in
                            if error != nil, let control = control { self?.close(control) }
                        })
                    }
                } catch {
                    return self.close(control)
                }
            }
            if isComplete || error != nil { return self.close(control) }
            self.read(control)
        }
    }

    private func close(_ control: Control) {
        guard controls.removeValue(forKey: ObjectIdentifier(control)) != nil else { return }
        control.connection.cancel()
        control.engine.close()
        updateIdleState()
    }

    private func checkWatchdogs() {
        for control in controls.values where control.watchdog.isExpired(now) { close(control) }
    }

    private func control(for engine: RTSPEngine) -> Control? { return controls.values.first { $0.engine === engine } }

    private func setTimeout(_ timeout: TimeInterval, for engine: RTSPEngine) {
        control(for: engine)?.watchdog = Watchdog(timeout: timeout, now: now)
    }

    // MARK: RTSPEngineDelegate

    func engineShouldStartSession(_ engine: RTSPEngine) -> Bool {
        guard owner == nil || owner === engine else { return false }
        owner = engine
        return true
    }

    func engine(_ engine: RTSPEngine, didSetup session: SessionDescription) {
        token = session.token
        closeRaw()
        setTimeout(ReceiverServer.sessionTimeout, for: engine)
        state = .connected(control(for: engine).map { "\($0.connection.endpoint)" } ?? "sender")
        delegate?.server(self, didStart: session)
    }

    func engineDidStartRecording(_ engine: RTSPEngine) {
        state = .streaming(control(for: engine).map { "\($0.connection.endpoint)" } ?? "sender")
    }

    func engine(_ engine: RTSPEngine, didSetVolume decibels: Float) { delegate?.server(self, didSetVolume: decibels) }
    func engine(_ engine: RTSPEngine, didSetMicrophone enabled: Bool) { delegate?.server(self, didSetMicrophone: enabled) }

    func engineDidTeardown(_ engine: RTSPEngine) {
        guard owner === engine else { return }
        owner = nil
        token = nil
        lastVideoSequence = nil
        setTimeout(ReceiverServer.idleTimeout, for: engine)
        let open = Array(streams.values)
        streams = [:]
        open.forEach { $0.close() }
        delegate?.serverDidEndSession(self)
        updateIdleState()
    }

    // MARK: Media and event connections

    /// The first frame must carry the token from the SETUP reply. Anyone else on the network is cut off.
    private func acceptStream(_ connection: NWConnection, _ kind: StreamFrame.Kind) {
        guard token != nil, unauthorized.count < ReceiverServer.maxUnauthorizedStreams else { return connection.cancel() }
        let stream = FramedConnection(connection, queue: queue)
        let id = ObjectIdentifier(stream)
        unauthorized[id] = stream
        stream.onClose = { [weak self, weak stream] in
            self?.unauthorized[id] = nil
            if let stream = stream, self?.streams[kind] === stream { self?.streams[kind] = nil }
        }
        stream.onFrame = { [weak self, weak stream] frame in
            guard let self = self, let stream = stream else { return }
            guard frame.kind == .hello, let token = self.token, constantTimeEqual(frame.payload, token) else { return stream.close() }
            self.unauthorized[id] = nil
            let previous = self.streams[kind]
            self.streams[kind] = stream
            previous?.close()
            if kind == .videoAVCC { self.lastVideoSequence = nil }
            stream.onFrame = { [weak self] in self?.receive($0) }
        }
        queue.asyncAfter(deadline: .now() + 5) { [weak self] in self?.unauthorized[id]?.close() }
        stream.start()
    }

    private func receive(_ frame: StreamFrame) {
        switch frame.kind {
        case .videoAVCC, .videoAnnexB:
            if let last = lastVideoSequence {
                let missing = Int(frame.sequence &- last &- 1)
                // Senders that skip frames leave a gap. A huge gap means they do not number frames at all.
                if missing > 0 && missing < 1000 { delegate?.server(self, didLoseVideoFrames: missing) }
            }
            lastVideoSequence = frame.sequence
            delegate?.server(self, didReceiveVideo: frame.payload, isAnnexB: frame.kind == .videoAnnexB)
        case .audioMedia, .audioNavigation:
            delegate?.server(self, didReceiveAudio: frame)
        case .hello, .microphone, .hidTouch, .requestKeyframe:
            break   // only ever sent by this side
        }
    }

    func send(_ report: TouchReport, isMove: Bool) {
        queue.async { self.streams[.hidTouch]?.send(.hidTouch, payload: report.encoded, droppable: isMove) }
    }

    func sendMicrophone(_ pcm: Data) {
        queue.async { self.streams[.audioMedia]?.send(.microphone, flags: AudioFormatCode.mono16000.rawValue, payload: pcm, droppable: true) }
    }

    func requestKeyframe() { queue.async { self.streams[.hidTouch]?.send(.requestKeyframe) } }

    // MARK: Raw H.264 from ffmpeg (Developer Loopback mode only)

    private func acceptRaw(_ connection: NWConnection) {
        guard owner == nil else { return connection.cancel() }
        closeRaw()
        rawConnection = connection
        connection.stateUpdateHandler = { [weak self, weak connection] newState in
            guard let self = self, let connection = connection, self.rawConnection === connection else { return }
            switch newState {
            case .failed, .cancelled: self.closeRaw()
            default: break
            }
        }
        state = .rawStream("\(connection.endpoint)")
        connection.start(queue: queue)
        readRaw(connection, AnnexBAssembler())
    }

    private func readRaw(_ connection: NWConnection, _ assembler: AnnexBAssembler) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self, self.rawConnection === connection else { return }
            let emit = { (unit: Data) in self.delegate?.server(self, didReceiveVideo: unit, isAnnexB: false) ?? () }
            if let data = data { assembler.append(data, emit: emit) }
            if isComplete || error != nil {
                assembler.finish(emit: emit)
                return self.closeRaw()
            }
            self.readRaw(connection, assembler)
        }
    }

    private func closeRaw() {
        guard let connection = rawConnection else { return }
        rawConnection = nil
        connection.cancel()
        delegate?.serverDidEndSession(self)
        updateIdleState()
    }
}
