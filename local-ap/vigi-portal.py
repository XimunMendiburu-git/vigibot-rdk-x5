#!/usr/bin/env python3
"""Local robot portal: status, Wi-Fi client config, drive + H.264 preview."""
from __future__ import annotations

import json
import os
import queue
import signal
import socket
import struct
import subprocess
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

HOST = os.environ.get("VIGI_PORTAL_HOST", "0.0.0.0")
PORT = int(os.environ.get("VIGI_PORTAL_PORT", "80"))
STATIC = Path(__file__).resolve().parent / "static"
WIFI_IFACE = os.environ.get("VIGI_WIFI_IFACE", "wlan0")
VIDEO_PORT = int(os.environ.get("VIGI_LOCAL_VIDEO_PORT", "8050"))
ENCODE = os.environ.get("VIGI_ENCODE", "/usr/local/vigiclient/vigi-encode-x264")
GPIO_SOCK = os.environ.get("VIGI_GPIO_SOCK", "/run/vigi-gpio.sock")
GPIO_HELPER = os.environ.get("VIGI_GPIO_HELPER", "/usr/local/vigiclient/rdk-gpio-helper")
AP_SSID = os.environ.get("AP_SSID", "Robot-X5")
AP_PASS = os.environ.get("AP_PASS", "robotx5ap")
AP_ADDR = os.environ.get("AP_ADDR", "10.42.0.1")

# BCM pins from the official Vigibot hardware map
WHEELS = (
    (22, 23),  # front left
    (24, 25),  # front right
    (16, 17),  # rear left
    (26, 27),  # rear right
)
SERVO_PAN = 5
SERVO_TILT = 6
BUZZER = 4

CAPTIVE_PATHS = {
    "/generate_204",
    "/gen_204",
    "/hotspot-detect.html",
    "/library/test/success.html",
    "/ncsi.txt",
    "/connecttest.txt",
    "/redirect",
    "/canonical.html",
    "/success.txt",
}

_lock = threading.Lock()
_gpio_lock = threading.Lock()
_last_cmd = 0.0
_encoder = None
_gpio_helper = None
_gpio_sock = None
_video_clients: list = []
_mjpeg_clients: list = []
_stop = False
_tap_connected = False
_last_tap_data = 0.0
_h264_gop = bytearray()
_ffmpeg = None
_video_bytes = 0
_last_jpeg = b""
_portal_started = time.time()


def sh(args, timeout=20):
    return subprocess.run(
        args, capture_output=True, text=True, timeout=timeout, check=False
    )


def read_text(path, default=""):
    try:
        return Path(path).read_text(encoding="utf-8", errors="ignore").strip()
    except OSError:
        return default


def cpu_pct():
    def snap():
        parts = read_text("/proc/stat").splitlines()[0].split()
        nums = [int(x) for x in parts[1:]]
        idle = nums[3] + nums[4]
        return idle, sum(nums)

    a_idle, a_tot = snap()
    time.sleep(0.12)
    b_idle, b_tot = snap()
    dt = max(b_tot - a_tot, 1)
    return round(100.0 * (1.0 - (b_idle - a_idle) / dt), 1)


def wifi_info():
    out = sh(["nmcli", "-t", "-f", "ACTIVE,SSID,SIGNAL,DEVICE", "dev", "wifi"]).stdout
    active = {"ssid": "", "signal": 0, "device": WIFI_IFACE}
    for line in out.splitlines():
        bits = line.split(":")
        if len(bits) >= 4 and bits[0] == "oui":
            active = {"ssid": bits[1], "signal": int(bits[2] or 0), "device": bits[3]}
            break
        if len(bits) >= 4 and bits[0] in ("yes", "oui"):
            active = {"ssid": bits[1], "signal": int(bits[2] or 0), "device": bits[3]}
            break
    ip = ""
    for line in sh(["ip", "-4", "-br", "addr", "show", WIFI_IFACE]).stdout.split():
        if "/" in line:
            ip = line.split("/")[0]
    return {**active, "ip": ip}


