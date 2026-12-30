"""Runs tools/carlink_client.py against the Swift core over real sockets and checks the video frame by frame."""
import subprocess, sys, tempfile, threading, time
from pathlib import Path

binary, tmp = sys.argv[1], Path(tempfile.mkdtemp())
client = [sys.executable, str(Path(__file__).parent.parent / "tools/carlink_client.py"), "127.0.0.1"]
BASE = 17100


def run(*cmd, **kw):
    return subprocess.run([str(c) for c in cmd], check=True, capture_output=True, text=True, timeout=120, **kw).stdout


def framemd5(path):
    out = run("ffmpeg", "-loglevel", "error", "-i", path, "-f", "framemd5", "-")
    return [line.split(",")[-1].strip() for line in out.splitlines() if not line.startswith("#")]


class Receiver:
    def __init__(self, name, port):
        self.video, self.lines = tmp / f"{name}.h264", []
        self.process = subprocess.Popen([binary, "serve", str(port), str(self.video)], stdout=subprocess.PIPE, text=True)
        threading.Thread(target=lambda: self.lines.extend(iter(self.process.stdout.readline, "")), daemon=True).start()
        self.wait("PIN")

    def wait(self, prefix):
        for _ in range(200):
            for line in reversed(self.lines):
                if line.startswith(prefix):
                    return line.split(maxsplit=1)[-1].strip()
            time.sleep(0.05)
        raise AssertionError(f"no {prefix} in {self.lines}")


# Two seconds at each awkward shape: several slices per frame, and sizes that are not multiples of 16.
source = tmp / "source.h264"
run("ffmpeg", "-loglevel", "error", "-f", "lavfi", "-i", "testsrc2=size=1366x768:rate=60:duration=2", "-c:v", "libx264", "-preset", "ultrafast",
    "-tune", "zerolatency", "-pix_fmt", "yuv420p", "-x264-params", "slices=4", "-g", "30", "-f", "h264", source)
expected = framemd5(source)
assert len(expected) == 120

receiver = Receiver("paired", BASE)
identity = ["--port", str(BASE), "--identity", str(tmp / "identity.json")]
wrong = subprocess.run(client + identity + ["--pin", "000-00-000"], capture_output=True, text=True)
assert "wrong PIN" in wrong.stderr, wrong.stderr
pin = receiver.wait("PIN")
out = run(*client, *identity, "--pin", pin, "--preset", "768p60", "--video", source, "--tone", "--mic", tmp / "mic.raw")
assert "encrypted-control=True" in out and "('down', 0, 640, 360)" in out and "('up', 0, 640, 360)" in out and "keyframe requested" in out, out
assert receiver.wait("SETUP") == "768p60 [100, 101, 110] encrypted=true" and receiver.wait("MICROPHONE") == "true"
assert receiver.wait("VIDEO") == "120" and int(receiver.wait("AUDIO")) > 100_000 and (tmp / "mic.raw").stat().st_size > 10_000
assert framemd5(receiver.video) == expected, "video changed on the framed path"
assert not any(bad in "".join(receiver.lines) for bad in ("BAD", "REJECTED", "ERROR")), receiver.lines
run(*client, *identity, "--seconds", "1")   # second connection: no PIN needed
receiver.process.kill()
print("framed path passed: pairing, encryption, 120/120 frames bit-exact, touch, audio, microphone")

receiver = Receiver("raw", BASE + 10)
run("ffmpeg", "-loglevel", "error", "-i", source, "-c", "copy", "-f", "h264", f"tcp://127.0.0.1:{BASE + 14}")
assert receiver.wait("RAW") == "120"
assert framemd5(receiver.video) == expected, "video changed on the raw path"
receiver.process.kill()
print("raw ffmpeg path passed: 120/120 frames bit-exact")
