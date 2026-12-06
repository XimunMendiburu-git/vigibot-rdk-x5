#!/usr/bin/env python3
"""
AIRBOT reduced-speed manual test UI (HTTP :8014).

Safe jog / poses for hand testing from the TogetheROS browser page.
Server-side clamps + rate limits — never trust the UI alone.

Endpoints:
  GET  /              standalone page
  GET  /overlay.js    inject panel into Face Landmarks UI
  GET  /api/status
  POST /api/estop
  POST /api/clear_estop
  POST /api/arm            {"armed": true|false}
  POST /api/freedrive      {"enable": true|false}  # gravity compensation / guide main
  POST /api/jog            {"axis":"x"|"y"|"z"|"rx"|"ry"|"rz", "sign":±1, "step_mm"?, "step_deg"?}
  POST /api/jog_cam        {"axis":"x"|"y"|"z", "sign":±1, "step_mm"?}  # camera-frame calib
  POST /api/pose           {"name":"accueil"|"home"|"observation"|"repos"|"replie"}
  POST /api/gripper        {"action":"open"|"close"}
  POST /api/dry_run        {"enable": true|false}   (reconnect; default LIVE)
  POST /api/cup            {"action":"start"|"stop"}
  POST /api/mouth_tube     {"action":"start"|"stop"}
  POST /api/restart        spawn ui_restart_pipeline.sh (async; Gemini face, not MIPI)
  POST /api/yield          disarm + release gRPC lease (cup seek calls this before steal)

Note: enabling Guide main (freedrive) auto-stops cup seek / mouth tube first.
Do not start cup seek while freedrive is ON; OFF leaves seek stopped.
"""

from __future__ import annotations

import atexit
import json
import math
import os
import signal
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any, Optional
from urllib.parse import urlparse

_HERE = os.path.dirname(os.path.abspath(__file__))
_SCRIPTS = _HERE
_ROOT = os.path.dirname(_HERE)
for p in (
    _SCRIPTS,
    os.path.join(_ROOT, "scripts"),
    "/home/sunrise/vigibot-airbot/scripts",
    "/home/sunrise",
):
    if p and os.path.isdir(p) and p not in sys.path:
        sys.path.insert(0, p)
_TP = os.path.join(_ROOT, "third_party")
if os.path.isdir(_TP) and _TP not in sys.path:
    sys.path.insert(0, _TP)
_TP2 = "/home/sunrise/vigibot-airbot/third_party"
if os.path.isdir(_TP2) and _TP2 not in sys.path:
    sys.path.insert(0, _TP2)

from airbot.cam_tcp import CamTcpExtrinsic, cam_axis_unit  # noqa: E402
from airbot.driver import AirbotArm  # noqa: E402
from airbot.safety import SafetyLimits  # noqa: E402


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


# --- hard safety caps (server) ----------------------------------------------
STEP_MM_DEFAULT = _env_float("AIRBOT_UI_STEP_MM", 5.0)
STEP_MM_MAX = _env_float("AIRBOT_UI_STEP_MM_MAX", 10.0)
STEP_DEG_DEFAULT = _env_float("AIRBOT_UI_STEP_DEG", 2.0)
STEP_DEG_MAX = _env_float("AIRBOT_UI_STEP_DEG_MAX", 5.0)
MIN_CMD_INTERVAL_S = _env_float("AIRBOT_UI_MIN_INTERVAL_S", 0.45)
CART_MAX_STEP_M = _env_float("AIRBOT_UI_CART_MAX_STEP_M", 0.010)
Z_MIN_M = _env_float("AIRBOT_UI_Z_MIN_M", 0.10)
PORT_DEFAULT = int(os.environ.get("AIRBOT_UI_PORT", "8014"))
ESTOP_FLAG = os.environ.get("AIRBOT_ESTOP_FLAG", "/tmp/airbot_estop.flag")
ACTIVE_FLAG = os.environ.get("AIRBOT_UI_ACTIVE_FLAG", "/tmp/airbot_manual_ui.active")

CUP_START = os.environ.get("CUP_START_SCRIPT", "/home/sunrise/start_cup_seek.sh")
CUP_STOP_PKILL = "cup_stereo_distance.py"
MOUTH_START = os.environ.get(
    "MOUTH_TUBE_START", "/home/sunrise/_start_mouth_tube_approach.sh"
)
MOUTH_STOP = os.environ.get(
    "MOUTH_TUBE_STOP", "/home/sunrise/_stop_mouth_tube_approach.sh"
)
RESTART_SCRIPT = os.environ.get(
    "AIRBOT_RESTART_SCRIPT",
    os.path.expanduser("~/ui_restart_pipeline.sh"),
)
_RESTART_LOCK = threading.Lock()
_RESTART_TS = 0.0


def _manual_limits() -> SafetyLimits:
    """Slower / smaller than default debutant limits."""
    return SafetyLimits(
        max_vel=[0.12, 0.12, 0.12, 0.14, 0.16, 0.16, 0.18],
        max_torque=[6.0, 6.0, 5.0, 5.0, 2.5, 2.5, 2.0],
        z_min_m=Z_MIN_M,
        soft_margin_rad=0.05,
        cart_max_step_m=CART_MAX_STEP_M,
        cart_max_rot_rad=0.05,
        gripper_effort=2.5,
        gripper_speed_mms=25.0,
    )