def status():
    temp_raw = read_text("/sys/class/thermal/thermal_zone0/temp", "0")
    try:
        temp = round(int(temp_raw) / 1000.0, 1)
    except ValueError:
        temp = 0.0
    return {
        "ok": True,
        "time": int(time.time()),
        "hostname": socket.gethostname(),
        "temp_c": temp,
        "cpu_pct": cpu_pct(),
        "wifi": wifi_info(),
        "ap": {"ssid": AP_SSID, "password": AP_PASS, "url": f"http://{AP_ADDR}/"},
        "vigiclient": sh(["systemctl", "is-active", "vigiclient"]).stdout.strip(),
        "encoder": (_encoder is not None and _encoder.poll() is None)
        or tap_alive(),
        "video_source": (
            "vigibot" if tap_alive() and not (_encoder and _encoder.poll() is None)
            else "local" if _encoder and _encoder.poll() is None
            else "none"
        ),
        "video_bytes": _video_bytes,
        "usb_ip": "192.168.128.10",
    }


def wifi_scan():
    sh(["nmcli", "dev", "wifi", "rescan", "ifname", WIFI_IFACE])
    time.sleep(1.2)
    out = sh(
        [
            "nmcli",
            "-t",
            "-f",
            "IN-USE,SSID,SIGNAL,SECURITY",
            "dev",
            "wifi",
            "list",
            "ifname",
            WIFI_IFACE,
        ]
    ).stdout
    seen = {}
    for line in out.splitlines():
        bits = line.split(":")
        if len(bits) < 4:
            continue
        ssid = bits[1]
        if not ssid or ssid in seen:
            continue
        seen[ssid] = {
            "ssid": ssid,
            "signal": int(bits[2] or 0),
            "security": bits[3],
            "in_use": bits[0] in ("*", "oui", "yes"),
        }
    return sorted(seen.values(), key=lambda x: -x["signal"])


def wifi_connect(ssid, password):
    if not ssid:
        return {"ok": False, "error": "ssid required"}
    args = ["nmcli", "dev", "wifi", "connect", ssid, "ifname", WIFI_IFACE]
    if password:
        args.extend(["password", password])
    r = sh(args, timeout=40)
    ok = r.returncode == 0
    return {
        "ok": ok,
        "error": (r.stderr or r.stdout).strip() if not ok else "",
        "wifi": wifi_info(),
    }


def helper_running():
    return bool(sh(["pgrep", "-x", "rdk-gpio-helper"]).stdout.strip())


def ensure_gpio_helper():
    global _gpio_helper
    if os.path.exists(GPIO_SOCK):
        return True
    if helper_running():
        return True
    if not os.path.isfile(GPIO_HELPER):
        return False
    _gpio_helper = subprocess.Popen(
        [GPIO_HELPER],
        stdin=subprocess.PIPE,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        env=os.environ.copy(),
    )
    for _ in range(20):
        time.sleep(0.1)
        if os.path.exists(GPIO_SOCK):
            return True
    return os.path.exists(GPIO_SOCK)


def gpio_connect():
    global _gpio_sock
    if _gpio_sock:
        return True
    try:
        sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        sock.settimeout(0.3)
        sock.connect(GPIO_SOCK)
        _gpio_sock = sock
        return True
    except OSError:
        _gpio_sock = None
        return False


def gpio_send(line):
    global _gpio_sock
    with _gpio_lock:
        if not gpio_connect():
            return False
        try:
            _gpio_sock.sendall((line.rstrip() + "\n").encode("utf-8"))
            return True
        except OSError:
            try:
                _gpio_sock.close()
            except OSError:
                pass
            _gpio_sock = None
            return False


def clamp(v, lo, hi):
    return lo if v < lo else hi if v > hi else v


def wheel(pins, value):
    a, b = pins
    pwm = int(round(abs(value) * 255 / 100.0))
    pwm = clamp(pwm, 0, 255)
    if value > 4:
        gpio_send(f"pwm {a} {pwm}")
        gpio_send(f"out {b} 0")
    elif value < -4:
        gpio_send(f"out {a} 0")
        gpio_send(f"pwm {b} {pwm}")
    else:
        gpio_send(f"out {a} 1")
        gpio_send(f"out {b} 1")


