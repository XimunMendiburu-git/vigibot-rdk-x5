#!/usr/bin/env python3
"""
Autonomous mouth-tube approach for RDK-X5 + AIRBOT + Orbbec Gemini.

State machine (AUTO_MODE=mouth_tube):
  SEEK_MOUTH  — face landmarks → mouth pixel + Gemini depth ROI
  APPROACH    — eye-in-hand P-servo until Z ≈ 0.20 m
  PTP_INSERT  — Cartesian PTP +0.18 m along camera-Z / approach axis
  DONE        — hold / safe stop

Assumptions (see docs/airbot-eye-in-hand.md):
  - Gemini color feeds Face Landmarks (eye-in-hand or fixed USB cam).
  - Depth /camera/depth/image_raw is HW-aligned to color.
  - Camera→base map: AIRBOT_CAM_MAP_* / AIRBOT_CAM_S* (default cam Z → base X).

HTTP (default :8013):
  GET /status     → JSON phase / distance / mouth uv / TCP
  GET /overlay.js → short FR overlay for Face UI :8000
  GET /           → debug page

Env highlights:
  MOUTH_APPROACH_Z_M=0.20   MOUTH_APPROACH_PTP_M=0.18
  MOUTH_APPROACH_HTTP_PORT=8013
  AIRBOT_DRY_RUN / AIRBOT_ESTOP_FLAG / AIRBOT_HOST
"""
from __future__ import annotations

import json
import math
import os
import sys
import threading
import time
from enum import Enum
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any, Optional, Sequence, Tuple

import numpy as np

# Board layout: scripts + vendor on PYTHONPATH.
_HERE = os.path.dirname(os.path.abspath(__file__))
for p in (
    _HERE,
    os.path.expanduser("~/vigibot-airbot/scripts"),
    os.path.expanduser("~/vigibot-airbot/third_party"),
    "/home/sunrise",
):
    if p and p not in sys.path:
        sys.path.insert(0, p)

import rclpy
from rclpy.callback_groups import ReentrantCallbackGroup
from rclpy.executors import MultiThreadedExecutor
from rclpy.node import Node
from sensor_msgs.msg import CameraInfo, Image
from std_msgs.msg import String
from ai_msgs.msg import PerceptionTargets

from airbot.driver import AirbotArm
from airbot.visual_servo import EyeInHandServo, ServoTarget

# 106-pt mouth keypoints (InsightFace / TROS faceLandmark106pts)
MOUTH_IDX = (84, 90, 87, 93, 98, 102)


class Phase(str, Enum):
    SEEK_MOUTH = "SEEK_MOUTH"
    APPROACH = "APPROACH"
    PTP_INSERT = "PTP_INSERT"
    DONE = "DONE"
    ESTOP = "ESTOP"


def _env_float(name: str, default: float) -> float:
    try:
        return float(os.environ.get(name, default))
    except ValueError:
        return default


def _env_int(name: str, default: int) -> int:
    try:
        return int(os.environ.get(name, default))
    except ValueError:
        return default


def _env_bool(name: str, default: bool = False) -> bool:
    v = os.environ.get(name)
    if v is None:
        return default
    return v.strip().lower() in ("1", "true", "yes", "on")


_STATUS_LOCK = threading.Lock()
_STATUS: dict[str, Any] = {
    "phase": Phase.SEEK_MOUTH.value,
    "message": "démarrage",
    "distance_m": None,
    "distance_cm": None,
    "remain_m": None,
    "remain_cm": None,
    "mouth_uv": None,
    "mouth_xyz_m": None,
    "ptp_fired": False,
    "dry_run": False,
    "armed": False,
    "ts": time.time(),
}


def _set_status(**kwargs: Any) -> None:
    with _STATUS_LOCK:
        _STATUS.update(kwargs)
        _STATUS["ts"] = time.time()


def _get_status() -> dict[str, Any]:
    with _STATUS_LOCK:
        return dict(_STATUS)