class ManualController:
    def __init__(self) -> None:
        self.lock = threading.RLock()
        self.last_error = ""
        self.last_ok = ""
        self._last_cmd_ts = 0.0
        self.dry_run = _env_bool("AIRBOT_DRY_RUN", False)
        self.arm: Optional[AirbotArm] = None
        self.ext = CamTcpExtrinsic.from_env()
        self._connect()

    def _connect(self) -> None:
        with self.lock:
            if self.arm is not None:
                try:
                    self.arm.close()
                except Exception:
                    pass
            os.environ["AIRBOT_DRY_RUN"] = "1" if self.dry_run else "0"
            self.arm = AirbotArm(
                dry_run=self.dry_run,
                client_name=os.environ.get("AIRBOT_UI_CLIENT", "rdk-x5-manual-ui"),
                limits=_manual_limits(),
            )
            try:
                self.arm.connect(timeout_s=4.0)
                self.last_ok = "connected"
                self.last_error = ""
            except Exception as exc:
                # Fall back to dry-run so the UI still loads.
                self.last_error = f"connect failed: {exc}"
                self.dry_run = True
                os.environ["AIRBOT_DRY_RUN"] = "1"
                self.arm = AirbotArm(
                    dry_run=True,
                    client_name="rdk-x5-manual-ui-dry",
                    limits=_manual_limits(),
                )
                self.arm.connect()
                self.last_ok = "DRY_RUN fallback (arm unreachable)"

    def _rate_ok(self) -> None:
        now = time.monotonic()
        wait = MIN_CMD_INTERVAL_S - (now - self._last_cmd_ts)
        if wait > 0:
            time.sleep(wait)
        self._last_cmd_ts = time.monotonic()

    def _check_estop(self) -> None:
        if os.path.isfile(ESTOP_FLAG):
            raise RuntimeError("ESTOP actif — Clear ESTOP avant de bouger")

    def _check_not_freedrive(self) -> None:
        assert self.arm is not None
        if bool(getattr(self.arm, "_freedrive", False)):
            raise RuntimeError(
                "FREEDRIVE ACTIF — désactiver « Guide main » avant jog/pose/seek"
            )

    def status(self) -> dict[str, Any]:
        with self.lock:
            if self.arm is None:
                return {
                    "ok": True,
                    "connected": False,
                    "armed": False,
                    "yielded": True,
                    "estop": os.path.isfile(ESTOP_FLAG),
                    "freedrive": False,
                    "mode": "manual_ui",
                    "dry_run": self.dry_run,
                    "last_error": self.last_error,
                    "last_ok": self.last_ok,
                    "tcp_mm": [0.0, 0.0, 0.0],
                    "cam_extrinsic": self.ext.describe(),
                    "cam_mode": self.ext.mode,
                    "procs": {
                        "cup": _proc_running(CUP_STOP_PKILL),
                        "mouth_tube": _proc_running("mouth_approach_ptp.py"),
                        "teleop": _proc_running("ee_teleop_bridge.py"),
                    },
                }
            d = self.arm.to_dict()
            tcp = d.get("tcp") or [0, 0, 0]
            fd = bool(d.get("freedrive") or getattr(self.arm, "_freedrive", False))
            d.update(
                {
                    "ok": True,
                    "estop": os.path.isfile(ESTOP_FLAG),
                    "freedrive": fd,
                    "mode": "manual_ui",
                    "last_error": self.last_error,
                    "last_ok": self.last_ok,
                    "limits": {
                        "step_mm_default": STEP_MM_DEFAULT,
                        "step_mm_max": STEP_MM_MAX,
                        "step_deg_default": STEP_DEG_DEFAULT,
                        "step_deg_max": STEP_DEG_MAX,
                        "cart_max_step_mm": CART_MAX_STEP_M * 1000.0,
                        "min_interval_s": MIN_CMD_INTERVAL_S,
                        "z_min_m": Z_MIN_M,
                        "max_vel": list(self.arm.limits.max_vel),
                        "home_max_vel": _env_float("AIRBOT_HOME_MAX_VEL", 0.05),
                        "home_accel": _env_float("AIRBOT_HOME_ACCEL", 0.08),
                        "home_vel_scale": _env_float("AIRBOT_HOME_VEL_SCALE", 0.12),
                    },
                    "tcp_mm": [round(float(x) * 1000.0, 1) for x in tcp[:3]],
                    "cam_extrinsic": self.ext.describe(),
                    "cam_mode": self.ext.mode,
                    "procs": {
                        "cup": _proc_running(CUP_STOP_PKILL),
                        "mouth_tube": _proc_running("mouth_approach_ptp.py"),
                        "teleop": _proc_running("ee_teleop_bridge.py"),
                    },
                }
            )
            return d

    def estop(self) -> None:
        with self.lock:
            open(ESTOP_FLAG, "w").write(f"ts={time.time():.3f} src=manual_ui\n")
            try:
                assert self.arm is not None
                # Hardware ESTOP also clears freedrive flag in driver.
                self.arm.estop()
            except Exception as exc:
                self.last_error = str(exc)
            self._clear_active()
            self.last_ok = "ESTOP soft (freedrive OFF)"
            self.last_error = ""

    def clear_estop(self) -> None:
        with self.lock:
            try:
                if os.path.isfile(ESTOP_FLAG):
                    os.remove(ESTOP_FLAG)
            except OSError as exc:
                raise RuntimeError(f"cannot clear estop flag: {exc}") from exc
            assert self.arm is not None
            if not self.arm.dry_run and self.arm._client is not None:
                try:
                    self.arm._client.set_arm_emergency_stop(False)
                except Exception:
                    pass
            self.last_ok = "ESTOP cleared"
            self.last_error = ""

    def set_armed(self, armed: bool) -> None:
        assert self.arm is not None
        with self.lock:
            self._check_estop()
            if armed:
                open(ACTIVE_FLAG, "w").write(f"ts={time.time():.3f}\n")
                self.arm.arm()
                self.last_ok = "armed (reduced speed)"
            else:
                self.arm.disarm()
                self._clear_active()
                self.last_ok = "disarmed"
            self.last_error = ""

    def yield_control(self) -> None:
        """Release gRPC lease so cup seek can arm within ~1s (no SIGKILL wait).

        Returns quickly even if the arm was never connected. Reconnect happens
        in a background thread so POST /api/yield is not blocked on gRPC.
        """
        with self.lock:
            arm = self.arm
            if arm is None:
                self._clear_active()
                self.last_ok = "yield — already idle (no arm session)"
                self.last_error = ""
                return
            try:
                if bool(getattr(arm, "_freedrive", False)):
                    arm.disable_freedrive(rearm=False)
            except Exception:
                pass
            try:
                arm.disarm()
            except Exception:
                pass
            try:
                # Drop client session entirely — frees P7 even if disarm partial.
                arm.close()
            except Exception:
                pass
            self.arm = None
            self._clear_active()
            self.last_ok = "yield — lease relâché (cup seek peut prendre le bras)"
            self.last_error = ""

        def _bg_reconnect() -> None:
            with self.lock:
                if self.arm is not None:
                    return
                try:
                    self._connect()
                except Exception as exc:
                    self.last_error = f"yield reconnect: {exc}"

        threading.Thread(
            target=_bg_reconnect, daemon=True, name="ui-yield-reconnect"
        ).start()

    def set_freedrive(self, enable: bool) -> None:
        """Toggle gravity-compensation hand-guide mode (SDK freedrive)."""
        assert self.arm is not None
        with self.lock:
            self._check_estop()
            if enable:
                # Invert old refuse: stop competing arm clients, then freedrive.
                stopped_cup = self._stop_cup_seek_unlocked()
                stopped_mouth = self._stop_mouth_tube_unlocked()
                # Teleop / other seekers also hold the gRPC lease.
                if _proc_running("ee_teleop_bridge.py"):
                    _run(["pkill", "-f", "ee_teleop_bridge.py"], ignore=True)
                if stopped_cup or stopped_mouth:
                    # Let dead clients drop AcquireControl (P7 lease settle).
                    time.sleep(2.5)
                open(ACTIVE_FLAG, "w").write(f"ts={time.time():.3f}\n")
                try:
                    self.arm.enable_freedrive()
                except RuntimeError:
                    # Lease sometimes still held briefly after cup pkill.
                    time.sleep(2.0)
                    self.arm.enable_freedrive()
                if stopped_cup:
                    self.last_ok = "cup seek arrêté — Guide main ON"
                else:
                    self.last_ok = "FREEDRIVE ACTIF — déplacer le bras à la main"
            else:
                # Leave cup/mouth seek stopped — user restarts via button or mouth.
                self.arm.disable_freedrive(rearm=False)
                self._clear_active()
                self.last_ok = "Guide main OFF — Arm pour reprendre le servo"
            self.last_error = ""

    def _stop_cup_seek_unlocked(self) -> bool:
        """Stop cup_stereo_distance + flags. Returns True if it was running."""
        was = _proc_running(CUP_STOP_PKILL)
        _run(["pkill", "-f", CUP_STOP_PKILL], ignore=True)
        for f in (
            "/tmp/cup_seek_active.flag",
            "/tmp/cup_stereo_distance.pid",
        ):
            try:
                if os.path.isfile(f):
                    os.remove(f)
            except OSError:
                pass
        return was

    def _stop_mouth_tube_unlocked(self) -> bool:
        """Stop mouth approach if running. Returns True if it was running."""
        was = _proc_running("mouth_approach_ptp.py")
        if not was:
            return False
        if os.path.isfile(MOUTH_STOP):
            _run(["bash", MOUTH_STOP], ignore=True)
        else:
            _run(["pkill", "-f", "mouth_approach_ptp.py"], ignore=True)
        return True

    def set_dry_run(self, enable: bool) -> None:
        with self.lock:
            self.dry_run = bool(enable)
            self._connect()

    def jog(self, axis: str, sign: float, step_mm: float, step_deg: float) -> None:
        assert self.arm is not None
        axis = axis.strip().lower()
        sign = 1.0 if float(sign) >= 0 else -1.0
        step_mm = max(0.5, min(STEP_MM_MAX, float(step_mm)))
        step_deg = max(0.5, min(STEP_DEG_MAX, float(step_deg)))
        with self.lock:
            self._check_estop()
            self._check_not_freedrive()
            self._rate_ok()
            if not self.arm._armed:
                self.arm.arm()
            open(ACTIVE_FLAG, "w").write(f"ts={time.time():.3f}\n")
            dxyz = [0.0, 0.0, 0.0]
            drpy = [0.0, 0.0, 0.0]
            if axis in ("x", "y", "z"):
                idx = {"x": 0, "y": 1, "z": 2}[axis]
                dxyz[idx] = sign * (step_mm / 1000.0)
            elif axis in ("rx", "ry", "rz"):
                idx = {"rx": 0, "ry": 1, "rz": 2}[axis]
                drpy[idx] = sign * math.radians(step_deg)
            else:
                raise ValueError("axis must be x|y|z|rx|ry|rz")
            # Absolute clamp vs cart_max_step (driver also clamps).
            for i in range(3):
                lim = CART_MAX_STEP_M
                if abs(dxyz[i]) > lim:
                    dxyz[i] = math.copysign(lim, dxyz[i])
            ok = self.arm.jog_tcp(dxyz, drpy, blocking=False)
            if not ok:
                raise RuntimeError("jog_tcp returned false")
            self.last_ok = (
                f"jog {axis}{('+' if sign > 0 else '-')} "
                f"{step_mm:.1f}mm/{step_deg:.1f}deg"
            )
            self.last_error = ""

    def jog_cam(self, axis: str, sign: float, step_mm: float) -> None:
        """Calib jog: move along +cam_X/Y/Z through the live cam→TCP→base map."""
        assert self.arm is not None
        sign = 1.0 if float(sign) >= 0 else -1.0
        step_mm = max(0.5, min(STEP_MM_MAX, float(step_mm)))
        # Refresh extrinsic in case env changed without restart.
        self.ext = CamTcpExtrinsic.from_env()
        unit = cam_axis_unit(axis)
        d_cam = [sign * (step_mm / 1000.0) * u for u in unit]
        with self.lock:
            self._check_estop()
            self._check_not_freedrive()
            self._rate_ok()
            if not self.arm._armed:
                self.arm.arm()
            open(ACTIVE_FLAG, "w").write(f"ts={time.time():.3f}\n")
            try:
                _pos, ori = self.arm.get_pose()
            except Exception:
                ori = None
            d_base = self.ext.cam_to_base(d_cam, ori)
            for i in range(3):
                lim = CART_MAX_STEP_M
                if abs(d_base[i]) > lim:
                    d_base[i] = math.copysign(lim, d_base[i])
            ok = self.arm.jog_tcp(d_base, blocking=False)
            if not ok:
                raise RuntimeError("jog_cam / jog_tcp returned false")
            self.last_ok = (
                f"jog_cam {axis}{('+' if sign > 0 else '-')} {step_mm:.1f}mm "
                f"→ base Δmm=({d_base[0]*1000:.1f},{d_base[1]*1000:.1f},{d_base[2]*1000:.1f}) "
                f"[{self.ext.mode}]"
            )
            self.last_error = ""

    def pose(self, name: str) -> None:
        assert self.arm is not None
        name = name.strip().lower()
        if name == "home":
            name = "accueil"
        with self.lock:
            self._check_estop()
            self._check_not_freedrive()
            self._rate_ok()
            if not self.arm._armed:
                self.arm.arm()
            open(ACTIVE_FLAG, "w").write(f"ts={time.time():.3f}\n")
            hv = _env_float("AIRBOT_HOME_MAX_VEL", 0.05)
            ha = _env_float("AIRBOT_HOME_ACCEL", 0.08)
            hs = _env_float("AIRBOT_HOME_VEL_SCALE", 0.12)
            print(
                f"[manual_ui] pose {name} limits "
                f"max_vel={hv:.3f} vel_scale={hs:.3f} accel={ha:.3f}",
                flush=True,
            )
            ok = self.arm.apply_named_pose(name, blocking=True)
            if not ok:
                raise RuntimeError(f"pose {name} failed")
            self.last_ok = (
                f"pose {name} (max_vel={hv:.3f} accel={ha:.3f} vel_scale={hs:.3f})"
            )
            self.last_error = ""

    def gripper(self, action: str) -> None:
        assert self.arm is not None
        action = action.strip().lower()
        with self.lock:
            self._check_estop()
            self._check_not_freedrive()
            self._rate_ok()
            if not self.arm._armed:
                self.arm.arm()
            if action == "open":
                self.arm.set_gripper(1.0)
            elif action == "close":
                self.arm.set_gripper(0.0)
            else:
                raise ValueError("action open|close")
            self.last_ok = f"gripper {action}"
            self.last_error = ""

    def cup(self, action: str) -> None:
        action = action.strip().lower()
        if action == "stop":
            with self.lock:
                self._stop_cup_seek_unlocked()
            self.last_ok = "cup seek stop"
        elif action == "start":
            assert self.arm is not None
            with self.lock:
                if bool(getattr(self.arm, "_freedrive", False)):
                    raise RuntimeError(
                        "FREEDRIVE ACTIF — désactiver Guide main avant cup seek"
                    )
            if not os.path.isfile(CUP_START):
                raise RuntimeError(f"missing {CUP_START}")
            _run(["bash", CUP_START], ignore=False)
            self.last_ok = "cup seek start"
        else:
            raise ValueError("action start|stop")
        self.last_error = ""

    def mouth_tube(self, action: str) -> None:
        action = action.strip().lower()
        if action == "stop":
            with self.lock:
                if not self._stop_mouth_tube_unlocked():
                    if os.path.isfile(MOUTH_STOP):
                        _run(["bash", MOUTH_STOP], ignore=True)
                    else:
                        _run(["pkill", "-f", "mouth_approach_ptp.py"], ignore=True)
            self.last_ok = "mouth_tube stop"
        elif action == "start":
            assert self.arm is not None
            with self.lock:
                if bool(getattr(self.arm, "_freedrive", False)):
                    raise RuntimeError(
                        "FREEDRIVE ACTIF — désactiver Guide main avant MouthTube"
                    )
            if not os.path.isfile(MOUTH_START):
                raise RuntimeError(f"missing {MOUTH_START}")
            # Background — script is long-running launcher.
            subprocess.Popen(
                ["bash", MOUTH_START],
                stdout=open("/tmp/mouth_tube_ui_start.log", "ab"),
                stderr=subprocess.STDOUT,
                start_new_session=True,
            )
            self.last_ok = "mouth_tube start (async)"
        else:
            raise ValueError("action start|stop")
        self.last_error = ""

    def restart_pipeline(self) -> dict[str, Any]:
        """Spawn ui_restart_pipeline.sh async (hard-kill cam → Gemini face)."""
        global _RESTART_TS
        script = RESTART_SCRIPT
        with _RESTART_LOCK:
            now = time.monotonic()
            if now - _RESTART_TS < 8.0:
                raise RuntimeError("restart already in progress — réessayer dans quelques s")
            if not os.path.isfile(script):
                raise RuntimeError(f"missing {script}")
            _RESTART_TS = now
            try:
                # Script self-logs to /tmp/ui_restart_pipeline.log — don't block HTTP.
                subprocess.Popen(
                    ["bash", script],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    start_new_session=True,
                )
            except OSError as exc:
                raise RuntimeError(str(exc)) from exc
            sys.stderr.write(
                f"[manual_ui] Relancer → spawned {script} (log /tmp/ui_restart_pipeline.log)\n"
            )
            self.last_ok = "pipeline Relancer lancé (async)"
            self.last_error = ""
            return {"ok": True, "message": "pipeline restart launched", "script": script}

    @staticmethod
    def _clear_active() -> None:
        try:
            if os.path.isfile(ACTIVE_FLAG):
                os.remove(ACTIVE_FLAG)
        except OSError:
            pass


