#!/usr/bin/env python3
"""Local robot portal: status, Wi-Fi client config, drive + H.264 preview."""
from __future__ import annotations

import contextlib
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
# rdk = RDK X5 (rdk-gpio-helper + TAP encode). pi = Raspberry Pi (pigpio + V4L2).
PLATFORM = os.environ.get("VIGI_PLATFORM", "rdk").strip().lower()
if PLATFORM in ("raspberry", "raspberrypi", "rpi"):
    PLATFORM = "pi"
WIFI_IFACE = os.environ.get(
    "VIGI_WIFI_IFACE", "wlan1" if PLATFORM == "pi" else "wlan0"
)
VIDEO_PORT = int(os.environ.get("VIGI_LOCAL_VIDEO_PORT", "8050"))
ENCODE = os.environ.get("VIGI_ENCODE", "/usr/local/vigiclient/vigi-encode-x264")
GPIO_SOCK = os.environ.get("VIGI_GPIO_SOCK", "/run/vigi-gpio.sock")
GPIO_HELPER = os.environ.get("VIGI_GPIO_HELPER", "/usr/local/vigiclient/rdk-gpio-helper")
AP_ENV = Path(os.environ.get("VIGI_AP_ENV", "/usr/local/vigiclient/local-ap/ap.env"))
ROBOT_JSON = Path(os.environ.get("VIGI_ROBOT_JSON", "/etc/vigibot/robot.json"))
ROBOT_JSON_ALT = Path("/usr/local/vigiclient/robot.json")
ROBOT_JSON_BOOT = Path("/boot/robot.json")
AP_ADDR = os.environ.get("AP_ADDR", "10.42.0.1")
LOCAL_DRIVE_LOCK = Path(os.environ.get("VIGI_LOCAL_DRIVE_LOCK", "/run/vigi-local-drive"))
PI_CAMERA = os.environ.get("VIGI_PI_CAMERA", "/dev/video0")
PI_CAM_W = int(os.environ.get("VIGI_PI_CAM_W", "640"))
PI_CAM_H = int(os.environ.get("VIGI_PI_CAM_H", "480"))
PI_CAM_FPS = int(os.environ.get("VIGI_PI_CAM_FPS", "15"))
_pi_modes: set[int] = set()


def _parse_env_file(path: Path) -> dict:
    out = {}
    if not path.is_file():
        return out
    try:
        for line in path.read_text(encoding="utf-8", errors="ignore").splitlines():
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            out[k.strip()] = v.strip().strip('"').strip("'")
    except OSError:
        pass
    return out


def load_ap_identity():
    env = _parse_env_file(AP_ENV)
    ssid = env.get("AP_SSID") or os.environ.get("AP_SSID", "Robot-X5")
    password = env.get("AP_PASS") or os.environ.get("AP_PASS", "robotx5ap")
    sync_raw = env.get("SYNC_ROBOT", os.environ.get("SYNC_ROBOT", "1"))
    sync = str(sync_raw).strip().lower() not in ("0", "false", "no", "off")
    return {"ssid": ssid, "password": password, "sync": sync}


def save_ap_env(ssid: str, password: str, sync: bool):
    AP_ENV.parent.mkdir(parents=True, exist_ok=True)
    body = (
        f"AP_SSID={ssid}\n"
        f"AP_PASS={password}\n"
        f"AP_ADDR={AP_ADDR}\n"
        f"SYNC_ROBOT={'1' if sync else '0'}\n"
    )
    AP_ENV.write_text(body, encoding="utf-8")
    try:
        os.chmod(AP_ENV, 0o600)
    except OSError:
        pass


def load_robot_identity():
    for path in (ROBOT_JSON, ROBOT_JSON_ALT, ROBOT_JSON_BOOT):
        if not path.is_file():
            continue
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
            if isinstance(data, dict) and ("NAME" in data or "PASSWORD" in data):
                return {
                    "name": str(data.get("NAME") or ""),
                    "password": str(data.get("PASSWORD") or ""),
                    "path": str(path),
                }
        except (OSError, json.JSONDecodeError):
            continue
    return {"name": "", "password": "", "path": str(ROBOT_JSON_BOOT if PLATFORM == "pi" else ROBOT_JSON)}


def write_robot_identity(name: str, password: str):
    paths = []
    preferred = ROBOT_JSON_BOOT if PLATFORM == "pi" else ROBOT_JSON
    for path in (preferred, ROBOT_JSON, ROBOT_JSON_ALT, ROBOT_JSON_BOOT):
        if path.is_file() or path == preferred:
            paths.append(path)
    # de-dupe while keeping order
    seen = set()
    uniq = []
    for p in paths:
        key = str(p)
        if key in seen:
            continue
        seen.add(key)
        uniq.append(p)
    written = []
    for path in uniq:
        data = {}
        if path.is_file():
            try:
                data = json.loads(path.read_text(encoding="utf-8"))
            except (OSError, json.JSONDecodeError):
                data = {}
        if not isinstance(data, dict):
            data = {}
        data["NAME"] = name
        data["PASSWORD"] = password
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
        written.append(str(path))
    return written


