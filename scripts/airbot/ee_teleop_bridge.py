#!/usr/bin/env python3
"""
Vigibot / local HTTP bridge for AIRBOT P7 end-effector teleop + auto mode.

Endpoints (default :8015):
  GET  /status
  POST /api/arm          {"armed": true|false}
  POST /api/mode         {"mode": "manual"|"auto"|"idle"}
  POST /api/twist        {"vx","vy","vz","wx","wy","wz"}  m/s & rad/s (held ~dt)
  POST /api/pose_delta   {"dx","dy","dz","droll","dpitch","dyaw"}
  POST /api/gripper      {"ratio": 0..1} or {"action":"open"|"close"|"idle"}
  POST /api/auto_mode    {"enable": true}  → touch mouth flag / start auto cycle
  POST /api/estop
  POST /api/pose         {"name": "accueil"|"observation"|...}
"""

from __future__ import annotations

import json
import os
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any, Optional
from urllib.parse import urlparse

# Allow `python3 scripts/airbot/ee_teleop_bridge.py` and package import.
_HERE = os.path.dirname(os.path.abspath(__file__))
_SCRIPTS = os.path.dirname(_HERE)
if _SCRIPTS not in sys.path:
    sys.path.insert(0, _SCRIPTS)

from airbot.driver import AirbotArm  # noqa: E402


def _env_float(name: str, default: float) -> float:
    try:
        return float(os.environ.get(name, default))
    except ValueError:
        return default


def _env_bool(name: str, default: bool = False) -> bool:
    v = os.environ.get(name)
    if v is None:
        return default
    return v.strip().lower() in ("1", "true", "yes", "on")


class TeleopBridge:
    def __init__(self) -> None:
        self.arm = AirbotArm()
        self.mode = "idle"  # idle | manual | auto
        self.lock = threading.Lock()
        self.last_twist = [0.0] * 6
        self._twist_until = 0.0
        self._running = False
        self._thread: Optional[threading.Thread] = None
        self.manual_scale = _env_float("AIRBOT_TELEOP_SCALE", 0.35)
        self.dt = 1.0 / max(5.0, _env_float("AIRBOT_TELEOP_HZ", 20.0))
        self.mouth_flag = os.environ.get("MOUTH_FLAG_PATH", "/tmp/mouth_open_alert.flag")
        self.auto_flag = os.environ.get("AIRBOT_AUTO_FLAG", "/tmp/airbot_auto_mode.flag")
        self.estop_flag = os.environ.get("AIRBOT_ESTOP_FLAG", "/tmp/airbot_estop.flag")

    def start(self) -> None:
        self.arm.connect()
        self._running = True
        self._thread = threading.Thread(target=self._loop, daemon=True, name="ee-teleop")
        self._thread.start()

    def stop(self) -> None:
        self._running = False
        try:
            self.arm.disarm()
        except Exception:
            pass
        self.arm.close()

    def status(self) -> dict[str, Any]:
        with self.lock:
            mode = self.mode
            twist = list(self.last_twist)
        d = self.arm.to_dict()
        d.update(
            {
                "mode": mode,
                "twist": twist,
                "auto_flag": os.path.isfile(self.auto_flag),
                "estop_flag": os.path.isfile(self.estop_flag),
            }
        )
        return d

    def set_mode(self, mode: str) -> None:
        mode = mode.strip().lower()
        if mode not in ("idle", "manual", "auto"):
            raise ValueError("mode must be idle|manual|auto")
        with self.lock:
            self.mode = mode
            self.last_twist = [0.0] * 6
        if mode == "manual":
            if not self.arm._armed:
                self.arm.arm()
        elif mode == "idle":
            try:
                self.arm.disarm()
            except Exception:
                pass
            self._clear_flag(self.auto_flag)
        elif mode == "auto":
            self.enable_auto(True)

    def enable_auto(self, enable: bool = True) -> None:
        if enable:
            with self.lock:
                self.mode = "auto"
            # Rising-edge for cup_stereo / mouth pipeline.
            open(self.auto_flag, "w").write(f"ts={time.time():.3f}\n")
            open(self.mouth_flag, "w").write(
                json.dumps({"src": "vigibot_auto", "ts": time.time()}) + "\n"
            )
        else:
            self._clear_flag(self.auto_flag)
            self._clear_flag(self.mouth_flag)
            with self.lock:
                if self.mode == "auto":
                    self.mode = "idle"

    def estop(self) -> None:
        open(self.estop_flag, "w").write(f"ts={time.time():.3f}\n")
        with self.lock:
            self.mode = "idle"
            self.last_twist = [0.0] * 6
        try:
            self.arm.estop()
        except Exception:
            pass

    def set_twist(self, vx, vy, vz, wx, wy, wz, hold_s: float = 0.15) -> None:
        with self.lock:
            if self.mode == "idle":
                self.mode = "manual"
            if self.mode != "manual":
                raise RuntimeError("twist only in manual mode")
            # Values from Vigibot shim are already scaled (m/s); optional extra scale.
            s = self.manual_scale if _env_bool("AIRBOT_TELEOP_RESCALE", False) else 1.0
            self.last_twist = [
                float(vx) * s,
                float(vy) * s,
                float(vz) * s,
                float(wx) * s,
                float(wy) * s,
                float(wz) * s,
            ]
            self._twist_until = time.monotonic() + hold_s
        if not self.arm._armed:
            self.arm.arm()

    def pose_delta(self, dx, dy, dz, droll=0.0, dpitch=0.0, dyaw=0.0) -> None:
        with self.lock:
            if self.mode != "manual":
                raise RuntimeError("pose_delta only in manual mode")
        if not self.arm._armed:
            self.arm.arm()
        self.arm.jog_tcp(
            [float(dx), float(dy), float(dz)],
            [float(droll), float(dpitch), float(dyaw)],
            blocking=False,
        )

    @staticmethod
    def _clear_flag(path: str) -> None:
        try:
            if os.path.isfile(path):
                os.remove(path)
        except OSError:
            pass

    def _loop(self) -> None:
        while self._running:
            if os.path.isfile(self.estop_flag):
                time.sleep(0.05)
                continue
            with self.lock:
                mode = self.mode
                twist = list(self.last_twist)
                until = self._twist_until
            if mode == "manual" and time.monotonic() <= until:
                dx = twist[0] * self.dt
                dy = twist[1] * self.dt
                dz = twist[2] * self.dt
                dr, dp, dyaw = twist[3] * self.dt, twist[4] * self.dt, twist[5] * self.dt
                try:
                    if not self.arm._armed:
                        self.arm.arm()
                    self.arm.jog_tcp([dx, dy, dz], [dr, dp, dyaw], blocking=False)
                except Exception:
                    pass
            time.sleep(self.dt)