def _proc_running(needle: str) -> bool:
    try:
        out = subprocess.check_output(["pgrep", "-af", needle], text=True)
        for line in out.splitlines():
            if "pgrep" in line:
                continue
            if needle in line:
                return True
    except Exception:
        pass
    return False


def _run(cmd: list[str], ignore: bool = False) -> None:
    try:
        subprocess.run(cmd, check=not ignore, timeout=20)
    except Exception:
        if not ignore:
            raise


_CTRL: Optional[ManualController] = None


OVERLAY_JS = r"""
(function(){
  if (window.__airbotManualUiLoaded) return;
  window.__airbotManualUiLoaded = true;
  var host = location.hostname || "127.0.0.1";
  var PORT = %PORT%;
  var BASE = "http://" + host + ":" + PORT;
  var stepMm = %STEP_MM%;
  var stepDeg = %STEP_DEG%;

  var css = document.createElement("style");
  css.textContent = [
    "#airbot-manual-ui{position:fixed;left:10px;bottom:10px;z-index:2147483647;",
    "width:min(92vw,360px);font:13px/1.3 Arial,Helvetica,sans-serif;",
    "color:#e8eef6;background:rgba(10,14,20,.94);border:2px solid #3d8bfd;",
    "border-radius:12px;box-shadow:0 10px 28px rgba(0,0,0,.45);",
    "pointer-events:auto;user-select:none;}",
    "#airbot-manual-ui .hdr{display:flex;align-items:center;justify-content:space-between;",
    "gap:8px;padding:8px 10px;border-bottom:1px solid rgba(255,255,255,.12);",
    "cursor:pointer;}",
    "#airbot-manual-ui .hdr b{letter-spacing:.04em;text-transform:uppercase;font-size:12px;}",
    "#airbot-manual-ui .body{padding:8px 10px 10px;display:none;}",
    "#airbot-manual-ui.open .body{display:block;}",
    "#airbot-manual-ui .status{font-size:11px;opacity:.95;margin-bottom:8px;",
    "white-space:pre-wrap;word-break:break-word;}",
    "#airbot-manual-ui .row{display:flex;flex-wrap:wrap;gap:6px;margin:6px 0;}",
    "#airbot-manual-ui button{border:0;border-radius:8px;padding:8px 10px;",
    "font:700 12px/1 Arial,sans-serif;cursor:pointer;background:#1e2a3a;color:#e8eef6;}",
    "#airbot-manual-ui button:disabled{opacity:.5;cursor:wait;}",
    "#airbot-manual-ui .estop{background:#c62828;color:#fff;font-size:15px;",
    "padding:12px 14px;width:100%;letter-spacing:.06em;}",
    "#airbot-manual-ui .freedrive{background:#6a1b9a;color:#fff;font-size:14px;",
    "padding:12px 14px;width:100%;letter-spacing:.04em;border:2px solid #ce93d8;}",
    "#airbot-manual-ui .freedrive.on{background:#f9a825;color:#111;border-color:#ffecb3;",
    "animation:amuFdPulse 1.2s ease-in-out infinite;}",
    "@keyframes amuFdPulse{0%,100%{box-shadow:0 0 0 0 rgba(249,168,37,.55);}",
    "50%{box-shadow:0 0 0 6px rgba(249,168,37,0);}}",
    "#airbot-manual-ui .fd-banner{display:none;background:#f9a825;color:#111;",
    "font:800 12px/1.3 Arial,sans-serif;text-align:center;padding:8px 6px;",
    "border-radius:8px;margin-bottom:8px;letter-spacing:.08em;}",
    "#airbot-manual-ui .fd-banner.show{display:block;}",
    "#airbot-manual-ui .warn{background:#ef6c00;color:#fff;}",
    "#airbot-manual-ui .ok{background:#2e7d32;color:#fff;}",
    "#airbot-manual-ui .restart{background:#1565c0;color:#fff;font-size:14px;",
    "padding:12px 14px;width:100%;letter-spacing:.04em;border:2px solid #90caf9;}",
    "#airbot-manual-ui .restart:disabled{opacity:.65;cursor:wait;}",
    "#airbot-manual-ui .restart-hint{font-size:11px;opacity:.85;margin:2px 0 6px;min-height:1.2em;}",
    "#airbot-manual-ui .pose{font:11px/1.35 ui-monospace,Consolas,monospace;",
    "background:rgba(0,0,0,.35);padding:6px 8px;border-radius:8px;margin-top:6px;}",
    "#airbot-manual-ui .err{color:#ff8a80;font-size:11px;min-height:1.2em;margin-top:4px;}",
    "#airbot-manual-ui label{font-size:11px;opacity:.9;display:flex;align-items:center;gap:6px;}"
  ].join("");
  document.head.appendChild(css);

  var root = document.createElement("div");
  root.id = "airbot-manual-ui";
  root.className = "open";
  root.innerHTML =
    '<div class="hdr"><b>AIRBOT Manual (lent)</b><span id="amu-tog">▾</span></div>' +
    '<div class="body">' +
    '<div class="fd-banner" id="amu-fd-banner">FREEDRIVE ACTIF — bras guidable à la main</div>' +
    '<div class="status" id="amu-st">…</div>' +
    '<div class="row"><button type="button" class="estop" id="amu-estop">ESTOP</button></div>' +
    '<div class="row"><button type="button" class="freedrive" id="amu-fd">' +
    'Guide main OFF</button></div>' +
    '<div class="row"><button type="button" class="restart" id="amu-restart">Relancer</button></div>' +
    '<div class="restart-hint" id="amu-restart-hint"></div>' +
    '<div class="row">' +
    '<button type="button" class="warn" id="amu-clear">Clear ESTOP</button>' +
    '<button type="button" class="ok" id="amu-arm">Arm</button>' +
    '<button type="button" id="amu-disarm">Disarm</button>' +
    '</div>' +
    '<div class="row">' +
    '<button type="button" id="amu-accueil">Accueil</button>' +
    '<button type="button" id="amu-home">Home</button>' +
    '<button type="button" id="amu-obs">Observation</button>' +
    '</div>' +
    '<div class="row">' +
    '<button data-jog="x" data-sign="-1">−X base</button><button data-jog="x" data-sign="1">+X base</button>' +
    '<button data-jog="y" data-sign="-1">−Y base</button><button data-jog="y" data-sign="1">+Y base</button>' +
    '<button data-jog="z" data-sign="-1">−Z base</button><button data-jog="z" data-sign="1">+Z base</button>' +
    '</div>' +
    '<div class="row" style="font-size:11px;opacity:.9">Calib cam→pince (Gemini):</div>' +
    '<div class="row">' +
    '<button data-cam="x" data-sign="-1">−camX</button><button data-cam="x" data-sign="1">+camX</button>' +
    '<button data-cam="y" data-sign="-1">−camY</button><button data-cam="y" data-sign="1">+camY</button>' +
    '<button data-cam="z" data-sign="-1">−camZ</button><button data-cam="z" data-sign="1">+camZ</button>' +
    '</div>' +
    '<div class="row">' +
    '<button data-jog="rx" data-sign="-1">−Rx</button><button data-jog="rx" data-sign="1">+Rx</button>' +
    '<button data-jog="ry" data-sign="-1">−Ry</button><button data-jog="ry" data-sign="1">+Ry</button>' +
    '<button data-jog="rz" data-sign="-1">−Rz</button><button data-jog="rz" data-sign="1">+Rz</button>' +
    '</div>' +
    '<div class="row">' +
    '<button type="button" id="amu-gopen">Grip open</button>' +
    '<button type="button" id="amu-gclose">Grip close</button>' +
    '</div>' +
    '<div class="row">' +
    '<button type="button" id="amu-cup-start">Cup start</button>' +
    '<button type="button" id="amu-cup-stop">Cup stop</button>' +
    '<button type="button" id="amu-mt-start">MouthTube start</button>' +
    '<button type="button" id="amu-mt-stop">MouthTube stop</button>' +
    '</div>' +
    '<div class="row"><label><input type="checkbox" id="amu-dry"/> Dry-run</label>' +
    '<span style="font-size:11px;opacity:.85">step ' + stepMm + ' mm / ' + stepDeg + '°</span></div>' +
    '<div class="pose" id="amu-pose">TCP —</div>' +
    '<div class="err" id="amu-err"></div>' +
    '</div>';
  document.body.appendChild(root);

  var busy = false;
  var restarting = false;
  function setBusy(v){
    busy = v;
    var btns = root.querySelectorAll("button");
    for (var i=0;i<btns.length;i++){
      if (btns[i].id === "amu-estop") continue;
      if (btns[i].id === "amu-restart" && restarting) {
        btns[i].disabled = true;
        continue;
      }
      btns[i].disabled = !!v;
    }
  }

  async function api(path, body){
    var opt = { method: body ? "POST" : "GET", cache: "no-store",
      headers: body ? {"Content-Type":"application/json"} : undefined,
      body: body ? JSON.stringify(body) : undefined };
    var r = await fetch(BASE + path, opt);
    var j = await r.json().catch(function(){ return {ok:false,error:"bad json"}; });
    if (!r.ok || j.ok === false) throw new Error(j.error || ("HTTP "+r.status));
    return j;
  }

  function render(st){
    var el = document.getElementById("amu-st");
    var pose = document.getElementById("amu-pose");
    var err = document.getElementById("amu-err");
    var dry = document.getElementById("amu-dry");
    var fdBtn = document.getElementById("amu-fd");
    var fdBan = document.getElementById("amu-fd-banner");
    if (!el) return;
    var tcp = (st.tcp_mm || []).join(", ");
    var procs = st.procs || {};
    var fd = !!st.freedrive;
    el.textContent =
      "conn=" + !!st.connected + "  armed=" + !!st.armed +
      "  freedrive=" + fd +
      "  dry=" + !!st.dry_run + "  estop=" + !!st.estop +
      "\\ncup=" + !!procs.cup + "  mouth_tube=" + !!procs.mouth_tube +
      "  teleop=" + !!procs.teleop +
      "\\n" + (st.message || st.last_ok || "");
    pose.textContent = "TCP mm [" + tcp + "]  grip=" +
      (st.gripper_mm != null ? Number(st.gripper_mm).toFixed(1) : "?") + " mm" +
      "\\ncam " + (st.cam_mode || "?") + " · " + (st.cam_extrinsic || "");
    err.textContent = st.last_error || "";
    if (dry && document.activeElement !== dry) dry.checked = !!st.dry_run;
    if (fdBtn) {
      fdBtn.textContent = fd ? "Guide main ON — cliquer OFF" : "Guide main OFF — cliquer ON";
      if (fd) fdBtn.classList.add("on"); else fdBtn.classList.remove("on");
    }
    if (fdBan) {
      if (fd) fdBan.classList.add("show"); else fdBan.classList.remove("show");
    }
    root.style.borderColor = st.estop ? "#c62828" :
      (fd ? "#f9a825" : (st.armed ? "#2ee66a" : "#3d8bfd"));
  }

  async function refresh(){
    try {
      var st = await api("/api/status");
      render(st.status || st);
    } catch (e) {
      var err = document.getElementById("amu-err");
      if (err) err.textContent = String(e.message || e);
    }
  }

  async function act(path, body){
    if (busy && path !== "/api/estop") return;
    setBusy(true);
    try {
      var j = await api(path, body || {});
      render(j.status || j);
    } catch (e) {
      var err = document.getElementById("amu-err");
      if (err) err.textContent = String(e.message || e);
    } finally {
      setBusy(false);
    }
  }

  root.querySelector(".hdr").addEventListener("click", function(){
    root.classList.toggle("open");
    document.getElementById("amu-tog").textContent =
      root.classList.contains("open") ? "▾" : "▸";
  });
  document.getElementById("amu-estop").onclick = function(ev){
    ev.stopPropagation(); act("/api/estop", {});
  };
  document.getElementById("amu-fd").onclick = function(){
    var on = document.getElementById("amu-fd").classList.contains("on");
    act("/api/freedrive", {enable: !on});
  };
  document.getElementById("amu-restart").onclick = function(){
    if (restarting || busy) return;
    if (!window.confirm("Relancer Face Landmarks Gemini + YOLO / stéréo ?\\n(tue les anciens process caméra, pas MIPI)")) return;
    var btn = document.getElementById("amu-restart");
    var hint = document.getElementById("amu-restart-hint");
    restarting = true;
    if (btn) { btn.disabled = true; btn.textContent = "Relance…"; }
    if (hint) hint.textContent = "Arrêt caméra + redémarrage Gemini (~20–40s)…";
    fetch(BASE + "/api/restart", { method: "POST", cache: "no-store",
      headers: {"Content-Type":"application/json"}, body: "{}" })
      .then(function(r){ return r.json().catch(function(){ return {}; }); })
      .then(function(j){
        if (hint) {
          hint.textContent = (j && j.ok === false)
            ? ("Erreur: " + (j.error || "échec"))
            : "Pipeline en cours de relance — flux vidéo revient bientôt";
        }
        if (j && j.ok === false) {
          restarting = false;
          if (btn) { btn.disabled = false; btn.textContent = "Relancer"; }
          return;
        }
        setTimeout(function(){
          restarting = false;
          if (btn) { btn.disabled = false; btn.textContent = "Relancer"; }
          if (hint) hint.textContent = "Relance lancée — rafraîchis si le flux ne revient pas";
          refresh();
        }, 12000);
      })
      .catch(function(e){
        if (hint) hint.textContent = "Relance lancée (réponse HTTP coupée) — attente…";
        setTimeout(function(){
          restarting = false;
          if (btn) { btn.disabled = false; btn.textContent = "Relancer"; }
          refresh();
        }, 12000);
      });
  };
  document.getElementById("amu-clear").onclick = function(){ act("/api/clear_estop", {}); };
  document.getElementById("amu-arm").onclick = function(){ act("/api/arm", {armed:true}); };
  document.getElementById("amu-disarm").onclick = function(){ act("/api/arm", {armed:false}); };
  document.getElementById("amu-accueil").onclick = function(){ act("/api/pose", {name:"accueil"}); };
  document.getElementById("amu-home").onclick = function(){ act("/api/pose", {name:"home"}); };
  document.getElementById("amu-obs").onclick = function(){ act("/api/pose", {name:"observation"}); };
  document.getElementById("amu-gopen").onclick = function(){ act("/api/gripper", {action:"open"}); };
  document.getElementById("amu-gclose").onclick = function(){ act("/api/gripper", {action:"close"}); };
  document.getElementById("amu-cup-start").onclick = function(){ act("/api/cup", {action:"start"}); };
  document.getElementById("amu-cup-stop").onclick = function(){ act("/api/cup", {action:"stop"}); };
  document.getElementById("amu-mt-start").onclick = function(){ act("/api/mouth_tube", {action:"start"}); };
  document.getElementById("amu-mt-stop").onclick = function(){ act("/api/mouth_tube", {action:"stop"}); };
  document.getElementById("amu-dry").onchange = function(ev){
    act("/api/dry_run", {enable: !!ev.target.checked});
  };
  var jogBtns = root.querySelectorAll("[data-jog]");
  for (var i=0;i<jogBtns.length;i++){
    jogBtns[i].addEventListener("click", function(ev){
      var b = ev.currentTarget;
      act("/api/jog", {
        axis: b.getAttribute("data-jog"),
        sign: Number(b.getAttribute("data-sign")),
        step_mm: stepMm,
        step_deg: stepDeg
      });
    });
  }
  var camBtns = root.querySelectorAll("[data-cam]");
  for (var j=0;j<camBtns.length;j++){
    camBtns[j].addEventListener("click", function(ev){
      var b = ev.currentTarget;
      act("/api/jog_cam", {
        axis: b.getAttribute("data-cam"),
        sign: Number(b.getAttribute("data-sign")),
        step_mm: stepMm
      });
    });
  }
  setInterval(refresh, 800);
  refresh();
})();
"""