def apply_identity(body: dict):
    ap = load_ap_identity()
    robot = load_robot_identity()
    sync = bool(body.get("sync", ap["sync"]))
    ap_ssid = body.get("ap_ssid") if isinstance(body.get("ap_ssid"), str) else ap["ssid"]
    ap_pass = (
        body.get("ap_password")
        if isinstance(body.get("ap_password"), str)
        else ap["password"]
    )
    ap_ssid = ap_ssid.strip()
    if not ap_ssid or len(ap_ssid) > 32:
        return {"ok": False, "error": "SSID AP invalide (1–32 caractères)"}
    if len(ap_pass) < 8 or len(ap_pass) > 63:
        return {"ok": False, "error": "Mot de passe AP : 8 à 63 caractères"}
    if sync:
        robot_name = ap_ssid
        robot_pass = ap_pass
    else:
        robot_name = (
            body.get("robot_name")
            if isinstance(body.get("robot_name"), str)
            else robot["name"]
        )
        robot_pass = (
            body.get("robot_password")
            if isinstance(body.get("robot_password"), str)
            else robot["password"]
        )
        robot_name = str(robot_name).strip()
        if not robot_name:
            return {"ok": False, "error": "Nom du robot requis"}
        if not robot_pass:
            return {"ok": False, "error": "Mot de passe du robot requis"}

    ap_changed = ap_ssid != ap["ssid"] or ap_pass != ap["password"]
    robot_changed = robot_name != robot["name"] or robot_pass != robot["password"]

    save_ap_env(ap_ssid, ap_pass, sync)
    written = write_robot_identity(robot_name, robot_pass)

    ap_restarted = False
    vigi_restarted = False
    if ap_changed:
        r = sh(["systemctl", "restart", "vigi-ap"], timeout=30)
        ap_restarted = r.returncode == 0
        # Keep portal env in sync for subsequent status() calls.
        os.environ["AP_SSID"] = ap_ssid
        os.environ["AP_PASS"] = ap_pass
    if robot_changed:
        r = sh(["systemctl", "restart", "vigiclient"], timeout=30)
        vigi_restarted = r.returncode == 0

    return {
        "ok": True,
        "ap_restarted": ap_restarted,
        "vigiclient_restarted": vigi_restarted,
        "written": written,
        "identity": {
            "sync": sync,
            "robot_name": robot_name,
            "robot_password": robot_pass,
        },
        "ap": {"ssid": ap_ssid, "password": ap_pass, "url": f"http://{AP_ADDR}/"},
    }


# Populate module-level defaults from ap.env (overrides bare Environment=).
_ap0 = load_ap_identity()
AP_SSID = _ap0["ssid"]
AP_PASS = _ap0["password"]

# BCM pins from the official Vigibot hardware map
WHEELS = (
    (22, 23),  # front left
    (24, 25),  # front right
    (16, 17),  # rear left
    (26, 27),  # rear right
)
SERVO_PAN = 5
SERVO_TILT = 6
SERVO_CLAW = 7       # gripper open/close (BCM)
SERVO_GRIP_TILT = 8  # gripper tilt (BCM)
# AP portal only — invert head + gripper vs raw stick setpoints.
# Cloud Vigibot keeps using hard.OUTPUTS GAINS16 from the server profile.
SERVO_GAINS = {
    "pan": float(os.environ.get("VIGI_AP_SERVO_GAIN_PAN", "-1")),
    "tilt": float(os.environ.get("VIGI_AP_SERVO_GAIN_TILT", "-1")),
    "claw": float(os.environ.get("VIGI_AP_SERVO_GAIN_CLAW", "-1")),
    "grip": float(os.environ.get("VIGI_AP_SERVO_GAIN_GRIP", "-1")),
}
BUZZER = 4
# Vigibot COMMANDS1 / switch0 = left IR illuminator (BCM13 → GPIO357)
IR_LEFT_BCM = int(os.environ.get("VIGI_IR_LEFT_BCM", "13"))
_last_servos = {"pan": 0.0, "tilt": 0.0, "claw": 0.0, "grip": 0.0}
# Last µs actually sent to the helper (None = never). Avoid 25 Hz identical spam.
_last_servo_us = {"pan": None, "tilt": None, "claw": None, "grip": None}
_last_buzzer_pwm = None
_ir_left_on = False
_ir_left_sent = None  # last GPIO level actually written
_ffmpeg_in_q: queue.Queue | None = None
# Fresh while /control is open (heartbeat). Vigiclient yields actuators.
_pilot_last_seen = 0.0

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
_gpio_lock = threading.RLock()
_last_cmd = 0.0
_encoder = None
_gpio_helper = None
_gpio_sock = None
_video_clients: list = []
# Pi: batch many pigs ops into one process (phone teleop was starving on 16+ spawns/cmd).
_pi_batching = False
_pi_buf: list = []
_pi_pwm_hz = int(os.environ.get("VIGI_PI_PWM_HZ", "1000"))
_pi_freq_set: set[int] = set()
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