def apply_drive(drive, turn, pan, tilt, buzzer):
    global _last_cmd
    drive = clamp(float(drive), -100, 100)
    turn = clamp(float(turn), -100, 100)
    left = clamp(drive + turn, -100, 100)
    right = clamp(drive - turn, -100, 100)
    for pins, val in zip(WHEELS, (left, right, left, right)):
        wheel(pins, val)
    pan_us = int(1500 + clamp(float(pan), -100, 100) * 8)
    tilt_us = int(1500 + clamp(float(tilt), -100, 100) * 8)
    gpio_send(f"servo {SERVO_PAN} {clamp(pan_us, 500, 2500)}")
    gpio_send(f"servo {SERVO_TILT} {clamp(tilt_us, 500, 2500)}")
    gpio_send(f"pwm {BUZZER} {180 if buzzer else 0}")
    _last_cmd = time.time()


def failsafe_loop():
    global _last_cmd
    while not _stop:
        time.sleep(0.2)
        if _last_cmd and time.time() - _last_cmd > 0.5:
            apply_drive(0, 0, 0, 0, False)
            _last_cmd = 0.0


def other_encoder_running():
    """True when Vigibot already owns CSI.

    Process comm is 15 chars, so ``pgrep -x vigi-encode-pose`` never matches
    (the name is truncated to vigi-encode-pos). Use cmdline instead.
    """
    mine = {_encoder.pid} if _encoder and _encoder.poll() is None else set()
    r = sh(["pgrep", "-a", "vigi-encode"])
    for line in r.stdout.splitlines():
        parts = line.split(None, 1)
        if not parts or not parts[0].isdigit():
            continue
        pid = int(parts[0])
        if pid in mine:
            continue
        cmd = parts[1] if len(parts) > 1 else ""
        if "pgrep" in cmd:
            continue
        if "/usr/local/vigiclient/vigi-encode-" in cmd or cmd.startswith(
            "vigi-encode-"
        ):
            return True
    return False


def start_encoder():
    """Hotspot never opens CSI. It only relays Vigibot's TAP on :8050."""
    return other_encoder_running() or tap_alive()


def stop_encoder():
    global _encoder
    if _encoder and _encoder.poll() is None:
        _encoder.terminate()
        try:
            _encoder.wait(timeout=2)
        except subprocess.TimeoutExpired:
            _encoder.kill()
    _encoder = None
    # Drop leftover local encoders so Vigibot can take CSI back.
    for line in sh(["pgrep", "-a", "vigi-encode-x264"]).stdout.splitlines():
        if "640 480 15 800000" in line:
            pid = line.split()[0]
            if pid.isdigit():
                try:
                    os.kill(int(pid), signal.SIGTERM)
                except OSError:
                    pass


def supervise_loop():
    """Never grab the camera. Kill leftover local previews; wait for TAP."""
    while not _stop:
        try:
            ensure_gpio_helper()
            stop_encoder()
        except Exception as exc:
            print("supervise:", exc, flush=True)
        time.sleep(2)


def video_accept_loop():
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", VIDEO_PORT))
    srv.listen(2)
    srv.settimeout(1.0)
    while not _stop:
        try:
            conn, _ = srv.accept()
        except socket.timeout:
            continue
        try:
            conn.setsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE, 1)
        except OSError:
            pass
        threading.Thread(target=pump_h264, args=(conn,), daemon=True).start()
    srv.close()


def _is_idr(data):
    i = 0
    while i + 4 < len(data):
        if data[i : i + 4] == b"\x00\x00\x00\x01":
            return (data[i + 4] & 0x1F) in (5, 7)
        i += 1
    return False


def _remember_h264(data):
    global _h264_gop
    if _is_idr(data):
        _h264_gop = bytearray(data)
    elif len(_h264_gop) < 2_000_000:
        _h264_gop.extend(data)


def _feed_ffmpeg(data):
    global _ffmpeg
    if not _ffmpeg or _ffmpeg.poll() is not None:
        return
    try:
        _ffmpeg.stdin.write(data)
        _ffmpeg.stdin.flush()
    except OSError:
        stop_ffmpeg()


def start_ffmpeg():
    global _ffmpeg
    if _ffmpeg and _ffmpeg.poll() is None:
        return
    _ffmpeg = subprocess.Popen(
        [
            "ffmpeg",
            "-hide_banner",
            "-loglevel",
            "error",
            "-fflags",
            "nobuffer+discardcorrupt",
            "-flags",
            "low_delay",
            "-f",
            "h264",
            "-i",
            "pipe:0",
            "-an",
            "-vf",
            "scale=640:480",
            "-r",
            "12",
            "-q:v",
            "8",
            "-f",
            "image2pipe",
            "-vcodec",
            "mjpeg",
            "pipe:1",
        ],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        bufsize=0,
    )
    if _h264_gop:
        try:
            _ffmpeg.stdin.write(bytes(_h264_gop))
            _ffmpeg.stdin.flush()
        except OSError:
            stop_ffmpeg()
            return
    threading.Thread(target=_ffmpeg_reader, daemon=True).start()


