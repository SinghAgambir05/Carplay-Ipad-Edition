import Foundation

struct ReceiverPorts {
    var control: UInt16 = 7000
    var video: UInt16 = 7001
    var audio: UInt16 = 7002
    var event: UInt16 = 7003
    var rawVideo: UInt16 = 5001
}

struct ReceiverInfo {
    var name: String
    var deviceID: String
    var publicKey: Data
    var ports = ReceiverPorts()
    var preset: DisplayPreset
    /// False only in Developer Loopback mode.
    var requiresPairing: Bool
}

enum StreamType: Int {
    case mainAudio = 100, navigationAudio = 101, screen = 110
}

struct SessionDescription {
    var token: Data
    var preset: DisplayPreset
    var streams: Set<Int>
}

protocol RTSPEngineDelegate: AnyObject {
    /// Return false when another sender already owns the receiver.
    func engineShouldStartSession(_ engine: RTSPEngine) -> Bool
    func engine(_ engine: RTSPEngine, didSetup session: SessionDescription)
    func engineDidStartRecording(_ engine: RTSPEngine)
    func engine(_ engine: RTSPEngine, didSetVolume decibels: Float)
    func engine(_ engine: RTSPEngine, didSetMicrophone enabled: Bool)
    func engineDidTeardown(_ engine: RTSPEngine)
}

/// RTSP state machine for one control connection. It has no sockets: bytes in, bytes out.
final class RTSPEngine {
    enum State { case connected, ready, recording, closed }
    enum EngineError: Error { case dataBeforeEncryption }

    private(set) var state = State.connected
    private(set) var session: SessionDescription?
    weak var delegate: RTSPEngineDelegate?
    private let info: ReceiverInfo
    private let pairing: HAPPairing
    private let authenticator: () throws -> AccessoryAuthenticator
    private var activeAuthenticator: AccessoryAuthenticator?
    private let parser = RTSPParser()
    private var channel: HAPSecureChannel?
    var isEncrypted: Bool { return channel != nil }

    init(info: ReceiverInfo, pairing: HAPPairing, authenticator: @escaping () throws -> AccessoryAuthenticator) {
        self.info = info
        self.pairing = pairing
        self.authenticator = authenticator
    }

    /// Feeds received bytes in and returns the bytes to send. After a throw the connection must be closed.
    func consume(_ bytes: Data) throws -> Data {
        parser.append(try channel?.decrypt(bytes) ?? bytes)
        var out = Data()
        while let request = try parser.next() {
            var upgrade: HAPSecureChannel?
            let response = respond(to: request, upgrade: &upgrade)
            let encoded = response.encoded(version: request.version, cseq: request.headers["cseq"])
            out += channel?.encrypt(encoded) ?? encoded
            if let upgrade = upgrade {
                // The pair-verify reply itself is plaintext; everything after it is encrypted.
                guard parser.isEmpty else { throw EngineError.dataBeforeEncryption }
                channel = upgrade
            }
        }
        return out
    }

    /// Ends the session after a lost connection or watchdog timeout. Safe to call more than once.
    func close() {
        guard state != .closed else { return }
        state = .closed
        endSession()
    }

    private func endSession() {
        guard session != nil else { return }
        session = nil
        delegate?.engineDidTeardown(self)
    }

    private func respond(to request: RTSPRequest, upgrade: inout HAPSecureChannel?) -> RTSPResponse {
        switch (request.method, request.path) {
        case ("OPTIONS", _):
            var response = RTSPResponse(200)
            response.headers = [("Public", "OPTIONS, GET, POST, SETUP, RECORD, SET_PARAMETER, GET_PARAMETER, FEEDBACK, TEARDOWN")]
            return response
        case ("GET", "/info"):
            return plist(infoDictionary)
        case ("POST", "/pair-setup"):
            return RTSPResponse(200, contentType: "application/octet-stream", body: pairing.pairSetup(request.body))
        case ("POST", "/pair-verify"):
            let result = pairing.pairVerify(request.body)
            upgrade = result.channel
            return RTSPResponse(200, contentType: "application/octet-stream", body: result.reply)
        case ("POST", "/fp-setup"), ("POST", "/fp-setup2"):
            // FairPlay needs key material that Apple only issues to licensees.
            return RTSPResponse(501, contentType: "text/plain", body: Data("FairPlay is not supported".utf8))
        default:
            break
        }
        guard !info.requiresPairing || isEncrypted else { return RTSPResponse(470) }

        switch (request.method, request.path) {
        case ("POST", "/auth-iap2"): return authenticate(request.body)
        case ("SETUP", _): return setup(request.body)
        case ("RECORD", _):
            guard session != nil else { return RTSPResponse(455) }
            if state != .recording {
                state = .recording
                delegate?.engineDidStartRecording(self)
            }
            return RTSPResponse(200)
        case ("SET_PARAMETER", _): return setParameters(request.body)
        case ("GET_PARAMETER", _), ("FEEDBACK", _), ("POST", "/feedback"):
            return RTSPResponse(200)   // the server counts any request as a heartbeat
        case ("TEARDOWN", _):
            guard session != nil else { return RTSPResponse(455) }
            endSession()
            state = .connected
            return RTSPResponse(200)
        case ("POST", _), ("GET", _): return RTSPResponse(404)
        default: return RTSPResponse(405)
        }
    }

