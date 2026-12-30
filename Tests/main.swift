// Core self-checks, plus a small socket receiver (`serve`) that runs the real RTSP engine, pairing and
// bitstream code so tools/carlink_client.py can be tested without an iPad.
import CommonCrypto
import CoreGraphics
import Foundation
#if canImport(Glibc)
import Glibc
#endif

setvbuf(stdout, nil, _IOLBF, 0)

var failures = 0
func check(_ ok: Bool, _ what: String, line: Int = #line) {
    if !ok { failures += 1; print("FAIL line \(line): \(what)") }
}
func hex(_ s: String) -> Data {
    let c = Array(s.replacingOccurrences(of: " ", with: ""))
    return Data(stride(from: 0, to: c.count, by: 2).map { UInt8(String(c[$0...$0 + 1]), radix: 16)! })
}

final class MemoryStore: PairingStore {
    let identifier = "AA:BB:CC:DD:EE:FF"
    let signingSeed = randomBytes(32)
    private var keys: [Data: Data] = [:]
    func publicKey(forController id: Data) -> Data? { return keys[id] }
    func save(controller id: Data, publicKey: Data) { keys[id] = publicKey }
}

struct FakeCredentials: AccessoryCredentials {
    let certificateChain = Data(repeating: 7, count: 900)
    func sign(digest: Data) throws -> Data { return digest + digest }
}

func testCrypto() {
    // RFC 7748, RFC 8032 and RFC 8439 vectors.
    check(Curve25519.x25519(secret: hex("a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4"),
                            publicKey: hex("e6db6867583030db3594c1a424b15f7c726624ec26b3353b10a903a6d0ab1c4c"))
          == hex("c3da55379de9c6908e94ea4df28d084f32eccf03491c71f754b4075577a28552"), "x25519")
    let seed = hex("4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb")
    let pk = Curve25519.ed25519PublicKey(seed: seed)
    check(pk == hex("3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c"), "ed25519 key")
    var sig = Curve25519.ed25519Sign(hex("72"), seed: seed)
    check(sig == hex("92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00"), "ed25519 sign")
    check(Curve25519.ed25519Verify(sig, message: hex("72"), publicKey: pk), "ed25519 verify")
    check(!Curve25519.ed25519Verify(sig, message: hex("73"), publicKey: pk), "ed25519 wrong message")
    sig[40] ^= 1
    check(!Curve25519.ed25519Verify(sig, message: hex("72"), publicKey: pk), "ed25519 bad signature")
    let key = Data((0x80...0x9f).map { UInt8($0) }), nonce = hex("070000004041424344454647")
    let aad = hex("50515253c0c1c2c3c4c5c6c7")
    let text = Data("Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.".utf8)
    var box = ChaChaPoly.seal(text, key: key, nonce: nonce, aad: aad)
    check(box.suffix(16) == hex("1ae10b594f09e26a7e902ecbd0600691"), "chacha20-poly1305 tag")
    check(ChaChaPoly.open(box, key: key, nonce: nonce, aad: aad) == text, "chacha20-poly1305 open")
    box[3] ^= 1
    check(ChaChaPoly.open(box, key: key, nonce: nonce, aad: aad) == nil, "tampered box")
}

func testAuth() {
    let auth = IAP2Authenticator(credentials: FakeCredentials())
    let reply = try! IAP2Message(auth.handle(IAP2Message(id: 0xAA00).encoded())!)
    check(reply.id == 0xAA01 && reply.parameters[0]?.count == 900, "certificate reply")
    let digest = randomBytes(32)
    let signed = try! IAP2Message(auth.handle(IAP2Message(id: 0xAA02, parameters: [0: digest]).encoded())!)
    check(signed.id == 0xAA03 && signed.parameters[0] == digest + digest, "challenge reply")
    check(!auth.isAuthenticated, "not yet authenticated")
    _ = try! auth.handle(IAP2Message(id: 0xAA05).encoded())
    check(auth.isAuthenticated, "authenticated")
    check((try? auth.handle(hex("40400008aa020003"))) == nil, "malformed message")
    check((try? auth.handle(IAP2Message(id: 0xAA02, parameters: [0: Data([1])]).encoded())) == nil, "short challenge")
    check(rawECDSASignature(fromDER: hex("3008020200ff02020080")) == Data(count: 31) + Data([0xff]) + Data(count: 31) + Data([0x80]), "DER")
    check(rawECDSASignature(fromDER: hex("3006020200ff0205")) == nil, "truncated DER")
}