INDEX_HTML = """<!DOCTYPE html>
<html lang="fr">
<head>
<meta charset="utf-8"/>
<meta name="viewport" content="width=device-width,initial-scale=1"/>
<title>AIRBOT Manual UI</title>
<style>
body{margin:0;background:#0b1018;color:#e8eef6;font:16px/1.4 Arial,sans-serif;}
main{max-width:720px;margin:24px auto;padding:0 16px;}
a{color:#8ec7ff;}
</style>
</head>
<body>
<main>
  <h1>AIRBOT Manual (vitesse réduite)</h1>
  <p>Panneau aussi injecté dans
    <a href="http://__HOST__:8000/TogetheROS/">Face Landmarks / TogetheROS</a>.
  </p>
  <p>API: <a href="/api/status">/api/status</a> ·
     Overlay: <a href="/overlay.js">/overlay.js</a></p>
  <ul>
    <li>Pas jog défaut: __STEP_MM__ mm / __STEP_DEG__ ° (plafond serveur __STEP_MM_MAX__ mm)</li>
    <li>Intervalle mini entre commandes: __MIN_INTERVAL__ s</li>
    <li>ESTOP soft: /tmp/airbot_estop.flag</li>
    <li><b>Guide main</b> (freedrive / gravity compensation): arrête auto cup seek / MouthTube
        puis active la compensation de gravité. OFF laisse seek arrêté (Cup start / MouthTube).
        ESTOP désactive auto.</li>
    <li><b>Relancer</b>: hard-kill caméra / Face / bridge puis redémarre Gemini
        (<code>ui_restart_pipeline.sh</code>) — jamais MIPI. POST <code>/api/restart</code>.</li>
  </ul>
</main>
<script src="/overlay.js"></script>
</body>
</html>
"""