def _has_nmcli() -> bool:
    return sh(["which", "nmcli"], timeout=2).returncode == 0


def wifi_info():
    active = {"ssid": "", "signal": 0, "device": WIFI_IFACE}
    if _has_nmcli():
        out = sh(
            ["nmcli", "-t", "-f", "ACTIVE,SSID,SIGNAL,DEVICE", "dev", "wifi"]
        ).stdout
        for line in out.splitlines():
            bits = line.split(":")
            if len(bits) >= 4 and bits[0] in ("yes", "oui"):
                active = {
                    "ssid": bits[1],
                    "signal": int(bits[2] or 0),
                    "device": bits[3],
                }
                break
    else:
        # Raspberry Pi OS (dhcpcd/wpa_supplicant) — no NetworkManager.
        info = sh(["iwgetid", WIFI_IFACE, "-r"]).stdout.strip()
        if info:
            active["ssid"] = info
        link = sh(["iw", "dev", WIFI_IFACE, "link"]).stdout
        for line in link.splitlines():
            line = line.strip()
            if line.startswith("SSID:"):
                active["ssid"] = line.split(":", 1)[1].strip()
            if "signal:" in line:
                # e.g. signal: -74 dBm
                try:
                    dbm = float(line.split("signal:")[1].split("dBm")[0].strip())
                    # map rough dBm → 0..100
                    active["signal"] = int(max(0, min(100, 2 * (dbm + 100))))
                except ValueError:
                    pass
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
    ap = load_ap_identity()
    robot = load_robot_identity()
    return {
        "ok": True,
        "time": int(time.time()),
        "hostname": socket.gethostname(),
        "temp_c": temp,
        "cpu_pct": cpu_pct(),
        "wifi": wifi_info(),
        "ap": {
            "ssid": ap["ssid"],
            "password": ap["password"],
            "url": f"http://{AP_ADDR}/",
        },
        "identity": {
            "sync": ap["sync"],
            "robot_name": robot["name"],
            "robot_password": robot["password"],
            "robot_json": robot["path"],
        },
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
    """Scan via onboard Wi-Fi (wlan0). AP stays on the USB dongle — never stop it."""
    seen = {}
    if _has_nmcli():
        sh(["ip", "link", "set", WIFI_IFACE, "up"], timeout=5)
        sh(["nmcli", "dev", "set", WIFI_IFACE, "managed", "yes"], timeout=5)
        for _ in range(2):
            sh(["nmcli", "dev", "wifi", "rescan", "ifname", WIFI_IFACE], timeout=15)
            time.sleep(2.0)
        out = sh(
            [
                "nmcli",
                "-t",
                "-f",
                "IN-USE,SSID,SIGNAL,SECURITY,CHAN,FREQ",
                "dev",
                "wifi",
                "list",
                "ifname",
                WIFI_IFACE,
            ],
            timeout=15,
        ).stdout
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
                "channel": bits[4] if len(bits) > 4 else "",
                "freq": bits[5] if len(bits) > 5 else "",
                "in_use": bits[0] in ("*", "oui", "yes"),
            }
    else:
        sh(["iw", "dev", WIFI_IFACE, "scan", "trigger"], timeout=5)
        time.sleep(1.5)
        out = sh(["iw", "dev", WIFI_IFACE, "scan", "dump"], timeout=10).stdout
        cur_ssid = ""
        cur_sig = 0
        cur_sec = "OPEN"
        for line in out.splitlines():
            s = line.strip()
            if s.startswith("BSS ") and cur_ssid:
                if cur_ssid not in seen:
                    seen[cur_ssid] = {
                        "ssid": cur_ssid,
                        "signal": cur_sig,
                        "security": cur_sec,
                        "in_use": False,
                    }
                cur_ssid, cur_sig, cur_sec = "", 0, "OPEN"
            if s.startswith("SSID:"):
                cur_ssid = s.split(":", 1)[1].strip()
            if s.startswith("signal:"):
                try:
                    dbm = float(s.split("signal:")[1].split("dBm")[0].strip())
                    cur_sig = int(max(0, min(100, 2 * (dbm + 100))))
                except ValueError:
                    pass
            if "RSN:" in s or "WPA:" in s:
                cur_sec = "WPA"
        if cur_ssid and cur_ssid not in seen:
            seen[cur_ssid] = {
                "ssid": cur_ssid,
                "signal": cur_sig,
                "security": cur_sec,
                "in_use": False,
            }
        active = wifi_info().get("ssid") or ""
        if active and active in seen:
            seen[active]["in_use"] = True
    return sorted(seen.values(), key=lambda x: -x["signal"])