OVERLAY_JS = r"""
(function () {
  if (window.__mouthApproachOverlayLoaded) return;
  window.__mouthApproachOverlayLoaded = true;
  var PORT = %PORT%;
  var host = location.hostname || "127.0.0.1";
  var URL = "http://" + host + ":" + PORT + "/status";
  var el = document.createElement("div");
  el.id = "mouth-approach-overlay";
  el.style.cssText = [
    "position:fixed;left:0;right:0;bottom:18px;z-index:2147483646;",
    "pointer-events:none;display:flex;justify-content:center;",
    "font-family:Arial,Helvetica,sans-serif;"
  ].join("");
  el.innerHTML = '<div class="badge" style="min-width:min(88vw,460px);text-align:center;' +
    'padding:12px 18px;border-radius:12px;background:rgba(20,28,40,.90);' +
    'border:2px solid rgba(120,180,255,.7);color:#eef4ff;box-shadow:0 8px 24px rgba(0,0,0,.35);">' +
    '<div id="ma-phase" style="font:700 18px/1.2 sans-serif;letter-spacing:.04em;">…</div>' +
    '<div id="ma-sub" style="margin-top:6px;font:600 14px/1.3 sans-serif;opacity:.95;"></div>' +
    '</div>';
  document.body.appendChild(el);
  function paint(s) {
    if (!s) return;
    var ph = s.phase || "?";
    var rem = s.remain_cm != null ? Number(s.remain_cm).toFixed(0) + " cm restants" :
      (s.distance_cm != null ? Number(s.distance_cm).toFixed(0) + " cm" : "—");
    var badge = el.querySelector(".badge");
    var phaseEl = document.getElementById("ma-phase");
    var subEl = document.getElementById("ma-sub");
    var label = {
      SEEK_MOUTH: "RECHERCHE BOUCHE",
      APPROACH: "APPROCHE",
      PTP_INSERT: "PTP +18 cm",
      DONE: "TERMINE",
      ESTOP: "ARRET URGENCE"
    }[ph] || ph;
    phaseEl.textContent = label;
    subEl.textContent = rem + (s.message ? " · " + s.message : "");
    if (ph === "ESTOP") {
      badge.style.background = "rgba(140,20,20,.92)";
      badge.style.borderColor = "rgba(255,140,140,.9)";
    } else if (ph === "DONE") {
      badge.style.background = "rgba(12,110,55,.92)";
      badge.style.borderColor = "rgba(120,255,170,.85)";
    } else if (ph === "PTP_INSERT") {
      badge.style.background = "rgba(140,90,10,.92)";
      badge.style.borderColor = "rgba(255,200,80,.9)";
    } else {
      badge.style.background = "rgba(20,28,40,.90)";
      badge.style.borderColor = "rgba(120,180,255,.7)";
    }
  }
  function tick() {
    fetch(URL, { cache: "no-store" })
      .then(function (r) { return r.json(); })
      .then(paint)
      .catch(function () {});
  }
  setInterval(tick, 300);
  tick();
})();
"""


class _HttpHandler(BaseHTTPRequestHandler):
    def log_message(self, fmt: str, *args: Any) -> None:  # noqa: A003
        return

    def _send(self, code: int, body: bytes, ctype: str) -> None:
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self) -> None:  # noqa: N802
        path = self.path.split("?", 1)[0]
        port = _env_int("MOUTH_APPROACH_HTTP_PORT", 8013)
        if path in ("/status", "/status.json"):
            body = json.dumps(_get_status(), ensure_ascii=False).encode("utf-8")
            self._send(200, body, "application/json; charset=utf-8")
            return
        if path == "/overlay.js":
            js = OVERLAY_JS.replace("%PORT%", str(port)).encode("utf-8")
            self._send(200, js, "application/javascript; charset=utf-8")
            return
        if path in ("/", "/index.html"):
            html = (
                "<!doctype html><meta charset=utf-8><title>Mouth approach</title>"
                "<pre id=p></pre><script>"
                "async function t(){const r=await fetch('/status');"
                "p.textContent=JSON.stringify(await r.json(),null,2);} "
                "setInterval(t,400);t();</script>"
            ).encode("utf-8")
            self._send(200, html, "text/html; charset=utf-8")
            return
        self._send(404, b"not found", "text/plain")