def _index_html(host: str) -> str:
    return (
        INDEX_HTML.replace("__HOST__", host)
        .replace("__STEP_MM__", str(STEP_MM_DEFAULT))
        .replace("__STEP_DEG__", str(STEP_DEG_DEFAULT))
        .replace("__STEP_MM_MAX__", str(STEP_MM_MAX))
        .replace("__MIN_INTERVAL__", str(MIN_CMD_INTERVAL_S))
    )


class _Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt: str, *args: Any) -> None:  # noqa: N802
        sys.stderr.write("[manual_ui] " + (fmt % args) + "\n")

    def _cors(self) -> None:
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET,POST,OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "*")

    def _send(self, code: int, body: bytes, ctype: str) -> None:
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self._cors()
        self.end_headers()
        self.wfile.write(body)

    def _json(self, code: int, payload: dict) -> None:
        self._send(code, json.dumps(payload).encode("utf-8"), "application/json")

    def do_OPTIONS(self) -> None:  # noqa: N802
        self.send_response(204)
        self._cors()
        self.end_headers()

    def do_GET(self) -> None:  # noqa: N802
        assert _CTRL is not None
        path = urlparse(self.path).path
        if path in ("/", "/index.html"):
            host = self.headers.get("Host", "192.168.128.10").split(":")[0]
            self._send(200, _index_html(host).encode("utf-8"), "text/html; charset=utf-8")
            return
        if path == "/overlay.js":
            js = (
                OVERLAY_JS.replace("%PORT%", str(PORT_DEFAULT))
                .replace("%STEP_MM%", str(STEP_MM_DEFAULT))
                .replace("%STEP_DEG%", str(STEP_DEG_DEFAULT))
            )
            self._send(200, js.encode("utf-8"), "application/javascript; charset=utf-8")
            return
        if path in ("/api/status", "/status"):
            self._json(200, {"ok": True, "status": _CTRL.status()})
            return
        if path in ("/api/restart", "/restart"):
            try:
                info = _CTRL.restart_pipeline()
                self._json(200, {**info, "status": _CTRL.status()})
            except Exception as exc:
                code = 429 if "already in progress" in str(exc) else 400
                _CTRL.last_error = str(exc)
                self._json(code, {"ok": False, "error": str(exc), "status": _CTRL.status()})
            return
        self._json(404, {"ok": False, "error": "not found"})

    def do_POST(self) -> None:  # noqa: N802
        assert _CTRL is not None
        path = urlparse(self.path).path
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n) if n else b"{}"
        try:
            body = json.loads(raw.decode("utf-8") or "{}")
        except json.JSONDecodeError:
            self._json(400, {"ok": False, "error": "bad json"})
            return
        try:
            if path in ("/api/restart", "/restart"):
                info = _CTRL.restart_pipeline()
                self._json(200, {**info, "status": _CTRL.status()})
                return
            if path == "/api/estop":
                _CTRL.estop()
            elif path == "/api/clear_estop":
                _CTRL.clear_estop()
            elif path == "/api/arm":
                _CTRL.set_armed(bool(body.get("armed", True)))
            elif path in ("/api/yield", "/yield"):
                _CTRL.yield_control()
            elif path == "/api/freedrive":
                _CTRL.set_freedrive(bool(body.get("enable", True)))
            elif path == "/api/jog":
                _CTRL.jog(
                    str(body.get("axis", "z")),
                    float(body.get("sign", 1)),
                    float(body.get("step_mm", STEP_MM_DEFAULT)),
                    float(body.get("step_deg", STEP_DEG_DEFAULT)),
                )
            elif path == "/api/jog_cam":
                _CTRL.jog_cam(
                    str(body.get("axis", "z")),
                    float(body.get("sign", 1)),
                    float(body.get("step_mm", STEP_MM_DEFAULT)),
                )
            elif path == "/api/pose":
                _CTRL.pose(str(body.get("name", "accueil")))
            elif path == "/api/gripper":
                _CTRL.gripper(str(body.get("action", "open")))
            elif path == "/api/dry_run":
                _CTRL.set_dry_run(bool(body.get("enable", False)))
            elif path == "/api/cup":
                _CTRL.cup(str(body.get("action", "stop")))
            elif path == "/api/mouth_tube":
                _CTRL.mouth_tube(str(body.get("action", "stop")))
            else:
                self._json(404, {"ok": False, "error": "not found"})
                return
            self._json(200, {"ok": True, "status": _CTRL.status()})
        except Exception as exc:
            code = 429 if "already in progress" in str(exc) else 400
            _CTRL.last_error = str(exc)
            self._json(code, {"ok": False, "error": str(exc), "status": _CTRL.status()})