def stop_ffmpeg():
    global _ffmpeg
    proc = _ffmpeg
    _ffmpeg = None
    if not proc:
        return
    try:
        if proc.stdin:
            proc.stdin.close()
    except OSError:
        pass
    proc.terminate()
    try:
        proc.wait(timeout=1.5)
    except subprocess.TimeoutExpired:
        proc.kill()


def _ffmpeg_reader():
    global _last_jpeg
    proc = _ffmpeg
    if not proc or not proc.stdout:
        return
    buf = b""
    while not _stop and proc.poll() is None:
        chunk = proc.stdout.read(4096)
        if not chunk:
            break
        buf += chunk
        while True:
            soi = buf.find(b"\xff\xd8")
            eoi = buf.find(b"\xff\xd9")
            if soi < 0 or eoi < 0 or eoi < soi:
                if soi > 0:
                    buf = buf[soi:]
                elif len(buf) > 1_500_000:
                    buf = buf[-128:]
                break
            jpg = buf[soi : eoi + 2]
            buf = buf[eoi + 2 :]
            _last_jpeg = jpg
            dead = []
            with _lock:
                for q in list(_mjpeg_clients):
                    try:
                        q.put_nowait(jpg)
                    except queue.Full:
                        try:
                            q.get_nowait()
                            q.put_nowait(jpg)
                        except queue.Empty:
                            dead.append(q)
                        except queue.Full:
                            dead.append(q)
                for q in dead:
                    if q in _mjpeg_clients:
                        _mjpeg_clients.remove(q)


def tap_alive():
    return _tap_connected and (time.time() - _last_tap_data) < 3.0


def pump_h264(conn):
    global _tap_connected, _video_bytes, _last_tap_data
    _tap_connected = True
    _last_tap_data = time.time()
    idle = 0.0
    try:
        conn.settimeout(1.0)
        while not _stop:
            try:
                data = conn.recv(65536)
            except socket.timeout:
                idle += 1.0
                if idle >= 3.0:
                    break
                continue
            if not data:
                break
            idle = 0.0
            _last_tap_data = time.time()
            _video_bytes += len(data)
            _remember_h264(data)
            _feed_ffmpeg(data)
            dead = []
            with _lock:
                for ws in list(_video_clients):
                    try:
                        ws.send_bin(data)
                    except OSError:
                        dead.append(ws)
                for ws in dead:
                    if ws in _video_clients:
                        _video_clients.remove(ws)
    finally:
        _tap_connected = False
        conn.close()


class Ws:
    def __init__(self, sock):
        self.sock = sock

    def send_bin(self, payload):
        header = bytearray([0x82])
        n = len(payload)
        if n < 126:
            header.append(n)
        elif n < 65536:
            header.append(126)
            header.extend(struct.pack("!H", n))
        else:
            header.append(127)
            header.extend(struct.pack("!Q", n))
        self.sock.sendall(header + payload)

    def close(self):
        try:
            self.sock.close()
        except OSError:
            pass


def ws_handshake(handler):
    key = handler.headers.get("Sec-WebSocket-Key")
    if not key:
        handler.send_error(400)
        return None
    import base64
    import hashlib

    accept = base64.b64encode(
        hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()
    ).decode()
    handler.send_response(101)
    handler.send_header("Upgrade", "websocket")
    handler.send_header("Connection", "Upgrade")
    handler.send_header("Sec-WebSocket-Accept", accept)
    handler.end_headers()
    return Ws(handler.connection)