func testBitstream() {
    let sps: [UInt8] = [0x67, 1, 2], pps: [UInt8] = [0x68, 3], idr: [UInt8] = [0x65, 0x88, 9, 9], tail: [UInt8] = [0x65, 0x10, 8]
    let p: [UInt8] = [0x41, 0x9a, 7]
    let four: [UInt8] = [0, 0, 0, 1], three: [UInt8] = [0, 0, 1]
    func avcc(_ nals: [UInt8]...) -> Data { return Data(nals.flatMap { [0, 0, 0, UInt8($0.count)] + $0 }) }
    let first = avcc(sps, pps, idr, tail)
    var a = Data(four + sps + four + pps + four + idr + four + tail)
    check(H264.convertAnnexBToAVCC(&a) && a == first, "in-place conversion")
    var b = Data(four + sps + three + pps + three + idr + four + tail)
    check(H264.convertAnnexBToAVCC(&b) && b == first, "3-byte start codes")
    var junk = Data([1, 2, 3, 4, 5])
    check(!H264.convertAnnexBToAVCC(&junk), "not Annex-B")
    let unit = H264.parseAVCC(first)!
    check(unit.isKeyframe && unit.sps == Data(sps) && unit.pps == Data(pps) && Data(unit.pictureData) == avcc(idr, tail), "parse")
    check(H264.parseAVCC(hex("00000009 6501")) == nil, "length past the end")
    check(H264.parseAVCC(hex("ffffffff 6501")) == nil, "huge length")
    check(H264.parseAVCC(hex("000000")) == nil, "truncated length")
    // Every possible chunk size must give the same units.
    let delimiter: [UInt8] = [9, 0xf0]
    let parts: [[UInt8]] = [four, delimiter, four, sps, four, pps, three, idr, three, tail, four, delimiter, four, p, four, p]
    let stream = Data(parts.flatMap { $0 })
    for size in 1...stream.count {
        let assembler = AnnexBAssembler()
        var units = [Data]()
        for start in stride(from: 0, to: stream.count, by: size) {
            assembler.append(stream[start..<min(start + size, stream.count)]) { units.append($0) }
        }
        assembler.finish { units.append($0) }
        check(units == [first, avcc(p), avcc(p)], "assembler with \(size)-byte chunks: \(units.map { $0.count })")
    }
}

func testTouch() {
    // 4:3 iPad showing 16:9 video: black bars of 96 pt above and below.
    let fit = AspectFit(view: CGSize(width: 1024, height: 768), video: CGSize(width: 1280, height: 720), target: CGSize(width: 1280, height: 720))!
    check(fit.videoRect == CGRect(x: 0, y: 96, width: 1024, height: 576), "letterbox")
    check(!fit.contains(CGPoint(x: 10, y: 50)), "touch in the bar")
    let centre = fit.map(CGPoint(x: 512, y: 384)), corner = fit.map(CGPoint(x: 1024, y: 768)), origin = fit.map(CGPoint(x: 0, y: 96))
    check(centre == (640, 360) && corner == (1279, 719) && origin == (0, 0), "mapping")
    var tracker = TouchTracker<String>()
    check(tracker.begin("a", x: 1, y: 2) && tracker.begin("b", x: 3, y: 4), "two fingers")
    let up = tracker.end(["a"])!
    check(up.contacts.map { $0.isDown } == [false, true], "lift reported")
    check(tracker.begin("c", x: 5, y: 6) && tracker.report.contacts.map { $0.id } == [0, 1], "slot reused")
    check(!tracker.move("ghost", x: 0, y: 0) && tracker.end(["ghost"]) == nil, "unknown touch")
    let report = tracker.report.encoded
    check(report.count == 32 && report.prefix(8) == Data([1, 2, 1, 0, 5, 0, 6, 0]), "report bytes")
    for _ in 0..<3 { _ = tracker.begin(UUID().uuidString, x: 0, y: 0) }
    check(!tracker.begin("sixth", x: 0, y: 0), "sixth finger refused")
    // Walk the descriptor: collections must balance and the input bits must equal the report size.
    let d = [UInt8](TouchReport.descriptor(width: 1366, height: 768))
    var i = 0, depth = 0, bits = 0, size = 0, count = 0
    while i < d.count {
        let n = [0, 1, 2, 4][Int(d[i] & 3)], value = n > 0 ? Int(d[i + 1]) : 0
        switch d[i] & 0xfc {
        case 0xa0: depth += 1
        case 0xc0: depth -= 1
        case 0x74: size = value
        case 0x94: count = value
        case 0x80: bits += size * count
        default: break
        }
        i += 1 + n
    }
    check(depth == 0 && i == d.count && bits == 31 * 8, "HID descriptor: \(bits) bits")
}