def main() -> None:
    global _CTRL, PORT_DEFAULT
    PORT_DEFAULT = int(os.environ.get("AIRBOT_UI_PORT", "8014"))
    # Default LIVE unless AIRBOT_DRY_RUN=1.
    if _env_bool("AIRBOT_FORCE_LIVE", True) and not _env_bool("AIRBOT_DRY_RUN", False):
        os.environ["AIRBOT_DRY_RUN"] = "0"
    _CTRL = ManualController()

    def _shutdown_yield(*_a: Any) -> None:
        try:
            if _CTRL is not None:
                _CTRL.yield_control()
        except Exception:
            pass

    atexit.register(_shutdown_yield)
    signal.signal(signal.SIGTERM, lambda *_: (_shutdown_yield(), sys.exit(0)))
    httpd = ThreadingHTTPServer(("0.0.0.0", PORT_DEFAULT), _Handler)
    httpd.daemon_threads = True
    print(
        f"AIRBOT manual UI http://0.0.0.0:{PORT_DEFAULT}/  "
        f"dry_run={_CTRL.dry_run} step={STEP_MM_DEFAULT}mm max={STEP_MM_MAX}mm",
        flush=True,
    )
    try:
        httpd.serve_forever(poll_interval=0.3)
    except KeyboardInterrupt:
        pass
    finally:
        _shutdown_yield()
        httpd.server_close()


if __name__ == "__main__":
    main()