_BRIDGE: Optional[TeleopBridge] = None


class _Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt: str, *args: Any) -> None:  # noqa: N802
        return

    def _json(self, code: int, payload: dict) -> None:
        body = json.dumps(payload).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Access-Control-Allow-Origin", "*")
        self.end_headers()
        self.wfile.write(body)

    def do_OPTIONS(self) -> None:  # noqa: N802
        self.send_response(204)
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET,POST,OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "*")
        self.end_headers()

    def do_GET(self) -> None:  # noqa: N802
        path = urlparse(self.path).path
        assert _BRIDGE is not None
        if path in ("/", "/status", "/api/status"):
            self._json(200, _BRIDGE.status())
            return
        self._json(404, {"ok": False, "error": "not found"})

    def do_POST(self) -> None:  # noqa: N802
        assert _BRIDGE is not None
        path = urlparse(self.path).path
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b"{}"
        try:
            body = json.loads(raw.decode("utf-8") or "{}")
        except json.JSONDecodeError:
            self._json(400, {"ok": False, "error": "bad json"})
            return
        try:
            if path == "/api/arm":
                if body.get("armed", True):
                    _BRIDGE.arm.arm()
                else:
                    _BRIDGE.arm.disarm()
            elif path == "/api/mode":
                _BRIDGE.set_mode(str(body.get("mode", "idle")))
            elif path == "/api/auto_mode":
                _BRIDGE.enable_auto(bool(body.get("enable", True)))
            elif path == "/api/twist":
                _BRIDGE.set_twist(
                    body.get("vx", 0),
                    body.get("vy", 0),
                    body.get("vz", 0),
                    body.get("wx", 0),
                    body.get("wy", 0),
                    body.get("wz", 0),
                    hold_s=float(body.get("hold_s", 0.15)),
                )
            elif path == "/api/pose_delta":
                _BRIDGE.pose_delta(
                    body.get("dx", 0),
                    body.get("dy", 0),
                    body.get("dz", 0),
                    body.get("droll", 0),
                    body.get("dpitch", 0),
                    body.get("dyaw", 0),
                )
            elif path == "/api/gripper":
                if "action" in body:
                    act = str(body["action"])
                    if act in ("open", "close"):
                        if not _BRIDGE.arm._armed:
                            _BRIDGE.arm.arm()
                    if act == "open":
                        _BRIDGE.arm.set_gripper(1.0)
                    elif act == "close":
                        _BRIDGE.arm.set_gripper(0.0)
                    elif act == "idle":
                        _BRIDGE.arm.set_gripper_idle()
                    else:
                        raise ValueError("action open|close|idle")
                else:
                    # ratio updates: only if already armed (avoid Vigibot spam wake)
                    if _BRIDGE.arm._armed:
                        _BRIDGE.arm.set_gripper(float(body.get("ratio", 0.5)))
                    else:
                        raise RuntimeError("gripper ratio ignored — arm not armed")
            elif path == "/api/pose":
                if not _BRIDGE.arm._armed:
                    _BRIDGE.arm.arm()
                _BRIDGE.arm.apply_named_pose(str(body.get("name", "accueil")))
            elif path == "/api/estop":
                _BRIDGE.estop()
            else:
                self._json(404, {"ok": False, "error": "not found"})
                return
            self._json(200, {"ok": True, "status": _BRIDGE.status()})
        except Exception as exc:
            self._json(400, {"ok": False, "error": str(exc)})


def main() -> None:
    global _BRIDGE
    port = int(os.environ.get("AIRBOT_TELEOP_PORT", "8015"))
    # Default dry-run if arm not reachable unless forced.
    if not _env_bool("AIRBOT_DRY_RUN", False) and not _env_bool("AIRBOT_FORCE_LIVE", False):
        # leave AIRBOT_DRY_RUN unset — driver will fail connect; prefer explicit dry for bridge boot
        pass
    _BRIDGE = TeleopBridge()
    try:
        _BRIDGE.start()
    except Exception as exc:
        print(f"[ee_teleop] connect failed ({exc}) — enabling DRY_RUN", flush=True)
        os.environ["AIRBOT_DRY_RUN"] = "1"
        _BRIDGE = TeleopBridge()
        _BRIDGE.start()
    httpd = ThreadingHTTPServer(("0.0.0.0", port), _Handler)
    httpd.daemon_threads = True
    print(f"AIRBOT EE teleop http://0.0.0.0:{port}/  dry_run={_BRIDGE.arm.dry_run}", flush=True)
    try:
        httpd.serve_forever(poll_interval=0.3)
    except KeyboardInterrupt:
        pass
    finally:
        _BRIDGE.stop()
        httpd.server_close()


if __name__ == "__main__":
    main()