class Handler(BaseHTTPRequestHandler):
    server_version = "vigi-portal/1.0"

    def log_message(self, fmt, *args):
        return

    def _redirect(self, loc="/"):
        self.send_response(302)
        self.send_header("Location", loc)
        self.end_headers()

    def _json(self, obj, code=200):
        raw = json.dumps(obj).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(raw)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(raw)

    def _file(self, rel, ctype):
        path = STATIC / rel
        if not path.is_file():
            self.send_error(404)
            return
        data = path.read_bytes()
        self.send_response(200)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        path = urlparse(self.path).path
        if path in CAPTIVE_PATHS or path.startswith("/generate_204"):
            self._redirect("/")
            return
        if path in ("/", "/index.html"):
            self._file("index.html", "text/html; charset=utf-8")
            return
        if path in ("/control", "/control.html"):
            self._file("control.html", "text/html; charset=utf-8")
            return
        if path == "/style.css":
            self._file("style.css", "text/css")
            return
        if path == "/portal.js":
            self._file("portal.js", "application/javascript")
            return
        if path == "/control.js":
            self._file("control.js", "application/javascript")
            return
        if path == "/theme.js":
            self._file("theme.js", "application/javascript")
            return
        if path == "/api/status":
            self._json(status())
            return
        if path == "/api/wifi/scan":
            self._json({"ok": True, "networks": wifi_scan()})
            return
        if path == "/stream.mjpg":
            start_encoder()
            start_ffmpeg()
            self.send_response(200)
            self.send_header(
                "Content-Type", "multipart/x-mixed-replace; boundary=frame"
            )
            self.send_header("Cache-Control", "no-cache, no-store")
            self.send_header("Pragma", "no-cache")
            self.end_headers()
            q = queue.Queue(maxsize=2)
            if _last_jpeg:
                try:
                    q.put_nowait(_last_jpeg)
                except queue.Full:
                    pass
            with _lock:
                _mjpeg_clients.append(q)
            try:
                while not _stop:
                    try:
                        jpg = q.get(timeout=2.0)
                    except queue.Empty:
                        if _last_jpeg:
                            jpg = _last_jpeg
                        else:
                            continue
                    header = (
                        b"--frame\r\nContent-Type: image/jpeg\r\nContent-Length: "
                        + str(len(jpg)).encode()
                        + b"\r\n\r\n"
                    )
                    self.wfile.write(header)
                    self.wfile.write(jpg)
                    self.wfile.write(b"\r\n")
            except (BrokenPipeError, ConnectionResetError, OSError):
                pass
            finally:
                with _lock:
                    if q in _mjpeg_clients:
                        _mjpeg_clients.remove(q)
                if not _mjpeg_clients:
                    threading.Timer(2.0, stop_ffmpeg).start()
            return
        if path == "/ws/video":
            if self.headers.get("Upgrade", "").lower() != "websocket":
                self.send_error(400)
                return
            ws = ws_handshake(self)
            if not ws:
                return
            start_encoder()
            with _lock:
                _video_clients.append(ws)
            try:
                while not _stop:
                    time.sleep(1)
            finally:
                with _lock:
                    if ws in _video_clients:
                        _video_clients.remove(ws)
                ws.close()
            return
        self.send_error(404)

    def do_POST(self):
        path = urlparse(self.path).path
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b"{}"
        try:
            body = json.loads(raw.decode("utf-8", "replace") or "{}")
        except json.JSONDecodeError:
            body = parse_qs(raw.decode("utf-8", "replace"))
        if not isinstance(body, dict):
            body = {}
        if path == "/api/wifi/connect":
            ssid = body.get("ssid") if isinstance(body.get("ssid"), str) else ""
            password = body.get("password") if isinstance(body.get("password"), str) else ""
            self._json(wifi_connect(ssid, password))
            return
        if path == "/api/drive":
            apply_drive(
                body.get("drive", 0),
                body.get("turn", 0),
                body.get("pan", 0),
                body.get("tilt", 0),
                bool(body.get("buzzer", False)),
            )
            self._json({"ok": True})
            return
        self.send_error(404)


def main():
    global _stop
    threading.Thread(target=failsafe_loop, daemon=True).start()
    threading.Thread(target=video_accept_loop, daemon=True).start()
    threading.Thread(target=supervise_loop, daemon=True).start()
    httpd = ThreadingHTTPServer((HOST, PORT), Handler)

    def _quit(*_):
        global _stop
        _stop = True
        stop_encoder()
        stop_ffmpeg()
        threading.Thread(target=httpd.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, _quit)
    signal.signal(signal.SIGINT, _quit)
    print(f"vigi-portal http://{HOST}:{PORT}/", flush=True)
    httpd.serve_forever()


if __name__ == "__main__":
    main()
