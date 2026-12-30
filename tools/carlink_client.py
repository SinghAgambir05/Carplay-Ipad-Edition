#!/usr/bin/env python3
"""Sender for CarLinkPad: pairs, sets up a session, streams H.264 and audio, prints touches.

  python3 carlink_client.py 192.168.1.20 --pin 123-45-678            # built-in 60 fps pattern and tone
  python3 carlink_client.py 192.168.1.20 --no-auth --video clip.h264 # receiver in Developer Loopback mode

It is also the reference for writing a bridge (for example from a Carlinkit dongle): import CarLink and
call send_video() with each Annex-B access unit. Needs: pip install cryptography; ffmpeg on PATH.
"""
import argparse, hashlib, hmac, json, os, plistlib, socket, struct, subprocess, sys, threading, time
from pathlib import Path

HELLO, VIDEO_AVCC, VIDEO_ANNEXB = 0, 1, 2
AUDIO_MEDIA, AUDIO_NAV, MICROPHONE, HID_TOUCH, REQUEST_KEYFRAME = 16, 17, 18, 32, 33
PRESETS = {"720p60": (1280, 720), "768p60": (1366, 768), "600p60": (1024, 600)}
N = int("""
ffffffffffffffffc90fdaa22168c234c4c6628b80dc1cd129024e088a67cc74
020bbea63b139b22514a08798e3404ddef9519b3cd3a431b302b0a6df25f1437
4fe1356d6d51c245e485b576625e7ec6f44c42e9a637ed6b0bff5cb6f406b7ed
ee386bfb5a899fa5ae9f24117c4b1fe649286651ece45b3dc2007cb8a163bf05
98da48361c55d39a69163fa8fd24cf5f83655d23dca3ad961c62f356208552bb
9ed529077096966d670c354e4abc9804f1746c08ca18217c32905e462e36ce3b
e39e772c180e86039b2783a2ec07a28fb5c55df06f4c52c9de2bcbf695581718
3995497cea956ae515d2261898fa051015728e5a8aaac42dad33170d04507a33
a85521abdf1cba64ecfb850458dbef0a8aea71575d060c7db3970f85a6e1e4c7
abf5ae8cdb0933d71e8c94e04a25619dcee3d2261ad2ee6bf12ffa06d98a0864
d87602733ec86a64521f2b18177b200cbbe117577a615d6c770988c0bad946e2
08e24fa074e5ab3143db5bfce0fd108e4b82d120a93ad2caffffffffffffffff""".replace("\n", ""), 16)


def H(*parts):
    return hashlib.sha512(b"".join(parts)).digest()


def pad(x):
    return x.to_bytes(384, "big")


def hkdf(key, salt, info):
    prk = hmac.new(salt.encode(), key, hashlib.sha512).digest()
    return hmac.new(prk, info.encode() + b"\1", hashlib.sha512).digest()[:32]


def tlv(items):
    out = b""
    for tag, value in items:
        for i in range(0, max(len(value), 1), 255):
            chunk = value[i:i + 255]
            out += bytes([tag, len(chunk)]) + chunk
    return out


def untlv(data):
    out, i, last, last_len = {}, 0, None, 0
    while i < len(data):
        tag, n = data[i], data[i + 1]
        value = data[i + 2:i + 2 + n]
        out[tag] = out[tag] + value if tag == last and last_len == 255 else value
        last, last_len, i = tag, n, i + 2 + n
    return out