def wifi_connect(ssid, password):
    """Connect onboard wlan0. Never touches the USB AP."""
    if not ssid:
        return {"ok": False, "error": "ssid required"}
    if _has_nmcli():
        sh(["ip", "link", "set", WIFI_IFACE, "up"], timeout=5)
        sh(["nmcli", "dev", "set", WIFI_IFACE, "managed", "yes"], timeout=5)
        sh(["nmcli", "dev", "wifi", "rescan", "ifname", WIFI_IFACE], timeout=15)
        time.sleep(1.5)
        args = ["nmcli", "-w", "45", "dev", "wifi", "connect", ssid, "ifname", WIFI_IFACE]
        if password:
            args.extend(["password", password])
        r = sh(args, timeout=55)
        ok = r.returncode == 0
        return {
            "ok": ok,
            "error": (r.stderr or r.stdout).strip() if not ok else "",
            "wifi": wifi_info(),
        }
    # wpa_cli on Raspberry Pi OS
    sh(["wpa_cli", "-i", WIFI_IFACE, "disconnect"], timeout=5)
    net = sh(["wpa_cli", "-i", WIFI_IFACE, "add_network"], timeout=5).stdout.strip()
    if not net.isdigit():
        return {"ok": False, "error": f"add_network failed: {net}", "wifi": wifi_info()}
    sh(["wpa_cli", "-i", WIFI_IFACE, "set_network", net, "ssid", f'"{ssid}"'], timeout=5)
    if password:
        sh(
            ["wpa_cli", "-i", WIFI_IFACE, "set_network", net, "psk", f'"{password}"'],
            timeout=5,
        )
    else:
        sh(["wpa_cli", "-i", WIFI_IFACE, "set_network", net, "key_mgmt", "NONE"], timeout=5)
    sh(["wpa_cli", "-i", WIFI_IFACE, "enable_network", net], timeout=5)
    sh(["wpa_cli", "-i", WIFI_IFACE, "select_network", net], timeout=5)
    sh(["wpa_cli", "-i", WIFI_IFACE, "save_config"], timeout=5)
    time.sleep(3)
    info = wifi_info()
    ok = info.get("ssid") == ssid
    return {
        "ok": ok,
        "error": "" if ok else "association timeout / wrong password",
        "wifi": info,
    }


_pi_pigs_ok = False
_pi_pigs_checked = 0.0


def helper_running():
    if PLATFORM == "pi":
        # In-process pigpio (Node) exposes /dev/pigpio — not always a pigpiod process.
        return ensure_gpio_helper()
    return bool(sh(["pgrep", "-x", "rdk-gpio-helper"]).stdout.strip())


def ensure_gpio_helper():
    """Bring up GPIO backend for local drive.

    RDK: /run/vigi-gpio.sock owned by vigiclient/rdk-gpio-helper (do not spawn here).
    Pi: talk to vigiclient's in-process pigpio via ``pigs`` (never start pigpiod).
    """
    global _pi_pigs_ok, _pi_pigs_checked
    if PLATFORM == "pi":
        now = time.time()
        # Cache: hwver on every teleop frame was doubling pigs latency.
        if _pi_pigs_ok and (now - _pi_pigs_checked) < 5.0:
            return True
        try:
            _pi_pigs_ok = sh(["pigs", "hwver"], timeout=2).returncode == 0
        except subprocess.TimeoutExpired:
            # Never raise into supervise_loop — that skipped start_encoder and
            # left cloud/portal video dead until an AP client appeared.
            _pi_pigs_ok = False
        _pi_pigs_checked = now
        return _pi_pigs_ok
    if os.path.exists(GPIO_SOCK):
        return True
    if not os.path.isfile(GPIO_HELPER):
        return False
    # Socket path missing (often after an old portal-spawned helper exited).
    sh(["systemctl", "try-restart", "vigiclient"], timeout=40)
    for _ in range(50):
        time.sleep(0.15)
        if os.path.exists(GPIO_SOCK):
            return True
    return os.path.exists(GPIO_SOCK)


def gpio_connect():
    global _gpio_sock
    if PLATFORM == "pi":
        return ensure_gpio_helper()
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


def _pigs_batch(tokens) -> bool:
    """Run one or more pigs commands in a single process (tokens already str/int)."""
    if not tokens:
        return True
    r = sh(["pigs", *[str(t) for t in tokens]], timeout=2)
    return r.returncode == 0