def _start_http(port: int) -> Optional[ThreadingHTTPServer]:
    if port <= 0:
        return None
    srv = ThreadingHTTPServer(("0.0.0.0", port), _HttpHandler)
    th = threading.Thread(target=srv.serve_forever, daemon=True)
    th.start()
    return srv


def _depth_roi_median_m(
    depth_msg: Image, u: float, v: float, half: int = 6
) -> Optional[float]:
    h, w = depth_msg.height, depth_msg.width
    arr = np.frombuffer(depth_msg.data, dtype=np.uint16).reshape((h, w))
    ui = int(round(u))
    vi = int(round(v))
    u0 = max(0, ui - half)
    u1 = min(w, ui + half + 1)
    v0 = max(0, vi - half)
    v1 = min(h, vi + half + 1)
    if u1 <= u0 or v1 <= v0:
        return None
    roi = arr[v0:v1, u0:u1]
    valid = roi[(roi > 80) & (roi < 20000)]  # 8 cm .. 20 m
    if valid.size < 4:
        return None
    return float(np.median(valid)) / 1000.0


def _mouth_center_uv(pts: Sequence[Any]) -> Optional[Tuple[float, float]]:
    need = max(MOUTH_IDX)
    if len(pts) <= need:
        return None
    xs = [float(pts[i].x) for i in MOUTH_IDX]
    ys = [float(pts[i].y) for i in MOUTH_IDX]
    if max(xs) - min(xs) < 4.0 or max(ys) - min(ys) < 2.0:
        return None
    return sum(xs) / len(xs), sum(ys) / len(ys)