func testSmallParts() {
    let frame = StreamFrame(kind: .audioMedia, flags: 1, sequence: 0xABCD, timestamp: 0x0102030405060708, payload: Data([1, 2, 3]))
    let parsed = StreamFrame.parseHeader(Data(frame.encoded.prefix(16)))!
    check(parsed.length == 3 && parsed.frame.kind == .audioMedia && parsed.frame.sequence == 0xABCD
          && parsed.frame.timestamp == 0x0102030405060708, "frame header")
    check(StreamFrame.parseHeader(hex("7fffffff 01 00 0000 0000000000000000")) == nil, "oversized frame")
    check(StreamFrame.parseHeader(hex("00000001 fe 00 0000 0000000000000000")) == nil, "unknown kind")

    let parser = RTSPParser()
    let raw = Data("SETUP rtsp://1.2.3.4:7000/session RTSP/1.0\r\nCSeq: 4\r\nContent-Length: 3\r\n\r\nabcGET /info RTSP/1.0\r\n\r\n".utf8)
    var requests = [RTSPRequest]()
    for byte in raw { parser.append(Data([byte])); while let r = try! parser.next() { requests.append(r) } }
    check(requests.count == 2 && requests[0].path == "/session" && requests[0].body == Data("abc".utf8)
          && requests[0].headers["cseq"] == "4" && requests[1].path == "/info", "RTSP parsing")
    let hostile = RTSPParser()
    hostile.append(Data("SETUP / RTSP/1.0\r\nContent-Length: -5\r\n\r\n".utf8))
    check((try? hostile.next()) == nil, "negative length")

    var policy = JitterPolicy(prebuffer: 0.04, limit: 0.1)
    check(policy.received(0.02) == .hold && policy.received(0.02) == .start && policy.received(0.02) == .play, "prebuffer")
    check(policy.received(0.05) == .drop, "backlog limit")
    check(!policy.played(0.04) && policy.played(0.02) && policy.received(0.02) == .hold, "underrun")

    var dog = Watchdog(timeout: 10, now: 0)
    check(!dog.isExpired(10) && dog.isExpired(10.1), "watchdog")
    dog.beat(10)
    check(!dog.isExpired(19), "watchdog beat")
    check(DisplayPreset.p768.codedWidth == 1376 && DisplayPreset.p600.codedHeight == 608 && DisplayPreset.p720.codedWidth == 1280, "coded size")
}