class CarLink:
    def __init__(self, host, port=7000, identity_file=None):
        self.host, self.port, self.cseq = host, port, 0
        self.identity_file = Path(identity_file or Path.home() / ".carlinkpad.json")
        self.keys = None
        self.lock = threading.Lock()
        self.sequence = 0
        self.control = self._connect(port)

    def _connect(self, port):
        s = socket.create_connection((self.host, port), timeout=10)
        s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        s.settimeout(None)
        return s

    # --- control channel -------------------------------------------------------------------------
    def request(self, method, path="/", body=b"", content_type="application/octet-stream"):
        with self.lock:
            self.cseq += 1
            head = f"{method} {path} RTSP/1.0\r\nCSeq: {self.cseq}\r\nContent-Type: {content_type}\r\nContent-Length: {len(body)}\r\n\r\n"
            self._send(head.encode() + body)
            data = b""
            while b"\r\n\r\n" not in data:
                data += self._receive()
            head, body = data.split(b"\r\n\r\n", 1)
            lines = head.decode().split("\r\n")
            headers = {k.lower(): v.strip() for k, v in (line.split(":", 1) for line in lines[1:])}
            while len(body) < int(headers["content-length"]):
                body += self._receive()
            return int(lines[0].split()[1]), body

    def ok(self, *args, **kwargs):
        status, body = self.request(*args, **kwargs)
        if status != 200:
            raise RuntimeError(f"{args[0]} {args[1] if len(args) > 1 else ''} failed: {status} {body[:200]!r}")
        return body

    def _send(self, data):
        if not self.keys:
            return self.control.sendall(data)
        out = b""
        for i in range(0, len(data), 1024):
            chunk = data[i:i + 1024]
            length = struct.pack("<H", len(chunk))
            nonce = bytes(4) + struct.pack("<Q", self.keys["wn"])
            out += length + self.keys["w"].encrypt(nonce, chunk, length)
            self.keys["wn"] += 1
        self.control.sendall(out)

    def _receive(self):
        if self.keys:
            length = read_exactly(self.control, 2)
            sealed = read_exactly(self.control, struct.unpack("<H", length)[0] + 16)
            nonce = bytes(4) + struct.pack("<Q", self.keys["rn"])
            self.keys["rn"] += 1
            return self.keys["r"].decrypt(nonce, sealed, length)
        data = self.control.recv(65536)
        if not data:
            raise ConnectionError("receiver closed the control connection")
        return data

    # --- pairing ---------------------------------------------------------------------------------
    def authenticate(self, pin=None):
        """Pairs if a PIN is given or this receiver is unknown, then switches the channel to encrypted."""
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
        saved = json.loads(self.identity_file.read_text()) if self.identity_file.exists() else {"receivers": {}}
        if "seed" not in saved:
            saved["seed"], saved["id"] = os.urandom(32).hex(), os.urandom(8).hex()
        self.signer = Ed25519PrivateKey.from_private_bytes(bytes.fromhex(saved["seed"]))
        self.id = saved["id"].encode()
        receiver = plistlib.loads(self.ok("GET", "/info"))["deviceID"]
        if pin or receiver not in saved["receivers"]:
            pin = pin or input("PIN shown on the iPad: ").strip()
            saved["receivers"][receiver] = self._pair_setup(pin).hex()
            self.identity_file.write_text(json.dumps(saved))
            self.identity_file.chmod(0o600)
        self._pair_verify(bytes.fromhex(saved["receivers"][receiver]))

    def _pair_setup(self, pin):
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
        from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
        reply = untlv(self.ok("POST", "/pair-setup", tlv([(6, b"\1"), (0, b"\0")])))
        salt, B = reply[2], int.from_bytes(reply[3], "big")
        a = int.from_bytes(os.urandom(32), "big")
        A = pow(5, a, N)
        x = int.from_bytes(H(salt, H(b"Pair-Setup:", pin.encode())), "big")
        k = int.from_bytes(H(pad(N), pad(5)), "big")
        u = int.from_bytes(H(pad(A), pad(B)), "big")
        K = H(pad(pow(B - k * pow(5, x, N), a + u * x, N)))
        mixed = bytes(p ^ q for p, q in zip(H(pad(N)), H(b"\5")))
        proof = H(mixed, H(b"Pair-Setup"), salt, pad(A), pad(B), K)
        reply = untlv(self.ok("POST", "/pair-setup", tlv([(6, b"\3"), (3, pad(A)), (4, proof)])))
        if 7 in reply:
            raise PermissionError("wrong PIN (the iPad now shows a new one)")
        assert reply[4] == H(pad(A), proof, K), "receiver failed to prove it knows the PIN"
        key = hkdf(K, "Pair-Setup-Encrypt-Salt", "Pair-Setup-Encrypt-Info")
        public = self.signer.public_key().public_bytes_raw()
        signature = self.signer.sign(hkdf(K, "Pair-Setup-Controller-Sign-Salt", "Pair-Setup-Controller-Sign-Info") + self.id + public)
        sealed = ChaCha20Poly1305(key).encrypt(bytes(4) + b"PS-Msg05", tlv([(1, self.id), (3, public), (10, signature)]), None)
        reply = untlv(self.ok("POST", "/pair-setup", tlv([(6, b"\5"), (5, sealed)])))
        inner = untlv(ChaCha20Poly1305(key).decrypt(bytes(4) + b"PS-Msg06", reply[5], None))
        message = hkdf(K, "Pair-Setup-Accessory-Sign-Salt", "Pair-Setup-Accessory-Sign-Info") + inner[1] + inner[3]
        Ed25519PublicKey.from_public_bytes(inner[3]).verify(inner[10], message)
        return inner[3]

    def _pair_verify(self, receiver_key):
        from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
        from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey, X25519PublicKey
        from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
        secret = X25519PrivateKey.generate()
        ours = secret.public_key().public_bytes_raw()
        reply = untlv(self.ok("POST", "/pair-verify", tlv([(6, b"\1"), (3, ours)])))
        theirs = reply[3]
        shared = secret.exchange(X25519PublicKey.from_public_bytes(theirs))
        box = ChaCha20Poly1305(hkdf(shared, "Pair-Verify-Encrypt-Salt", "Pair-Verify-Encrypt-Info"))
        inner = untlv(box.decrypt(bytes(4) + b"PV-Msg02", reply[5], None))
        Ed25519PublicKey.from_public_bytes(receiver_key).verify(inner[10], theirs + inner[1] + ours)
        sealed = box.encrypt(bytes(4) + b"PV-Msg03", tlv([(1, self.id), (10, self.signer.sign(ours + self.id + theirs))]), None)
        if 7 in untlv(self.ok("POST", "/pair-verify", tlv([(6, b"\3"), (5, sealed)]))):
            raise PermissionError("the iPad does not know this computer; pair again with --pin")
        self.keys = {"r": ChaCha20Poly1305(hkdf(shared, "Control-Salt", "Control-Read-Encryption-Key")), "rn": 0,
                     "w": ChaCha20Poly1305(hkdf(shared, "Control-Salt", "Control-Write-Encryption-Key")), "wn": 0}

    # --- session ---------------------------------------------------------------------------------
    def setup(self, preset=None):
        body = {"streams": [{"type": t} for t in (110, 100, 101)]}
        if preset:
            body["display"] = dict(zip(("widthPixels", "heightPixels"), PRESETS[preset]))
        plist = "application/x-apple-binary-plist"
        self.session = plistlib.loads(self.ok("SETUP", "/session", plistlib.dumps(body, fmt=plistlib.FMT_BINARY), plist))
        ports = {s["type"]: s["dataPort"] for s in self.session["streams"]}
        self.video, self.audio, self.event = (self._connect(p) for p in (ports[110], ports[100], self.session["eventPort"]))
        for s in (self.video, self.audio, self.event):
            s.sendall(frame(HELLO, self.session["streamToken"]))
        self.ok("RECORD", "/session")
        threading.Thread(target=self._heartbeat, daemon=True).start()
        return self.session

    def _heartbeat(self):
        while True:
            time.sleep(2)
            try:
                self.ok("FEEDBACK", "/session")
            except (OSError, RuntimeError, ConnectionError):
                return

    def _next(self):
        self.sequence = (self.sequence + 1) & 0xFFFF
        return self.sequence

    def send_video(self, access_unit):
        """One complete Annex-B access unit."""
        self.video.sendall(frame(VIDEO_ANNEXB, access_unit, sequence=self._next()))

    def send_audio(self, pcm, format_code=1, navigation=False):
        """Interleaved s16le. Format codes: 0 = 44.1k stereo, 1 = 48k stereo, 2 = 16k mono, 3 = 24k mono."""
        self.audio.sendall(frame(AUDIO_NAV if navigation else AUDIO_MEDIA, pcm, format_code))

    def frames(self, sock):
        while True:
            try:
                length, kind, flags, sequence, timestamp = struct.unpack(">IBBHQ", read_exactly(sock, 16))
                yield kind, read_exactly(sock, length)
            except (OSError, ConnectionError):
                return

    def close(self):
        self.ok("TEARDOWN", "/session")
        for s in (self.video, self.audio, self.event, self.control):
            s.close()