def _pi_prep_pin(bcm: int, *, pwm: bool = False):
    """Queue mode (+ PWM freq) setup for a BCM pin into _pi_buf."""
    if bcm not in _pi_modes:
        _pi_buf.extend(["m", bcm, 1])
        _pi_modes.add(bcm)
    if pwm and bcm not in _pi_freq_set:
        _pi_buf.extend(["pfs", bcm, max(1, _pi_pwm_hz)])
        _pi_freq_set.add(bcm)


def _pi_encode_line(line: str) -> bool:
    """Append pigs tokens for one logical gpio command into _pi_buf."""
    parts = line.split()
    if not parts:
        return False
    cmd = parts[0]
    try:
        if cmd == "out" and len(parts) >= 3:
            bcm, level = int(parts[1]), int(parts[2])
            _pi_prep_pin(bcm)
            _pi_buf.extend(["w", bcm, 1 if level else 0])
            return True
        if cmd == "pwm" and len(parts) >= 3:
            bcm, duty = int(parts[1]), int(parts[2])
            duty = max(0, min(255, duty))
            _pi_prep_pin(bcm, pwm=True)
            _pi_buf.extend(["p", bcm, duty])
            return True
        if cmd == "servo" and len(parts) >= 3:
            bcm, us = int(parts[1]), int(parts[2])
            _pi_prep_pin(bcm)
            _pi_buf.extend(["s", bcm, max(0, us)])
            return True
        if cmd == "freq" and len(parts) >= 3:
            bcm, hz = int(parts[1]), int(parts[2])
            _pi_prep_pin(bcm)
            _pi_buf.extend(["pfs", bcm, max(1, hz)])
            _pi_freq_set.add(bcm)
            return True
    except (ValueError, IndexError):
        return False
    return False


@contextlib.contextmanager
def _pi_gpio_batch():
    """Coalesce all gpio_send() calls in the block into one pigs invocation."""
    global _pi_batching
    if PLATFORM != "pi":
        yield
        return
    with _gpio_lock:
        _pi_batching = True
        _pi_buf.clear()
        try:
            yield
            if ensure_gpio_helper():
                _pigs_batch(_pi_buf)
        finally:
            _pi_batching = False
            _pi_buf.clear()


def gpio_send(line):
    """Send a helper command. RDK uses the unix socket; Pi maps to pigs."""
    global _gpio_sock
    line = line.strip()
    if not line:
        return False
    with _gpio_lock:
        if PLATFORM == "pi":
            if not ensure_gpio_helper():
                return False
            if _pi_batching:
                return _pi_encode_line(line)
            _pi_buf.clear()
            if not _pi_encode_line(line):
                return False
            return _pigs_batch(_pi_buf)
        if not gpio_connect():
            return False
        try:
            _gpio_sock.sendall((line + "\n").encode("utf-8"))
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


def _servo_us(value, *, gripper=False):
    # Gripper soft pins (SPI CS) get a wider pulse span so motion is obvious.
    scale = 8 if gripper else 6
    lo, hi = (800, 2200) if gripper else (1000, 2000)
    return clamp(int(1500 + clamp(float(value), -100, 100) * scale), lo, hi)


def touch_local_drive_lock():
    """Tell vigiclient (rdk-pigpio.js) to yield motors/servos to the local portal."""
    try:
        LOCAL_DRIVE_LOCK.write_text(str(time.time()), encoding="utf-8")
    except OSError:
        pass


def pilot_heartbeat():
    """Keep AP ownership while /control is open (page heartbeat)."""
    global _pilot_last_seen
    _pilot_last_seen = time.time()
    touch_local_drive_lock()
    return {"ok": True, "lock_ms": int(os.environ.get("VIGI_LOCAL_DRIVE_MS", "5000"))}


def _servo_send_if_changed(name, bcm, value):
    """Emit servo only when the pulse width actually changes."""
    us = _servo_us(value, gripper=(name in ("claw", "grip")))
    if _last_servo_us.get(name) == us:
        return False
    _last_servo_us[name] = us
    gpio_send(f"servo {bcm} {us}")
    return True


def set_ir_left(on: bool):
    """Vigibot switch0 / left infrared illuminator."""
    global _ir_left_on, _ir_left_sent
    want = bool(on)
    _ir_left_on = want
    if _ir_left_sent is want:
        return
    _ir_left_sent = want
    gpio_send(f"out {IR_LEFT_BCM} {1 if want else 0}")