func testEngineStates() {
    let store = MemoryStore()
    func engine(paired: Bool) -> RTSPEngine {
        let info = ReceiverInfo(name: "T", deviceID: "x", publicKey: Data(), preset: .p720, requiresPairing: paired)
        return RTSPEngine(info: info, pairing: HAPPairing(store: store, pin: PairingPIN()), authenticator: { throw AuthError.missingCredential("leaf.cer") })
    }
    func send(_ e: RTSPEngine, _ line: String, _ body: String = "") -> String {
        let reply = try! e.consume(Data("\(line) RTSP/1.0\r\nCSeq: 1\r\nContent-Length: \(body.utf8.count)\r\n\r\n\(body)".utf8))
        return String(decoding: reply.prefix(12).suffix(3), as: UTF8.self)
    }
    let locked = engine(paired: true)
    check(send(locked, "SETUP /") == "470" && send(locked, "GET /info") == "200", "pairing required")
    let open = engine(paired: false)
    check(send(open, "RECORD /") == "455" && send(open, "TEARDOWN /") == "455", "wrong state")
    check(send(open, "SETUP /") == "200" && open.state == .ready, "setup")
    check(send(open, "RECORD /") == "200" && open.state == .recording, "record")
    check(send(open, "FEEDBACK /") == "200" && send(open, "SET_PARAMETER /", "volume: -12.5\r\n") == "200", "parameters")
    check(send(open, "SET_PARAMETER /", "volume: loud\r\n") == "400", "bad volume")
    check(send(open, "POST /auth-iap2") == "500" && send(open, "POST /fp-setup") == "501", "auth errors are reported")
    check(send(open, "TEARDOWN /") == "200" && open.state == .connected && open.session == nil, "teardown")
    check(send(open, "SETUP /", "not a plist") == "400" && send(open, "BREW /pot") == "405", "bad requests")
}

// MARK: Socket receiver for the end-to-end test

final class Simulator: RTSPEngineDelegate {
    let ports: ReceiverPorts
    var token = Data()
    let lock = NSLock()
    let videoFile: FileHandle
    init(base: UInt16, videoPath: String) {
        ports = ReceiverPorts(control: base, video: base + 1, audio: base + 2, event: base + 3, rawVideo: base + 4)
        FileManager.default.createFile(atPath: videoPath, contents: nil)
        videoFile = FileHandle(forWritingAtPath: videoPath)!
    }
    func engineShouldStartSession(_ engine: RTSPEngine) -> Bool { return true }
    func engine(_ engine: RTSPEngine, didSetup session: SessionDescription) {
        lock.lock(); token = session.token; lock.unlock()
        print("SETUP \(session.preset.title) \(session.streams.sorted()) encrypted=\(engine.isEncrypted)")
    }
    func engineDidStartRecording(_ engine: RTSPEngine) { print("RECORD") }
    func engine(_ engine: RTSPEngine, didSetVolume decibels: Float) { print("VOLUME \(decibels)") }
    func engine(_ engine: RTSPEngine, didSetMicrophone enabled: Bool) { print("MICROPHONE \(enabled)") }
    func engineDidTeardown(_ engine: RTSPEngine) { print("TEARDOWN") }

    /// Writes the picture back out as Annex-B, so ffmpeg can check that nothing was lost.
    func store(_ avcc: Data) {
        guard let unit = H264.parseAVCC(avcc) else { print("BAD UNIT"); return }
        var out = Data()
        for set in [unit.sps, unit.pps].compactMap({ $0 }) { out += Data([0, 0, 0, 1]) + set }
        var rest = Data(unit.pictureData)
        while rest.count > 4 {
            let n = rest.prefix(4).reduce(0) { $0 << 8 | Int($1) }
            out += Data([0, 0, 0, 1]) + rest.dropFirst(4).prefix(n)
            rest = Data(rest.dropFirst(4 + n))
        }
        videoFile.write(out)
    }