    private func plist(_ value: [String: Any]) -> RTSPResponse {
        guard let body = try? PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0) else {
            return RTSPResponse(500)
        }
        return RTSPResponse(200, contentType: "application/x-apple-binary-plist", body: body)
    }

    private var infoDictionary: [String: Any] {
        let others = DisplayPreset.allCases.filter { $0 != info.preset }
        return ["name": info.name, "deviceID": info.deviceID, "model": "CarLinkPad1,1", "sourceVersion": "1.0",
                "protocolVersion": "1.0", "pk": info.publicKey, "requiresPairing": info.requiresPairing,
                "displays": ([info.preset] + others).map { $0.plist },
                "audioFormats": AudioFormatCode.allCases.map {
                    ["code": Int($0.rawValue), "sampleRate": $0.sampleRate, "channels": $0.channels]
                }]
    }

    private func authenticate(_ body: Data) -> RTSPResponse {
        do {
            let current = try activeAuthenticator ?? authenticator()
            activeAuthenticator = current
            return RTSPResponse(200, contentType: "application/octet-stream", body: try current.handle(body) ?? Data())
        } catch {
            return RTSPResponse(500, contentType: "text/plain", body: Data("\(error)".utf8))
        }
    }

    private func setup(_ body: Data) -> RTSPResponse {
        var request: [String: Any] = [:]
        if !body.isEmpty {
            guard let parsed = try? PropertyListSerialization.propertyList(from: body, options: [], format: nil),
                  let dictionary = parsed as? [String: Any] else { return RTSPResponse(400) }
            request = dictionary
        }
        var preset = session?.preset ?? info.preset
        if let display = request["display"] as? [String: Any] {
            guard let width = display["widthPixels"] as? Int, let height = display["heightPixels"] as? Int,
                  let match = DisplayPreset.matching(width: width, height: height) else { return RTSPResponse(461) }
            preset = match
        }
        let wanted = (request["streams"] as? [[String: Any]] ?? []).compactMap { $0["type"] as? Int }
        guard wanted.allSatisfy({ StreamType(rawValue: $0) != nil }) else { return RTSPResponse(461) }
        if session == nil {
            guard delegate?.engineShouldStartSession(self) ?? true else { return RTSPResponse(453) }
        }
        let updated = SessionDescription(token: session?.token ?? randomBytes(16), preset: preset,
                                         streams: (session?.streams ?? []).union(wanted))
        session = updated
        if state == .connected { state = .ready }
        delegate?.engine(self, didSetup: updated)
        return plist([
            "eventPort": Int(info.ports.event),
            "streamToken": updated.token,
            "display": preset.plist,
            "hidDescriptor": TouchReport.descriptor(width: preset.width, height: preset.height),
            "streams": wanted.map { type -> [String: Any] in
                ["type": type, "dataPort": Int(type == StreamType.screen.rawValue ? info.ports.video : info.ports.audio)]
            }
        ])
    }

    /// Body is text/parameters: one "name: value" per line.
    private func setParameters(_ body: Data) -> RTSPResponse {
        guard session != nil else { return RTSPResponse(455) }
        for line in String(decoding: body, as: UTF8.self).components(separatedBy: .newlines) where !line.isEmpty {
            let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { return RTSPResponse(400) }
            switch parts[0] {
            case "volume":
                guard let decibels = Float(parts[1]), decibels.isFinite else { return RTSPResponse(400) }
                delegate?.engine(self, didSetVolume: decibels)
            case "microphone":
                guard ["on", "off"].contains(parts[1]) else { return RTSPResponse(400) }
                delegate?.engine(self, didSetMicrophone: parts[1] == "on")
            default: break   // senders may add parameters this version does not know
            }
        }
        return RTSPResponse(200)
    }
}

/// Decides when a silent sender counts as gone. Time is passed in so it can be tested.
struct Watchdog {
    let timeout: TimeInterval
    private var last: TimeInterval

    init(timeout: TimeInterval, now: TimeInterval) {
        self.timeout = timeout
        last = now
    }

    mutating func beat(_ now: TimeInterval) { last = now }
    func isExpired(_ now: TimeInterval) -> Bool { return now - last > timeout }
}