def apply_drive(
    drive,
    turn,
    pan,
    tilt,
    buzzer,
    claw=None,
    grip=None,
    motors_only=False,
    ir_left=None,
):
    global _last_cmd, _last_servos, _last_buzzer_pwm
    touch_local_drive_lock()
    drive = clamp(float(drive), -100, 100)
    turn = clamp(float(turn), -100, 100)
    left = clamp(drive + turn, -100, 100)
    right = clamp(drive - turn, -100, 100)
    with _pi_gpio_batch():
        for pins, val in zip(WHEELS, (left, right, left, right)):
            wheel(pins, val)
        buzz_pwm = 180 if buzzer else 0
        if buzz_pwm != _last_buzzer_pwm:
            _last_buzzer_pwm = buzz_pwm
            gpio_send(f"pwm {BUZZER} {buzz_pwm}")
        if ir_left is not None:
            set_ir_left(ir_left)
        if not motors_only:
            if pan is not None:
                _last_servos["pan"] = clamp(float(pan), -100, 100)
            if tilt is not None:
                _last_servos["tilt"] = clamp(float(tilt), -100, 100)
            if claw is not None:
                _last_servos["claw"] = clamp(float(claw), -100, 100)
            if grip is not None:
                _last_servos["grip"] = clamp(float(grip), -100, 100)
            _servo_send_if_changed(
                "pan", SERVO_PAN, _last_servos["pan"] * SERVO_GAINS["pan"]
            )
            _servo_send_if_changed(
                "tilt", SERVO_TILT, _last_servos["tilt"] * SERVO_GAINS["tilt"]
            )
            _servo_send_if_changed(
                "claw", SERVO_CLAW, _last_servos["claw"] * SERVO_GAINS["claw"]
            )
            _servo_send_if_changed(
                "grip", SERVO_GRIP_TILT, _last_servos["grip"] * SERVO_GAINS["grip"]
            )
    _last_cmd = time.time()


def failsafe_loop():
    global _last_cmd
    while not _stop:
        time.sleep(0.2)
        # Keep lock fresh while a control page heartbeats (even if sticks idle).
        if _pilot_last_seen and time.time() - _pilot_last_seen < 3.0:
            touch_local_drive_lock()
        if _last_cmd and time.time() - _last_cmd > 0.5:
            # Stop motors / buzzer but hold servo pose (pince / tourelle).
            apply_drive(0, 0, None, None, False, motors_only=True)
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
    if PLATFORM == "pi":
        # Classic Pi diffusion holds /dev/video0 via processdiffusion|ffmpeg.
        r2 = sh(["pgrep", "-af", "processdiffusion|/dev/video0"])
        for line in r2.stdout.splitlines():
            if "pgrep" in line or "vigi-portal" in line:
                continue
            if PI_CAMERA in line or "processdiffusion" in line:
                parts = line.split(None, 1)
                if parts and parts[0].isdigit():
                    pid = int(parts[0])
                    if pid not in mine:
                        return True
    return False


def _is_exclusive_portal_ffmpeg(cmd: str) -> bool:
    """True for portal-only ffmpeg that grabs CSI and feeds :8050 alone (starves cloud)."""
    return (
        "ffmpeg" in cmd
        and PI_CAMERA in cmd
        and f"tcp://127.0.0.1:{VIDEO_PORT}" in cmd
        and "vigi-pi-cam" not in cmd
    )


def pi_kill_exclusive_portal_ffmpeg():
    """Stop AP-only CSI grabbers so vigi-pi-cam can feed cloud :8043 + TAP :8050."""
    r = sh(["pgrep", "-af", "ffmpeg"])
    for line in r.stdout.splitlines():
        if _is_exclusive_portal_ffmpeg(line):
            pid = line.split(None, 1)[0]
            if pid.isdigit():
                try:
                    os.kill(int(pid), signal.SIGTERM)
                except OSError:
                    pass


def _pi_cloud_video_port_up() -> bool:
    """True when vigiclient is accepting H.264 on :8043."""
    r = sh(["bash", "-lc", "ss -ltn | grep -q ':8043'"], timeout=2)
    return r.returncode == 0


def _pi_cam_pipeline_healthy() -> bool:
    """Shared CSI tee must have live ffmpeg AND a client on :8043."""
    if not _pi_cloud_video_port_up():
        return False
    r = sh(["pgrep", "-af", "ffmpeg.*/dev/video0|ffmpeg.*video0"])
    if not any(
        "ffmpeg" in ln and "video0" in ln and "pgrep" not in ln
        for ln in r.stdout.splitlines()
    ):
        return False
    r2 = sh(["bash", "-lc", "ss -tn | grep -q '127.0.0.1:8043'"], timeout=2)
    return r2.returncode == 0


def _pi_reap_stale_cam():
    """Drop orphan vigi-pi-cam shells left after vigiclient restart (no ffmpeg)."""
    r = sh(["pgrep", "-af", "vigi-pi-cam.sh|/bin/nc.*8043"])
    for line in r.stdout.splitlines():
        if "pgrep" in line:
            continue
        parts = line.split(None, 1)
        if not parts or not parts[0].isdigit():
            continue
        pid = int(parts[0])
        try:
            os.kill(pid, signal.SIGTERM)
        except OSError:
            pass