    func listen(_ port: UInt16, _ handler: @escaping (Int32) -> Void) {
        #if canImport(Glibc)
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        #endif
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = UInt32(0x7f000001).bigEndian
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        precondition(bound == 0 && Glibc_listen(fd) == 0, "cannot listen on \(port)")
        Thread.detachNewThread { while true { let c = accept(fd, nil, nil); Thread.detachNewThread { handler(c); close(c) } } }
    }
    func receive(_ fd: Int32, _ max: Int) -> Data {
        var b = [UInt8](repeating: 0, count: max)
        let n = recv(fd, &b, max, 0)
        return Data(b.prefix(Swift.max(0, n)))
    }
    func receiveExactly(_ fd: Int32, _ n: Int) -> Data? {
        var out = Data()
        while out.count < n { let d = receive(fd, n - out.count); if d.isEmpty { return nil }; out += d }
        return out
    }
    func transmit(_ fd: Int32, _ data: Data) {
        var rest = data
        while !rest.isEmpty {
            let n = rest.withUnsafeBytes { send(fd, $0.baseAddress!, $0.count, 0) }
            guard n > 0 else { return }
            rest = Data(rest.dropFirst(n))
        }
    }
    func readFrame(_ fd: Int32) -> StreamFrame? {
        guard let header = receiveExactly(fd, 16), let parsed = StreamFrame.parseHeader(header) else { return nil }
        var frame = parsed.frame
        if parsed.length > 0 { guard let body = receiveExactly(fd, parsed.length) else { return nil }; frame.payload = body }
        return frame
    }
    func authorized(_ fd: Int32) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let hello = readFrame(fd), hello.kind == .hello, constantTimeEqual(hello.payload, token) else { print("REJECTED"); return false }
        return true
    }

    func run() -> Never {
        let store = MemoryStore(), pin = PairingPIN()
        pin.onChange = { print("PIN \($0)") }
        listen(ports.control) { fd in
            let info = ReceiverInfo(name: "Simulator", deviceID: store.identifier, publicKey: Curve25519.ed25519PublicKey(seed: store.signingSeed),
                                    ports: self.ports, preset: .p720, requiresPairing: true)
            let engine = RTSPEngine(info: info, pairing: HAPPairing(store: store, pin: pin), authenticator: { IAP2Authenticator(credentials: FakeCredentials()) })
            engine.delegate = self
            while case let data = self.receive(fd, 65536), !data.isEmpty {
                guard let reply = try? engine.consume(data) else { print("CONTROL ERROR"); break }
                self.transmit(fd, reply)
            }
            engine.close()
        }
        listen(ports.video) { fd in
            guard self.authorized(fd) else { return }
            var frames = 0
            while var frame = self.readFrame(fd) {
                if frame.kind == .videoAnnexB { guard H264.convertAnnexBToAVCC(&frame.payload) else { print("BAD ANNEXB"); break } }
                self.store(frame.payload)
                frames += 1
            }
            print("VIDEO \(frames)")
        }
        listen(ports.audio) { fd in
            guard self.authorized(fd) else { return }
            var bytes = 0
            while let frame = self.readFrame(fd) {
                bytes += frame.payload.count
                self.transmit(fd, StreamFrame(kind: .microphone, flags: AudioFormatCode.mono16000.rawValue, payload: Data(count: 640)).encoded)
            }
            print("AUDIO \(bytes)")
        }
        listen(ports.event) { fd in
            guard self.authorized(fd) else { return }
            var tracker = TouchTracker<Int>()
            _ = tracker.begin(0, x: 640, y: 360)
            self.transmit(fd, StreamFrame(kind: .hidTouch, payload: tracker.report.encoded).encoded)
            self.transmit(fd, StreamFrame(kind: .hidTouch, payload: tracker.end([0])!.encoded).encoded)
            self.transmit(fd, StreamFrame(kind: .requestKeyframe).encoded)
            while !self.receive(fd, 1024).isEmpty {}
        }
        listen(ports.rawVideo) { fd in
            let assembler = AnnexBAssembler()
            var units = 0
            while case let data = self.receive(fd, 65536), !data.isEmpty { assembler.append(data) { units += 1; self.store($0) } }
            assembler.finish { units += 1; self.store($0) }
            print("RAW \(units)")
        }
        print("PIN \(pin.value)")
        while true { sleep(1000) }
    }
}
func Glibc_listen(_ fd: Int32) -> Int32 { return listen(fd, 4) }

signal(SIGPIPE, SIG_IGN)
if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "serve" {
    Simulator(base: UInt16(CommandLine.arguments[2])!, videoPath: CommandLine.arguments[3]).run()
}
testCrypto()
testAuth()
testBitstream()
testTouch()
testSmallParts()
testEngineStates()
print(failures == 0 ? "core tests passed" : "\(failures) core checks FAILED")
exit(failures == 0 ? 0 : 1)
