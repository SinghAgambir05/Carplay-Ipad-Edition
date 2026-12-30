import Foundation
import Network

extension NWParameters {
    /// TCP with Nagle's algorithm off, so a 32-byte touch report leaves at once instead of waiting for an ACK.
    static func lowLatencyTCP(_ service: NWParameters.ServiceClass) -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        tcp.keepaliveInterval = 2
        tcp.keepaliveCount = 3
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.allowLocalEndpointReuse = true
        parameters.serviceClass = service
        return parameters
    }
}

/// Reads and writes StreamFrames on one accepted connection. Every callback runs on `queue`.
final class FramedConnection {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private var pendingSends = 0
    private var isClosed = false
    private var sequence: UInt16 = 0
    var onFrame: ((StreamFrame) -> Void)?
    var onClose: (() -> Void)?

    init(_ connection: NWConnection, queue: DispatchQueue) {
        self.connection = connection
        self.queue = queue
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.close()
            default: break
            }
        }
        connection.start(queue: queue)
        readHeader()
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        connection.cancel()
        onClose?()
        onClose = nil
        onFrame = nil
    }

    /// `droppable` frames are skipped while earlier ones are still queued, so a slow link never builds up lag.
    func send(_ kind: StreamFrame.Kind, flags: UInt8 = 0, payload: Data = Data(), droppable: Bool = false) {
        guard !isClosed, !(droppable && pendingSends > 4) else { return }
        pendingSends += 1
        sequence = sequence &+ 1
        let timestamp = UInt64(ProcessInfo.processInfo.systemUptime * 1_000_000)
        let frame = StreamFrame(kind: kind, flags: flags, sequence: sequence, timestamp: timestamp, payload: payload)
        connection.send(content: frame.encoded, completion: .contentProcessed { [weak self] error in
            self?.pendingSends -= 1
            if error != nil { self?.close() }
        })
    }

    private func read(_ count: Int, _ then: @escaping (Data) -> Void) {
        connection.receive(minimumIncompleteLength: count, maximumLength: count) { [weak self] data, _, _, error in
            guard let self = self, !self.isClosed else { return }
            guard error == nil, let data = data, data.count == count else { return self.close() }
            then(data)
        }
    }

    private func readHeader() {
        read(StreamFrame.headerSize) { [weak self] header in
            guard let self = self else { return }
            guard let (frame, length) = StreamFrame.parseHeader(header) else { return self.close() }
            guard length > 0 else { return self.deliver(frame) }
            self.read(length) { [weak self] payload in
                var frame = frame
                frame.payload = payload
                self?.deliver(frame)
            }
        }
    }

    private func deliver(_ frame: StreamFrame) {
        onFrame?(frame)
        if !isClosed { readHeader() }
    }
}