def read_exactly(sock, n):
    out = b""
    while len(out) < n:
        data = sock.recv(n - len(out))
        if not data:
            raise ConnectionError("receiver closed the connection")
        out += data
    return out


def frame(kind, payload=b"", flags=0, sequence=0):
    return struct.pack(">IBBHQ", len(payload), kind, flags, sequence, time.monotonic_ns() // 1000) + payload


def access_units(chunks):
    """Splits an Annex-B stream into access units, keeping start codes. Expects an access unit delimiter per frame."""
    marker, buffer = b"\0\0\0\1\x09", b""
    for chunk in chunks:
        buffer += chunk
        while (cut := buffer.find(marker, 1)) > 0:
            yield buffer[:cut]
            buffer = buffer[cut:]
    if buffer:
        yield buffer


def ffmpeg_video(source, size):
    w, h = size
    pattern = ["-f", "lavfi", "-i", f"testsrc2=size={w}x{h}:rate=60"]
    encode = ["-an", "-c:v", "libx264", "-preset", "ultrafast", "-tune", "zerolatency", "-profile:v", "baseline",
              "-pix_fmt", "yuv420p", "-b:v", "8M", "-maxrate", "8M", "-bufsize", "1M", "-g", "60"]
    copy = ["-an", "-c:v", "copy"]
    return subprocess.Popen(["ffmpeg", "-loglevel", "error", "-re", *(["-i", source] if source else pattern), *(copy if source else encode),
                             "-bsf:v", "h264_metadata=aud=insert", "-f", "h264", "-"], stdout=subprocess.PIPE)


def tone(hz, seconds=0.02, rate=48000, start=0):
    import math
    n = int(rate * seconds)
    return b"".join(struct.pack("<hh", v, v) for v in (int(8000 * math.sin(2 * math.pi * hz * (start + i) / rate)) for i in range(n)))


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("host")
    p.add_argument("--port", type=int, default=7000)
    p.add_argument("--pin", help="pair with the PIN shown on the iPad")
    p.add_argument("--no-auth", action="store_true", help="receiver is in Developer Loopback mode")
    p.add_argument("--preset", choices=PRESETS)
    p.add_argument("--video", help="H.264 file or URL to send instead of the test pattern")
    p.add_argument("--seconds", type=float, default=0, help="stop after this long (default: until Ctrl-C)")
    p.add_argument("--tone", action="store_true", help="play a tone, with a navigation beep every 5 seconds")
    p.add_argument("--mic", help="record the iPad's microphone to this raw s16le 16 kHz mono file")
    p.add_argument("--identity", help="pairing file (default ~/.carlinkpad.json)")
    a = p.parse_args()

    link = CarLink(a.host, a.port, a.identity)
    if not a.no_auth:
        link.authenticate(a.pin)
    session = link.setup(a.preset)
    size = session["display"]["widthPixels"], session["display"]["heightPixels"]
    print(f"session ready: {size[0]}x{size[1]} encrypted-control={bool(link.keys)}", flush=True)

    def events():
        for kind, payload in link.frames(link.event):
            if kind == HID_TOUCH:
                contacts = [struct.unpack_from("<BBHH", payload, 2 + 6 * i) for i in range(payload[1])]
                print("touch", [("down" if down else "up", cid, x, y) for down, cid, x, y in contacts], flush=True)
            elif kind == REQUEST_KEYFRAME:
                print("keyframe requested", flush=True)

    def microphone():
        out = open(a.mic, "wb") if a.mic else None
        for kind, payload in link.frames(link.audio):
            if out and kind == MICROPHONE:
                out.write(payload)
                out.flush()

    def play():
        started, i = time.monotonic(), 0
        while True:
            link.send_audio(tone(440, start=i * 960))
            if i % 250 < 25:
                link.send_audio(tone(880, start=i * 960), navigation=True)
            i += 1
            time.sleep(max(0, started + i * 0.02 - time.monotonic()))

    def quietly(work):
        try:
            work()
        except OSError:
            pass

    jobs = [events, microphone] + ([play] if a.tone else [])
    for job in jobs:
        threading.Thread(target=quietly, args=(job,), daemon=True).start()
    if a.mic:
        link.ok("SET_PARAMETER", "/session", b"microphone: on\r\n", "text/parameters")

    encoder, count, started = ffmpeg_video(a.video, size), 0, time.monotonic()
    try:
        for unit in access_units(iter(lambda: encoder.stdout.read1(65536), b"")):
            link.send_video(unit)
            count += 1
            if a.seconds and time.monotonic() - started > a.seconds:
                break
    except KeyboardInterrupt:
        pass
    finally:
        encoder.kill()
    link.close()
    print(f"sent {count} frames, {count / (time.monotonic() - started):.1f} fps", flush=True)


if __name__ == "__main__":
    sys.exit(main())