class MouthApproachNode(Node):
    def __init__(self) -> None:
        super().__init__("mouth_approach_ptp")
        self._cg = ReentrantCallbackGroup()
        self.phase = Phase.SEEK_MOUTH
        self.z_target = _env_float("MOUTH_APPROACH_Z_M", 0.20)
        self.z_tol = _env_float("MOUTH_APPROACH_Z_TOL_M", 0.025)
        self.ptp_m = _env_float("MOUTH_APPROACH_PTP_M", 0.18)
        self.ptp_max = _env_float("MOUTH_APPROACH_PTP_MAX_M", 0.20)
        self.ready_n = max(1, _env_int("MOUTH_APPROACH_CONFIRM_N", 3))
        self.loop_hz = max(2.0, _env_float("MOUTH_APPROACH_HZ", 8.0))
        self.status_json = os.environ.get(
            "MOUTH_APPROACH_STATUS_JSON", "/tmp/mouth_approach_status.json"
        )
        self.estop_flag = os.environ.get("AIRBOT_ESTOP_FLAG", "/tmp/airbot_estop.flag")
        self.arm_enable = _env_bool("AIRBOT_ENABLE", True)
        self.require_face = _env_bool("MOUTH_APPROACH_REQUIRE_FACE", True)

        # Intrinsics (updated from camera_info when available).
        self.fx = _env_float("CUP_STEREO_FX", 450.0)
        self.fy = _env_float("CUP_STEREO_FY", 450.0)
        self.cx = _env_float("CUP_STEREO_CX", 320.0)
        self.cy = _env_float("CUP_STEREO_CY", 176.0)
        self._lm_wh: Optional[Tuple[int, int]] = None

        self._lock = threading.Lock()
        self._arm_lock = threading.Lock()
        self._depth_msg: Optional[Image] = None
        self._mouth_uv: Optional[Tuple[float, float]] = None
        self._mouth_xyz: Optional[Tuple[float, float, float]] = None
        self._mouth_uv_ts = 0.0
        self._z_filt: Optional[float] = None
        self._ready_hits = 0
        self._ptp_fired = False
        self._last_msg = "init"
        self._lost_since: Optional[float] = None
        self._arm: Optional[AirbotArm] = None
        self._servo: Optional[EyeInHandServo] = None
        self.lm_fresh_s = _env_float("MOUTH_LM_FRESH_S", 0.80)
        self.z_max_m = _env_float("MOUTH_APPROACH_Z_MAX_M", 1.60)
        self.z_jump_m = _env_float("MOUTH_APPROACH_Z_JUMP_M", 0.35)

        topic_lm = os.environ.get(
            "MOUTH_TOPIC_IN", "/hobot_face_landmarks_detection"
        )
        topic_depth = os.environ.get("CUP_DEPTH_TOPIC", "/camera/depth/image_raw")
        topic_info = os.environ.get(
            "CUP_DEPTH_INFO_TOPIC", "/camera/color/camera_info"
        )

        self.create_subscription(
            PerceptionTargets, topic_lm, self._on_landmarks, 10, callback_group=self._cg
        )
        self.create_subscription(
            Image, topic_depth, self._on_depth, 10, callback_group=self._cg
        )
        self.create_subscription(
            CameraInfo, topic_info, self._on_info, 10, callback_group=self._cg
        )
        self.pub_state = self.create_publisher(String, "/mouth_approach_state", 10)
        period = 1.0 / self.loop_hz
        self.create_timer(period, self._tick, callback_group=self._cg)

        self._http = _start_http(_env_int("MOUTH_APPROACH_HTTP_PORT", 8013))
        self._log(
            f"ready phase=SEEK_MOUTH z_target={self.z_target:.2f}m "
            f"ptp={self.ptp_m:.2f}m dry_run={_env_bool('AIRBOT_DRY_RUN', False)}"
        )
        self._publish_status("attente landmarks + profondeur")

    def _log(self, msg: str) -> None:
        self.get_logger().info(msg)
        try:
            with open("/tmp/mouth_approach_ptp.log", "a", encoding="utf-8") as f:
                f.write(f"{time.strftime('%H:%M:%S')} {msg}\n")
        except Exception:
            pass

    def _on_info(self, msg: CameraInfo) -> None:
        k = msg.k
        if len(k) >= 6 and float(k[0]) > 1.0:
            self.fx = float(k[0])
            self.fy = float(k[4]) if float(k[4]) > 1.0 else self.fx
            self.cx = float(k[2])
            self.cy = float(k[5])

    def _on_depth(self, msg: Image) -> None:
        with self._lock:
            self._depth_msg = msg

    def _extract_kps(self, msg: PerceptionTargets):
        best = None
        best_n = 0
        for t in msg.targets:
            for p in t.points:
                if (
                    p.type in ("face_kps", "face_landmarks", "landmarks")
                    or len(p.point) == 106
                ):
                    if len(p.point) > best_n:
                        best = p.point
                        best_n = len(p.point)
        return best

    def _on_landmarks(self, msg: PerceptionTargets) -> None:
        pts = self._extract_kps(msg)
        if pts is None:
            return
        uv = _mouth_center_uv(pts)
        if uv is None:
            return
        # Infer landmark image size from point extents (fallback 960x544 bridge).
        xs = [float(p.x) for p in pts]
        ys = [float(p.y) for p in pts]
        w_guess = max(320, int(max(xs) * 1.05) + 8)
        h_guess = max(240, int(max(ys) * 1.05) + 8)
        # Prefer known Gemini bridge size if extents fit.
        if max(xs) <= 960 and max(ys) <= 544:
            w_guess, h_guess = 960, 544
        self._lm_wh = (w_guess, h_guess)
        with self._lock:
            self._mouth_uv = uv
            self._mouth_uv_ts = time.monotonic()
            self._lost_since = None

    def _arm_estopped(self) -> bool:
        return os.path.isfile(self.estop_flag)

    def _ensure_arm(self) -> bool:
        if not self.arm_enable:
            return False
        if self._arm is not None and self._servo is not None:
            return True
        with self._arm_lock:
            if self._arm is not None and self._servo is not None:
                return True
            try:
                # Unique gRPC client name — MultiThreadedExecutor can race ticks.
                os.environ.setdefault(
                    "AIRBOT_CLIENT_NAME",
                    f"rdk-mouth-tube-{os.getpid()}",
                )
                force_dry = _env_bool("AIRBOT_DRY_RUN", False)
                cname = os.environ.get(
                    "AIRBOT_CLIENT_NAME", f"rdk-mouth-tube-{os.getpid()}"
                )
                arm = AirbotArm(
                    dry_run=True if force_dry else False,
                    client_name=cname,
                )
                last_exc: Optional[BaseException] = None
                if force_dry:
                    arm.connect(timeout_s=1.0)
                else:
                    for attempt in range(1, 4):
                        try:
                            # Fresh client name each retry (SDK rejects duplicates).
                            arm = AirbotArm(
                                dry_run=False,
                                client_name=f"{cname}-a{attempt}",
                            )
                            arm.connect(timeout_s=5.0)
                            last_exc = None
                            break
                        except Exception as exc:
                            last_exc = exc
                            self._log(
                                f"AIRBOT connect try {attempt}/3 failed: {exc}"
                            )
                            time.sleep(0.6)
                    if last_exc is not None:
                        self._log(
                            f"AIRBOT unreachable after retries — DRY_RUN ({last_exc})"
                        )
                        arm = AirbotArm(
                            dry_run=True,
                            client_name=f"rdk-mouth-dry-{os.getpid()}",
                        )
                        arm.connect()
                # Approach uses soft cart steps; PTP has its own clamp.
                arm.limits.cart_max_step_m = _env_float(
                    "AIRBOT_SERVO_MAX_STEP_M", 0.010
                )
                servo = EyeInHandServo(arm)
                servo.z_target = self.z_target
                servo.z_tol = self.z_tol
                servo.follow_only = False
                self._arm = arm
                self._servo = servo
                self._log(
                    f"AIRBOT ready dry_run={arm.dry_run} "
                    f"host={arm.host}:{arm.port} client={arm.client_name}"
                )
                return True
            except Exception as exc:
                self.get_logger().error(f"AIRBOT init failed: {exc}")
                self.arm_enable = False
                return False

    def _sample_mouth_3d(self) -> Optional[ServoTarget]:
        with self._lock:
            uv = self._mouth_uv
            uv_ts = self._mouth_uv_ts
            depth = self._depth_msg
            lm_wh = self._lm_wh
        if uv is None or depth is None:
            return None
        if (time.monotonic() - uv_ts) > self.lm_fresh_s:
            return None
        u_lm, v_lm = uv
        dw, dh = depth.width, depth.height
        if lm_wh is not None and lm_wh[0] > 1 and lm_wh[1] > 1:
            u = u_lm * (dw / float(lm_wh[0]))
            v = v_lm * (dh / float(lm_wh[1]))
        else:
            u, v = u_lm, v_lm
        z_raw = _depth_roi_median_m(
            depth, u, v, half=_env_int("MOUTH_DEPTH_HALF_PX", 8)
        )
        if z_raw is None or z_raw < 0.08 or z_raw > self.z_max_m:
            return None
        # Reject / soften sudden depth spikes (holes, background bleed).
        if self._z_filt is None:
            z_m = z_raw
        elif abs(z_raw - self._z_filt) > self.z_jump_m:
            # Ignore outlier this tick; keep previous if still fresh enough.
            return None
        else:
            z_m = 0.65 * self._z_filt + 0.35 * z_raw
        self._z_filt = z_m
        fx, fy, cx, cy = self.fx, self.fy, self.cx, self.cy
        # If intrinsics look mismatched to depth size, re-center principal point.
        if abs(dw - 2 * cx) > 120:
            cx = dw / 2.0
            cy = dh / 2.0
        x_m = (u - cx) * z_m / fx if fx > 1 else 0.0
        y_m = (v - cy) * z_m / fy if fy > 1 else 0.0
        with self._lock:
            self._mouth_xyz = (x_m, y_m, z_m)
        return ServoTarget(x_m=x_m, y_m=y_m, z_m=z_m)

    def _approach_axis_base(self) -> Tuple[float, float, float]:
        """Unit vector in base frame along camera +Z (toward scene / mouth)."""
        assert self._servo is not None
        from airbot.cam_tcp import CamTcpExtrinsic

        ext = getattr(self._servo, "ext", None) or CamTcpExtrinsic.from_env()
        ori = None
        try:
            if self._arm is not None:
                _pos, ori = self._arm.get_pose()
        except Exception:
            ori = None
        d = ext.cam_to_base([0.0, 0.0, 1.0], ori)
        n = math.sqrt(d[0] * d[0] + d[1] * d[1] + d[2] * d[2]) or 1.0
        return d[0] / n, d[1] / n, d[2] / n

    def _publish_status(self, message: str) -> None:
        self._last_msg = message
        xyz = None
        uv = None
        with self._lock:
            xyz = self._mouth_xyz
            uv = self._mouth_uv
        dist = None if xyz is None else float(xyz[2])
        remain = None if dist is None else max(0.0, dist - self.z_target)
        dry = bool(self._arm.dry_run) if self._arm else _env_bool("AIRBOT_DRY_RUN", False)
        armed = bool(self._arm._armed) if self._arm else False
        payload = {
            "phase": self.phase.value,
            "message": message,
            "distance_m": None if dist is None else round(dist, 4),
            "distance_cm": None if dist is None else round(dist * 100.0, 1),
            "remain_m": None if remain is None else round(remain, 4),
            "remain_cm": None if remain is None else round(remain * 100.0, 1),
            "z_target_m": self.z_target,
            "ptp_m": self.ptp_m,
            "mouth_uv": None if uv is None else [round(uv[0], 1), round(uv[1], 1)],
            "mouth_xyz_m": None
            if xyz is None
            else [round(xyz[0], 4), round(xyz[1], 4), round(xyz[2], 4)],
            "ptp_fired": self._ptp_fired,
            "dry_run": dry,
            "armed": armed,
            "auto_mode": "mouth_tube",
        }
        _set_status(**payload)
        try:
            with open(self.status_json, "w", encoding="utf-8") as f:
                json.dump(payload, f, ensure_ascii=False)
        except Exception:
            pass
        try:
            msg = String()
            msg.data = json.dumps(payload, ensure_ascii=False)
            self.pub_state.publish(msg)
        except Exception:
            pass

    def _enter(self, phase: Phase, message: str) -> None:
        if self.phase != phase:
            self._log(f"phase {self.phase.value} → {phase.value}: {message}")
        self.phase = phase
        self._publish_status(message)

    def _tick(self) -> None:
        if self._arm_estopped():
            if self.phase != Phase.ESTOP:
                try:
                    if self._arm is not None:
                        self._arm.estop()
                except Exception:
                    pass
                self._enter(Phase.ESTOP, "ESTOP logiciel (/tmp/airbot_estop.flag)")
            else:
                self._publish_status("ESTOP — retire le flag pour reprendre")
            return

        if self.phase == Phase.ESTOP:
            # Auto-recover when flag cleared → seek again.
            self._ready_hits = 0
            self._ptp_fired = False
            if self._servo:
                self._servo.reset()
            self._enter(Phase.SEEK_MOUTH, "reprise après ESTOP")
            return

        if self.phase == Phase.DONE:
            self._publish_status(
                "terminé — tube avancé" if self._ptp_fired else "terminé"
            )
            return

        tgt = self._sample_mouth_3d()
        if tgt is None:
            now = time.monotonic()
            if self._lost_since is None:
                self._lost_since = now
            lost = now - self._lost_since
            if self.phase == Phase.APPROACH and lost > 1.5:
                self._ready_hits = 0
                self._enter(Phase.SEEK_MOUTH, "bouche / profondeur perdue")
            elif self.phase == Phase.SEEK_MOUTH:
                self._publish_status("cherche bouche (landmarks + profondeur)")
            return
        self._lost_since = None

        if self.phase == Phase.SEEK_MOUTH:
            self._enter(
                Phase.APPROACH,
                f"bouche vue Z={tgt.z_m*100:.0f}cm → approche {self.z_target*100:.0f}cm",
            )
            if self._ensure_arm() and self._servo is not None and self._arm is not None:
                self._servo.reset()
                try:
                    if not self._arm._armed:
                        self._arm.arm()
                except Exception as exc:
                    self._log(f"arm() failed: {exc}")
            # fall through to approach this tick

        if self.phase == Phase.APPROACH:
            if not self._ensure_arm() or self._servo is None or self._arm is None:
                self._publish_status(
                    f"approche sans bras Z={tgt.z_m*100:.0f}cm (AIRBOT off)"
                )
                if abs(tgt.z_m - self.z_target) <= self.z_tol:
                    self._ready_hits += 1
                else:
                    self._ready_hits = 0
                if self._ready_hits >= self.ready_n:
                    self._enter(Phase.PTP_INSERT, "seuil 20cm (sans bras) → PTP dry")
                return

            try:
                if not self._arm._armed:
                    self._arm.arm()
            except Exception as exc:
                self._publish_status(f"arm error: {exc}")
                return

            st = self._servo.step(tgt)
            remain = max(0.0, tgt.z_m - self.z_target)
            self._publish_status(
                f"{st.message} | reste {remain*100:.0f}cm avant PTP"
            )
            # Trigger PTP on range alone (±tol), even if XY not perfectly centered —
            # tube insert is primarily axial.
            if abs(tgt.z_m - self.z_target) <= self.z_tol and tgt.z_m > 0.05:
                self._ready_hits += 1
            else:
                self._ready_hits = 0
            if self._ready_hits >= self.ready_n:
                self._enter(
                    Phase.PTP_INSERT,
                    f"Z≈{tgt.z_m*100:.0f}cm → PTP +{self.ptp_m*100:.0f}cm",
                )

        if self.phase == Phase.PTP_INSERT:
            self._do_ptp_insert()

    def _do_ptp_insert(self) -> None:
        if self._ptp_fired:
            self._enter(Phase.DONE, "PTP déjà exécuté")
            return
        if not self._ensure_arm() or self._arm is None or self._servo is None:
            self._ptp_fired = True
            self._enter(Phase.DONE, "PTP ignoré (pas de bras)")
            return
        ax, ay, az = self._approach_axis_base()
        # Toward mouth = along camera +Z in base.
        dxyz = (ax * self.ptp_m, ay * self.ptp_m, az * self.ptp_m)
        self._publish_status(
            f"PTP en cours Δ=({dxyz[0]*100:.0f},{dxyz[1]*100:.0f},{dxyz[2]*100:.0f})cm"
        )
        self._log(
            f"PTP_INSERT dxyz_m=({dxyz[0]:.3f},{dxyz[1]:.3f},{dxyz[2]:.3f}) "
            f"max={self.ptp_max:.2f}"
        )
        try:
            ok = self._arm.move_ptp_delta(
                dxyz,
                max_delta_m=self.ptp_max,
                velocity_scale=_env_float("MOUTH_APPROACH_PTP_VEL", 0.12),
                acceleration_scale=_env_float("MOUTH_APPROACH_PTP_ACC", 0.10),
                blocking=True,
                return_to_servo=False,
            )
            self._ptp_fired = True
            self._enter(
                Phase.DONE,
                f"PTP {'OK' if ok else 'ECHEC'} +{self.ptp_m*100:.0f}cm — hold",
            )
            self._log(f"PTP done ok={ok}")
        except Exception as exc:
            self._ptp_fired = True
            self._enter(Phase.DONE, f"PTP erreur: {exc}")
            self._log(f"PTP error: {exc}")


def main() -> int:
    # Sideline cup-as-primary: this process owns AUTO_MODE=mouth_tube.
    os.environ.setdefault("AUTO_MODE", "mouth_tube")
    rclpy.init()
    node = MouthApproachNode()
    executor = MultiThreadedExecutor(num_threads=4)
    executor.add_node(node)
    try:
        executor.spin()
    except KeyboardInterrupt:
        pass
    finally:
        try:
            if node._arm is not None:
                node._arm.disarm()
                node._arm.close()
        except Exception:
            pass
        if node._http is not None:
            try:
                node._http.shutdown()
            except Exception:
                pass
        node.destroy_node()
        rclpy.shutdown()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