def start_encoder():
    """RDK: TAP only. Pi: never exclusive-grab CSI — consume shared vigi-pi-cam tee."""
    global _encoder
    if PLATFORM != "pi":
        return other_encoder_running() or tap_alive()
    # Drop any leftover exclusive grab that blocks vigiclient diffusion.
    pi_kill_exclusive_portal_ffmpeg()
    if _encoder and _encoder.poll() is None:
        if _pi_cam_pipeline_healthy():
            return True
        # Our Popen handle is stale (e.g. after vigiclient restart closed :8043).
        stop_encoder()
        _pi_reap_stale_cam()
    elif _pi_cam_pipeline_healthy():
        return True
    else:
        # Orphans after systemctl restart vigiclient: bash/nc without ffmpeg.
        _pi_reap_stale_cam()
    if not Path(PI_CAMERA).exists():
        return False
    if not _pi_cloud_video_port_up():
        # Wait until node listens again — supervise will retry.
        return False
    if other_encoder_running() and _pi_cam_pipeline_healthy():
        return True
    # Nobody holds a healthy camera: start shared fan-out (cloud :8043 + TAP).
    cam = "/usr/local/vigiclient/vigi-pi-cam.sh"
    if not os.path.isfile(cam):
        return False
    # Do not use nc -w 2: cold /dev/video0 open often exceeds 2s and kills the
    # pipe before the first NAL; supervise would only retry when a portal
    # client is present. Long idle timeout keeps cloud :8043 fed from boot.
    _encoder = subprocess.Popen(
        f"{cam} {PI_CAMERA} | /bin/nc -w 3600 127.0.0.1 8043",
        shell=True,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    return True


def stop_encoder():
    global _encoder
    if _encoder and _encoder.poll() is None:
        _encoder.terminate()
        try:
            _encoder.wait(timeout=2)
        except subprocess.TimeoutExpired:
            _encoder.kill()
    _encoder = None
    if PLATFORM == "pi":
        # Never kill vigiclient's shared cam here — only our Popen handle above.
        pi_kill_exclusive_portal_ffmpeg()
        return
    # Drop leftover local encoders so Vigibot can take CSI back.
    for line in sh(["pgrep", "-a", "vigi-encode-x264"]).stdout.splitlines():
        if "640 480 15 800000" in line:
            pid = line.split()[0]
            if pid.isdigit():
                try:
                    os.kill(int(pid), signal.SIGTERM)
                except OSError:
                    pass


def local_video_wanted() -> bool:
    if _mjpeg_clients:
        return True
    if _pilot_last_seen and time.time() - _pilot_last_seen < 8.0:
        return True
    return False


def always_start_pi_camera() -> bool:
    """Pi cloud + portal share CSI via vigi-pi-cam. Always keep that pipeline
    up from boot — do not wait for an AP phone to open the portal first.
    Without this, vigiclient's one-shot Diffusion dies on ``nc -w 2`` during
    cold camera open and never retries until a portal client appears."""
    raw = os.environ.get("VIGI_PI_ALWAYS_VIDEO", "1").strip().lower()
    return raw not in ("0", "false", "no", "off")


def supervise_loop():
    """RDK: TAP only. Pi: keep shared CSI tee alive; MJPEG decode on demand."""
    while not _stop:
        try:
            ensure_gpio_helper()
        except Exception as exc:
            print("supervise gpio:", exc, flush=True)
        try:
            if PLATFORM == "pi":
                pi_kill_exclusive_portal_ffmpeg()
                if always_start_pi_camera() or local_video_wanted():
                    start_encoder()
                if local_video_wanted():
                    start_ffmpeg()
            else:
                stop_encoder()
        except Exception as exc:
            print("supervise video:", exc, flush=True)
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
    """Non-blocking: never stall the H.264 TAP (that would lag Vigibot cloud)."""
    q = _ffmpeg_in_q
    if not q:
        return
    try:
        q.put_nowait(data)
    except queue.Full:
        try:
            q.get_nowait()
        except queue.Empty:
            pass
        try:
            q.put_nowait(data)
        except queue.Full:
            pass


def _ffmpeg_writer():
    """Drain TAP chunks into ffmpeg stdin; drop rather than block."""
    global _ffmpeg
    while not _stop:
        q = _ffmpeg_in_q
        proc = _ffmpeg
        if not q or not proc or proc.poll() is not None:
            time.sleep(0.05)
            continue
        try:
            chunk = q.get(timeout=0.25)
        except queue.Empty:
            continue
        if not proc.stdin:
            continue
        try:
            # Non-blocking stdin: a stalled MJPEG encode must not fill RAM or
            # back-pressure the TAP reader (that used to flash Vigibot at ~1 Hz).
            try:
                os.set_blocking(proc.stdin.fileno(), False)
            except (OSError, AttributeError, ValueError):
                pass
            view = memoryview(chunk)
            while view:
                try:
                    n = proc.stdin.write(view)
                except BlockingIOError:
                    break
                if not n:
                    break
                view = view[n:]
        except OSError:
            stop_ffmpeg()
            return


def start_ffmpeg():
    global _ffmpeg, _ffmpeg_in_q
    if _ffmpeg and _ffmpeg.poll() is None:
        return
    _ffmpeg_in_q = queue.Queue(maxsize=3)
    # Low-latency MJPEG: no forced fps (that buffers), small probe, fast scale.
    _ffmpeg = subprocess.Popen(
        [
            "ffmpeg",
            "-hide_banner",
            "-loglevel",
            "error",
            "-fflags",
            "nobuffer+flush_packets+discardcorrupt",
            "-flags",
            "low_delay",
            "-probesize",
            "32",
            "-analyzeduration",
            "0",
            "-f",
            "h264",
            "-i",
            "pipe:0",
            "-an",
            "-vf",
            # Pi CSI H.264 is already upright; RDK mono mount needs AP-only 180°.
            (
                "scale=640:360:flags=fast_bilinear,transpose=2,transpose=2"
                if PLATFORM != "pi"
                and os.environ.get("VIGI_PORTAL_ROTATE", "180") not in ("0", "false", "no")
                else "scale=640:360:flags=fast_bilinear"
            ),
            "-c:v",
            "mjpeg",
            "-q:v",
            "5",
            "-f",
            "image2pipe",
            "pipe:1",
        ],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.DEVNULL,
        bufsize=0,
    )
    if _h264_gop:
        try:
            _ffmpeg_in_q.put_nowait(bytes(_h264_gop))
        except queue.Full:
            pass
    threading.Thread(target=_ffmpeg_writer, daemon=True).start()
    threading.Thread(target=_ffmpeg_reader, daemon=True).start()


def stop_ffmpeg():
    global _ffmpeg, _ffmpeg_in_q
    proc = _ffmpeg
    _ffmpeg = None
    _ffmpeg_in_q = None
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
            # Only decode MJPEG when someone is watching — saves CPU for Vigibot.
            if _mjpeg_clients:
                _feed_ffmpeg(data)
            dead = []
            with _lock:
                clients = list(_video_clients)
            for ws in clients:
                try:
                    ws.sock.settimeout(0.0)
                    ws.send_bin(data)
                except (OSError, BlockingIOError, TimeoutError):
                    dead.append(ws)
                try:
                    ws.sock.settimeout(None)
                except OSError:
                    pass
            if dead:
                with _lock:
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
        if path in ("/manifest.webmanifest", "/manifest.json"):
            self._file("manifest.webmanifest", "application/manifest+json")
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
                        # Do not replay a stale JPEG (ghost / old-frame artefacts).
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
        if path == "/api/identity":
            self._json(apply_identity(body))
            return
        if path == "/api/pilot-lock":
            self._json(pilot_heartbeat())
            return
        if path == "/api/drive":
            # Presence on /control also refreshes the Vigibot yield lock.
            pilot_heartbeat()
            # switch0 / left IR — accept ir_left or legacy servos_on
            ir_raw = body.get("ir_left", body.get("servos_on", _ir_left_on))
            if isinstance(ir_raw, str):
                ir_left = ir_raw.strip().lower() not in ("0", "false", "no", "off")
            else:
                ir_left = bool(ir_raw)
            apply_drive(
                body.get("drive", 0),
                body.get("turn", 0),
                body.get("pan", 0),
                body.get("tilt", 0),
                bool(body.get("buzzer", False)),
                claw=body.get("claw", 0),
                grip=body.get("grip", 0),
                ir_left=ir_left,
            )
            self._json({"ok": True, "ir_left": ir_left, "switch0": ir_left})
            return
        if path == "/api/power":
            action = str(body.get("action") or "").strip().lower()

            def _power_cmd(cmd):
                try:
                    apply_drive(0, 0, None, None, False, motors_only=True)
                    set_ir_left(False)
                except Exception:
                    pass
                time.sleep(0.4)
                sh(cmd, timeout=5)

            if action == "halt":
                threading.Thread(
                    target=_power_cmd,
                    args=(["systemctl", "poweroff", "--no-wall"],),
                    daemon=True,
                ).start()
                self._json({"ok": True, "action": "halt"})
                return
            if action == "reboot":
                threading.Thread(
                    target=_power_cmd,
                    args=(["systemctl", "reboot", "--no-wall"],),
                    daemon=True,
                ).start()
                self._json({"ok": True, "action": "reboot"})
                return
            self._json({"ok": False, "error": "action invalide (halt|reboot)"})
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
