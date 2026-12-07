#!/usr/bin/env python3
"""
Mouth-open → YOLO cup → Orbbec Gemini 335 depth, then per-frame YOLO+distance.

Flow:
  1) /mouth_open_alert (immediate) → snapshot face UV+depth → /tmp/mouth_face_pose.json
     → yolo_seek → approach → center → grasp
  2) After CLOSE+LIFT → offer_face uses ONLY the stored pose (no face re-detect;
     bottle blocks the camera). HOLD at offer_xyz then light retreat.
  3) Mouth-open trigger thresholds unchanged (hold=0, thresh 0.22); snapshot is additive.

Depth: Z from /camera/depth/image_raw (uint16 millimetres, HW-aligned to color).
Relative: X=(u-cx)*Z/fx, Y=(v-cy)*Z/fy, range=sqrt(X²+Y²+Z²)
"""
from __future__ import annotations

import gc
import json
import math
import os
import subprocess
import sys
import threading
import time
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any, Optional, Sequence

import numpy as np
import rclpy
from rclpy.callback_groups import MutuallyExclusiveCallbackGroup
from rclpy.executors import MultiThreadedExecutor
from rclpy.node import Node
from sensor_msgs.msg import CameraInfo, CompressedImage, Image
from std_msgs.msg import Bool, Float32, String

try:
    from ai_msgs.msg import PerceptionTargets
except Exception:  # pragma: no cover — board always has TROS ai_msgs
    PerceptionTargets = None  # type: ignore

_PYDEV = os.environ.get("CUP_PYDEV_ROOT", "/app/pydev_demo")
if _PYDEV not in sys.path:
    sys.path.insert(0, _PYDEV)

COCO_CUP_ID = 41
COCO_NAMES = [
    "person", "bicycle", "car", "motorcycle", "airplane", "bus", "train", "truck",
    "boat", "traffic light", "fire hydrant", "stop sign", "parking meter", "bench",
    "bird", "cat", "dog", "horse", "sheep", "cow", "elephant", "bear", "zebra",
    "giraffe", "backpack", "umbrella", "handbag", "tie", "suitcase", "frisbee",
    "skis", "snowboard", "sports ball", "kite", "baseball bat", "baseball glove",
    "skateboard", "surfboard", "tennis racket", "bottle", "wine glass", "cup",
    "fork", "knife", "spoon", "bowl", "banana", "apple", "sandwich", "orange",
    "broccoli", "carrot", "hot dog", "pizza", "donut", "cake", "chair", "couch",
    "potted plant", "bed", "dining table", "toilet", "tv", "laptop", "mouse",
    "remote", "keyboard", "cell phone", "microwave", "oven", "toaster", "sink",
    "refrigerator", "book", "clock", "vase", "scissors", "teddy bear", "hair drier",
    "toothbrush",
]

PHASE_IDLE = "idle"
PHASE_YOLO = "yolo_seek"
PHASE_STEREO = "stereo_ranging"
PHASE_FOUND = "found"
PHASE_APPROACH = "approach"  # APPROACH_TO_25CM
PHASE_CENTER = "center"  # CENTER_IN_IMAGE (2D only)
PHASE_GRASP = "grasp"  # OPEN→ADVANCE→CLOSE→LIFT only (grab validate)
PHASE_OFFER_FACE = "offer_face"  # post-grasp: stored mouth pose → bottle ~10 cm
PHASE_ERROR = "error"

# Idle UI: mouth-open alert alone starts YOLO seek — never conflate with offer_face.
MSG_IDLE_MOUTH = "attente bouche"
MSG_POSE_STORED = "pose visage stockée"
MSG_OFFER_FACE = "offre pose stockée"

# InsightFace / TROS faceLandmark106pts — nose tip ≈ 86; mouth used as fallback.
_FACE_NOSE_IDX = 86
_FACE_MOUTH_IDX = (84, 90, 87, 93, 98, 102)

# Scripts dir on PYTHONPATH for `import airbot`.
_SCRIPTS_DIR = os.path.dirname(os.path.abspath(__file__))
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)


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


def _bpu_core_num() -> str:
    try:
        with open("/sys/devices/system/bpu/core_num", encoding="utf-8") as f:
            return f.read().strip() or "?"
    except OSError:
        return "?"


def _now_iso() -> str:
    return datetime.now().isoformat(timespec="seconds")


def _image_to_bgr(msg: Image) -> Optional[np.ndarray]:
    h, w = msg.height, msg.width
    enc = (msg.encoding or "").lower()
    data = np.frombuffer(msg.data, dtype=np.uint8)
    try:
        if enc in ("bgr8", "rgb8"):
            img = data.reshape((h, w, 3))
            return img if enc == "bgr8" else img[:, :, ::-1].copy()
        if enc in ("nv12", "yuv420", "yuv420sp"):
            yuv = data.reshape((h * 3 // 2, w))
            import cv2

            return cv2.cvtColor(yuv, cv2.COLOR_YUV2BGR_NV12)
        if enc in ("mono8", "8uc1"):
            import cv2

            gray = data.reshape((h, w))
            return cv2.cvtColor(gray, cv2.COLOR_GRAY2BGR)
    except Exception:
        return None
    return None


def _compressed_to_bgr(msg: CompressedImage) -> Optional[np.ndarray]:
    try:
        import cv2

        arr = np.frombuffer(msg.data, dtype=np.uint8)
        return cv2.imdecode(arr, cv2.IMREAD_COLOR)
    except Exception:
        return None


def _depth_roi_median_m(
    depth_msg: Image, u0: int, v0: int, u1: int, v1: int
) -> Optional[float]:
    h, w = depth_msg.height, depth_msg.width
    arr = np.frombuffer(depth_msg.data, dtype=np.uint16).reshape((h, w))
    u0 = max(0, min(w - 1, u0))
    u1 = max(0, min(w, u1))
    v0 = max(0, min(h - 1, v0))
    v1 = max(0, min(h, v1))
    if u1 <= u0 or v1 <= v0:
        return None
    bw, bh = u1 - u0, v1 - v0
    cu0 = u0 + int(bw * 0.3)
    cu1 = u0 + int(bw * 0.7)
    cv0 = v0 + int(bh * 0.3)
    cv1 = v0 + int(bh * 0.7)
    roi = arr[cv0:cv1, cu0:cu1]
    valid = roi[(roi > 0) & (roi < 20000)]
    if valid.size < 5:
        return None
    return float(np.median(valid)) / 1000.0


def _depth_point_median_m(
    depth_msg: Image, u: float, v: float, half: int = 8
) -> Optional[float]:
    """Median depth (m) in a small window around a landmark / ROI center."""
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


def _face_center_uv_from_kps(pts) -> Optional[tuple[float, float]]:
    """Prefer nose tip, else landmark centroid, else mouth cluster."""
    n = len(pts)
    if n <= 0:
        return None
    if n > _FACE_NOSE_IDX:
        return float(pts[_FACE_NOSE_IDX].x), float(pts[_FACE_NOSE_IDX].y)
    need = max(_FACE_MOUTH_IDX)
    if n > need:
        xs = [float(pts[i].x) for i in _FACE_MOUTH_IDX]
        ys = [float(pts[i].y) for i in _FACE_MOUTH_IDX]
        return sum(xs) / len(xs), sum(ys) / len(ys)
    xs = [float(p.x) for p in pts]
    ys = [float(p.y) for p in pts]
    return sum(xs) / len(xs), sum(ys) / len(ys)


def _draw_dets(
    bgr: np.ndarray,
    dets: list[dict[str, Any]],
    title: str,
    distance_cm: Optional[float] = None,
) -> np.ndarray:
    import cv2

    out = bgr.copy()
    h, w = out.shape[:2]
    for d in dets:
        x0, y0, x1, y1 = [int(v) for v in d["xyxy"]]
        ok = d["name"].lower() in ("cup", "bottle", "wine glass", "bowl") or d[
            "cls"
        ] in (39, 40, 41, 45)
        color = (40, 220, 40) if ok else (80, 180, 255)
        cv2.rectangle(out, (x0, y0), (x1, y1), color, 3)
        label = f"{d['name']} {d['score']:.2f}"
        cv2.putText(
            out, label, (x0, max(22, y0 - 8)),
            cv2.FONT_HERSHEY_SIMPLEX, 0.7, color, 2, cv2.LINE_AA,
        )
    # Top banner
    cv2.rectangle(out, (0, 0), (w, 44), (0, 0, 0), -1)
    cv2.putText(
        out, title[:64], (12, 30),
        cv2.FONT_HERSHEY_SIMPLEX, 0.85, (0, 255, 255), 2, cv2.LINE_AA,
    )
    # Big simple distance readout (primary UX)
    if distance_cm is not None and distance_cm > 0:
        txt = f"{distance_cm:.0f} cm"
        font_scale = max(1.8, min(4.0, w / 280.0))
        thickness = max(3, int(font_scale * 2))
        (tw, th), _ = cv2.getTextSize(
            txt, cv2.FONT_HERSHEY_SIMPLEX, font_scale, thickness
        )
        x = max(10, (w - tw) // 2)
        y = min(h - 20, h // 2 + th // 2)
        cv2.rectangle(
            out,
            (x - 16, y - th - 16),
            (x + tw + 16, y + 20),
            (0, 0, 0),
            -1,
        )
        cv2.putText(
            out, txt, (x, y),
            cv2.FONT_HERSHEY_SIMPLEX, font_scale, (40, 255, 80), thickness, cv2.LINE_AA,
        )
        cv2.putText(
            out, "DISTANCE", (x, y - th - 22),
            cv2.FONT_HERSHEY_SIMPLEX, 0.8, (200, 255, 200), 2, cv2.LINE_AA,
        )
    return out


class YoloRunner:
    def __init__(
        self,
        model_path: str,
        score: float,
        nms: float,
        bpu_cores: Optional[list[int]] = None,
        priority: Optional[int] = None,
    ) -> None:
        import hbm_runtime
        import utils.preprocess_utils as pre_utils
        import utils.postprocess_utils as post_utils

        self._pre = pre_utils
        self._post = post_utils
        self.model = hbm_runtime.HB_HBMRuntime(model_path)
        self.model_name = self.model.model_names[0]
        self.input_names = self.model.input_names[self.model_name]
        self.output_names = self.model.output_names[self.model_name]
        self.input_shapes = self.model.input_shapes[self.model_name]
        self.output_quants = self.model.output_quants[self.model_name]
        self.input_H = self.input_shapes[self.input_names[0]][2]
        self.input_W = self.input_shapes[self.input_names[0]][3]
        # Default runtime is bpu_cores=[-1] (auto). X5 often exposes 1 core —
        # requesting [0,1] on a 1-core SoC can stall hbDNN under load.
        if bpu_cores is None:
            raw = os.environ.get("CUP_BPU_CORES", "").strip()
            if not raw:
                try:
                    n = int(_bpu_core_num())
                except ValueError:
                    n = 1
                bpu_cores = [0] if n <= 1 else [0, 1]
            elif raw in ("-1", "auto"):
                bpu_cores = None
            else:
                try:
                    bpu_cores = [int(x) for x in raw.split(",") if x.strip() != ""]
                except ValueError:
                    bpu_cores = [0]
        if priority is None:
            priority = _env_int("CUP_BPU_PRIORITY", 0)
        try:
            kwargs: dict[str, Any] = {}
            if priority is not None:
                kwargs["priority"] = {self.model_name: int(priority)}
            if bpu_cores is not None:
                kwargs["bpu_cores"] = {self.model_name: list(bpu_cores)}
            if kwargs:
                self.model.set_scheduling_params(**kwargs)
        except Exception:
            pass
        try:
            sp = self.model.sched_params[self.model_name]
            self.bpu_cores = list(getattr(sp, "bpu_cores", []) or [])
        except Exception:
            self.bpu_cores = list(bpu_cores or [-1])
        self.score = score
        self.nms = nms
        self.resize_type = 0
        self.strides = np.array([8, 16, 32], dtype=np.int32)
        self.anchors = np.array(
            [
                [10, 13], [16, 30], [33, 23],
                [30, 61], [62, 45], [59, 119],
                [116, 90], [156, 198], [373, 326],
            ],
            dtype=np.float32,
        ).reshape(3, 3, 2)

    def detect(self, bgr: np.ndarray) -> list[dict[str, Any]]:
        img_h, img_w = bgr.shape[:2]
        resize_img = self._pre.resized_image(
            bgr, self.input_W, self.input_H, self.resize_type
        )
        y, uv = self._pre.bgr_to_nv12_planes(resize_img)
        nv12 = np.concatenate(
            (y.astype(np.uint8).reshape(-1), uv.astype(np.uint8).reshape(-1)), axis=0
        )
        nv12 = nv12.reshape((1, self.input_H * 3 // 2, self.input_W, 1))
        inp = {self.model_name: {self.input_names[0]: nv12}}
        outputs = self.model.run(inp)[self.model_name]
        fp32 = self._post.dequantize_outputs(outputs, self.output_quants)
        pred = self._post.decode_outputs(
            self.output_names, fp32, self.strides, self.anchors, 80
        )
        xyxy_boxes, score, cls = self._post.filter_predictions(pred, self.score)
        if len(score) == 0:
            return []
        keep = self._post.NMS(xyxy_boxes, score, cls, self.nms)
        xyxy = self._post.scale_coords_back(
            xyxy_boxes[keep],
            img_w, img_h, self.input_W, self.input_H, self.resize_type,
        )
        out = []
        for box, c, s in zip(xyxy, cls[keep], score[keep]):
            cid = int(c)
            out.append(
                {
                    "cls": cid,
                    "name": COCO_NAMES[cid] if 0 <= cid < len(COCO_NAMES) else str(cid),
                    "score": float(s),
                    "xyxy": [float(box[0]), float(box[1]), float(box[2]), float(box[3])],
                }
            )
        return out


class _MjpegState:
    def __init__(self) -> None:
        self.lock = threading.Lock()
        self.cond = threading.Condition(self.lock)
        self.jpeg: Optional[bytes] = None
        self.seq = 0
        self.width = 0
        self.height = 0
        self.paused = False
        self.quality = 70
        self.max_fps = 20.0
        self._last_push = 0.0
        self.clients = 0
        self.pushed = 0
        self.title = ""

    def push(self, jpeg: bytes, width: int, height: int, title: str) -> None:
        now = time.monotonic()
        with self.cond:
            if self.paused:
                return
            # Always keep the freshest JPEG for /snapshot.jpg (overlay poll).
            self.jpeg = jpeg
            self.width = width
            self.height = height
            self.title = title
            min_dt = 1.0 / max(1.0, float(self.max_fps))
            # Pace multipart stream clients only — never drop the stored frame.
            if self.seq > 0 and (now - self._last_push) < min_dt:
                return
            self.seq += 1
            self.pushed += 1
            self._last_push = now
            self.cond.notify_all()

    def snapshot(self) -> Optional[bytes]:
        with self.lock:
            return self.jpeg

    def wait_frame(self, last_seq: int, timeout: float = 1.0) -> tuple[int, Optional[bytes]]:
        with self.cond:
            if self.seq == last_seq:
                self.cond.wait(timeout=timeout)
            return self.seq, self.jpeg

    def control(self, **kwargs: Any) -> dict[str, Any]:
        with self.lock:
            if "paused" in kwargs:
                self.paused = bool(kwargs["paused"])
            if "quality" in kwargs:
                q = int(kwargs["quality"])
                self.quality = max(20, min(95, q))
            if "max_fps" in kwargs:
                self.max_fps = max(1.0, min(30.0, float(kwargs["max_fps"])))
            return {
                "paused": self.paused,
                "quality": self.quality,
                "max_fps": self.max_fps,
                "seq": self.seq,
                "pushed": self.pushed,
                "clients": self.clients,
                "width": self.width,
                "height": self.height,
                "title": self.title,
                "has_frame": self.jpeg is not None,
            }


_MJPEG = _MjpegState()

_VIEWER_HTML = r"""<!DOCTYPE html>
<html lang="fr">
<head>
<meta charset="utf-8"/>
<meta name="viewport" content="width=device-width, initial-scale=1"/>
<title>Flux Gemini / YOLO</title>
<style>
  :root { --bg:#0d1117; --panel:#161b22; --line:#30363d; --txt:#e6edf3; --muted:#8b949e; --acc:#3fb950; --warn:#d29922; }
  * { box-sizing: border-box; }
  body { margin:0; background:var(--bg); color:var(--txt); font:14px/1.4 "Segoe UI", system-ui, sans-serif; }
  header { display:flex; align-items:center; justify-content:space-between; gap:12px; padding:10px 14px; border-bottom:1px solid var(--line); background:var(--panel); }
  header h1 { margin:0; font-size:15px; font-weight:600; }
  #meta { color:var(--muted); font-variant-numeric: tabular-nums; }
  .wrap { display:grid; grid-template-columns: 1fr 280px; min-height: calc(100vh - 46px); }
  .stage { display:flex; align-items:center; justify-content:center; padding:12px; background:#000; min-height:360px; }
  canvas, img#native { max-width:100%; max-height: calc(100vh - 70px); background:#000; }
  img#native { display:none; }
  aside { border-left:1px solid var(--line); background:var(--panel); padding:14px; display:flex; flex-direction:column; gap:14px; }
  .grp { display:flex; flex-direction:column; gap:8px; }
  .grp h2 { margin:0; font-size:11px; text-transform:uppercase; letter-spacing:.06em; color:var(--muted); }
  .row { display:flex; gap:8px; flex-wrap:wrap; }
  button, select { background:#21262d; color:var(--txt); border:1px solid var(--line); border-radius:6px; padding:8px 10px; cursor:pointer; }
  button:hover { border-color:#8b949e; }
  button.primary { background:#238636; border-color:#2ea043; }
  button.warn { background:#21262d; border-color:var(--warn); color:#e3b341; }
  label { display:flex; flex-direction:column; gap:4px; color:var(--muted); font-size:12px; flex:1; }
  input[type=range] { width:100%; }
  .val { color:var(--txt); font-variant-numeric: tabular-nums; }
  #log { font-size:12px; color:var(--muted); white-space:pre-wrap; min-height:3em; }
  @media (max-width: 900px) { .wrap { grid-template-columns: 1fr; } aside { border-left:0; border-top:1px solid var(--line); } }
</style>
</head>
<body>
<header>
  <h1>Flux Gemini / YOLO</h1>
  <div id="meta">connexion…</div>
</header>
<div class="wrap">
  <div class="stage">
    <canvas id="cv"></canvas>
    <img id="native" alt="mjpeg"/>
  </div>
  <aside>
    <div class="grp">
      <h2>Lecture</h2>
      <div class="row">
        <button id="btnPlay" class="primary">Pause</button>
        <button id="btnSnap">Snapshot</button>
        <button id="btnFs">Plein écran</button>
      </div>
      <div class="row">
        <button id="btnReconnect" class="warn">Reconnecter</button>
      </div>
    </div>
    <div class="grp">
      <h2>Flux</h2>
      <label>Mode
        <select id="mode">
          <option value="poll" selected>Live poll (fiable)</option>
          <option value="mjpeg">MJPEG natif</option>
        </select>
      </label>
      <label>FPS client <span class="val" id="fpsVal">15</span>
        <input id="fps" type="range" min="1" max="30" value="15"/>
      </label>
      <label>Qualité JPEG <span class="val" id="qVal">70</span>
        <input id="quality" type="range" min="30" max="95" value="70"/>
      </label>
      <label>Échelle
        <select id="scale">
          <option value="fit" selected>Ajuster</option>
          <option value="1">100%</option>
          <option value="0.5">50%</option>
        </select>
      </label>
    </div>
    <div class="grp">
      <h2>État</h2>
      <div id="log"></div>
    </div>
  </aside>
</div>
<script>
(function () {
  const cv = document.getElementById("cv");
  const ctx = cv.getContext("2d");
  const native = document.getElementById("native");
  const meta = document.getElementById("meta");
  const log = document.getElementById("log");
  const fpsEl = document.getElementById("fps");
  const qEl = document.getElementById("quality");
  const fpsVal = document.getElementById("fpsVal");
  const qVal = document.getElementById("qVal");
  let playing = true;
  let mode = "poll";
  let timer = null;
  let shown = 0;
  let lastT = performance.now();
  let viewFps = 0;

  function setLog(t) { log.textContent = t; }

  async function api(params) {
    const r = await fetch("/api/control?" + new URLSearchParams(params), { cache: "no-store" });
    return r.json();
  }

  async function pushControls() {
    fpsVal.textContent = fpsEl.value;
    qVal.textContent = qEl.value;
    try {
      const st = await api({ max_fps: fpsEl.value, quality: qEl.value, paused: playing ? "0" : "1" });
      setLog("seq=" + st.seq + "  " + (st.width||"?") + "x" + (st.height||"?") + "\n" + (st.title || "") + (st.paused ? "\n⏸ pause serveur" : ""));
    } catch (e) { setLog("control: " + e); }
  }

  function applyScale() {
    const s = document.getElementById("scale").value;
    if (s === "fit") {
      cv.style.width = "100%"; cv.style.height = "auto";
      native.style.width = "100%"; native.style.height = "auto";
    } else {
      const f = parseFloat(s);
      cv.style.width = Math.round(cv.width * f) + "px";
      cv.style.height = "auto";
      native.style.width = Math.round((native.naturalWidth || cv.width) * f) + "px";
      native.style.height = "auto";
    }
  }

  async function pullFrame() {
    if (!playing || mode !== "poll") return;
    try {
      const r = await fetch("/snapshot.jpg?ts=" + Date.now(), { cache: "no-store" });
      if (!r.ok) { meta.textContent = "pas de frame (" + r.status + ")"; return; }
      const blob = await r.blob();
      const bmp = await createImageBitmap(blob);
      if (cv.width !== bmp.width || cv.height !== bmp.height) {
        cv.width = bmp.width; cv.height = bmp.height; applyScale();
      }
      ctx.drawImage(bmp, 0, 0);
      bmp.close();
      shown++;
      const now = performance.now();
      if (now - lastT >= 1000) {
        viewFps = shown * 1000 / (now - lastT);
        shown = 0; lastT = now;
        meta.textContent = viewFps.toFixed(1) + " fps  ·  " + cv.width + "x" + cv.height;
      }
    } catch (e) {
      meta.textContent = "erreur frame";
    }
  }

  function startPoll() {
    stopAll();
    mode = "poll";
    cv.style.display = "block";
    native.style.display = "none";
    native.removeAttribute("src");
    const ms = Math.max(33, Math.round(1000 / Math.max(1, parseInt(fpsEl.value, 10) || 15)));
    timer = setInterval(pullFrame, ms);
    pullFrame();
  }

  function startMjpeg() {
    stopAll();
    mode = "mjpeg";
    cv.style.display = "none";
    native.style.display = "block";
    native.src = "/stream.mjpg?ts=" + Date.now();
    meta.textContent = "MJPEG natif…";
  }

  function stopAll() {
    if (timer) { clearInterval(timer); timer = null; }
  }

  document.getElementById("btnPlay").onclick = async function () {
    playing = !playing;
    this.textContent = playing ? "Pause" : "Play";
    this.classList.toggle("primary", playing);
    await pushControls();
    if (playing && mode === "poll") startPoll();
    if (!playing) stopAll();
  };
  document.getElementById("btnSnap").onclick = function () {
    const a = document.createElement("a");
    a.href = "/snapshot.jpg?ts=" + Date.now();
    a.download = "gemini_" + Date.now() + ".jpg";
    a.click();
  };
  document.getElementById("btnFs").onclick = function () {
    const el = document.querySelector(".stage");
    if (!document.fullscreenElement) el.requestFullscreen();
    else document.exitFullscreen();
  };
  document.getElementById("btnReconnect").onclick = async function () {
    await pushControls();
    if (mode === "poll") startPoll(); else startMjpeg();
  };
  document.getElementById("mode").onchange = function () {
    if (this.value === "mjpeg") startMjpeg(); else startPoll();
  };
  fpsEl.oninput = function () { fpsVal.textContent = this.value; };
  fpsEl.onchange = async function () { await pushControls(); if (playing && mode === "poll") startPoll(); };
  qEl.oninput = function () { qVal.textContent = this.value; };
  qEl.onchange = pushControls;
  document.getElementById("scale").onchange = applyScale;

  pushControls().then(startPoll);
  setInterval(pushControls, 2000);
})();
</script>
</body>
</html>
"""


class _MjpegHandler(BaseHTTPRequestHandler):
    def log_message(self, fmt: str, *args: Any) -> None:
        return

    def _cors(self) -> None:
        # Face UI is on :8000 — allow overlay to pull YOLO frames from :8012.
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "*")

    def _send_bytes(self, body: bytes, content_type: str, cache: bool = False) -> None:
        self.send_response(200)
        self._cors()
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        if not cache:
            self.send_header("Cache-Control", "no-store, no-cache, must-revalidate")
            self.send_header("Pragma", "no-cache")
        self.end_headers()
        self.wfile.write(body)

    def do_OPTIONS(self) -> None:  # noqa: N802
        self.send_response(204)
        self._cors()
        self.end_headers()

    def do_GET(self) -> None:  # noqa: N802
        raw = self.path
        path = raw.split("?", 1)[0]
        qs = ""
        if "?" in raw:
            qs = raw.split("?", 1)[1]

        if path in ("/", "/index.html"):
            body = _VIEWER_HTML.encode("utf-8")
            self._send_bytes(body, "text/html; charset=utf-8")
            return

        if path == "/api/control":
            params = {}
            for part in qs.split("&"):
                if not part or "=" not in part:
                    continue
                k, v = part.split("=", 1)
                params[k] = v
            kwargs: dict[str, Any] = {}
            if "paused" in params:
                kwargs["paused"] = params["paused"] in ("1", "true", "True", "yes")
            if "quality" in params:
                try:
                    kwargs["quality"] = int(params["quality"])
                except ValueError:
                    pass
            if "max_fps" in params:
                try:
                    kwargs["max_fps"] = float(params["max_fps"])
                except ValueError:
                    pass
            st = _MJPEG.control(**kwargs) if kwargs else _MJPEG.control()
            body = json.dumps(st).encode("utf-8")
            self._send_bytes(body, "application/json")
            return

        if path == "/api/status":
            try:
                with open("/tmp/cup_seek_status.json", encoding="utf-8") as f:
                    body = f.read().encode("utf-8")
            except OSError:
                body = b"{}"
            self._send_bytes(body, "application/json")
            return

        if path == "/snapshot.jpg":
            frame = _MJPEG.snapshot()
            if not frame:
                self.send_error(503, "No frame yet")
                return
            self._send_bytes(frame, "image/jpeg")
            return

        if path != "/stream.mjpg":
            self.send_error(404)
            return

        self.send_response(200)
        self._cors()
        self.send_header("Age", "0")
        self.send_header("Cache-Control", "no-store, no-cache, must-revalidate")
        self.send_header("Pragma", "no-cache")
        self.send_header("X-Accel-Buffering", "no")
        self.send_header(
            "Content-Type", "multipart/x-mixed-replace; boundary=frame"
        )
        self.end_headers()
        with _MJPEG.lock:
            _MJPEG.clients += 1
        last_seq = -1
        try:
            while True:
                seq, frame = _MJPEG.wait_frame(last_seq, timeout=1.0)
                if frame is None or seq == last_seq:
                    # keepalive comment-ish boundary so proxies don't idle-out
                    try:
                        self.wfile.write(b"--frame\r\nContent-Type: text/plain\r\nContent-Length: 0\r\n\r\n\r\n")
                        self.wfile.flush()
                    except (BrokenPipeError, ConnectionResetError, OSError):
                        return
                    continue
                last_seq = seq
                try:
                    self.wfile.write(b"--frame\r\n")
                    self.wfile.write(b"Content-Type: image/jpeg\r\n")
                    self.wfile.write(
                        f"Content-Length: {len(frame)}\r\n\r\n".encode("ascii")
                    )
                    self.wfile.write(frame)
                    self.wfile.write(b"\r\n")
                    self.wfile.flush()
                except (BrokenPipeError, ConnectionResetError, OSError):
                    return
        finally:
            with _MJPEG.lock:
                _MJPEG.clients = max(0, _MJPEG.clients - 1)


def _start_mjpeg(port: int) -> Optional[ThreadingHTTPServer]:
    if port <= 0:
        return None
    try:
        httpd = ThreadingHTTPServer(("0.0.0.0", port), _MjpegHandler)
        httpd.daemon_threads = True
    except OSError as e:
        print(f"mjpeg bind :{port} failed: {e}", flush=True)
        return None

    def _run() -> None:
        httpd.serve_forever(poll_interval=0.2)

    threading.Thread(target=_run, daemon=True).start()
    print(f"YOLO MJPEG http://0.0.0.0:{port}/  (stream+controls)", flush=True)
    return httpd


class CupStereoDistance(Node):
    def __init__(self) -> None:
        super().__init__("cup_stereo_distance")
        self.status_path = os.environ.get(
            "CUP_STATUS_JSON", "/tmp/cup_seek_status.json"
        )
        self.active_flag = os.environ.get(
            "CUP_SEEK_ACTIVE_FLAG", "/tmp/cup_seek_active.flag"
        )
        self.mouth_flag = os.environ.get(
            "MOUTH_FLAG_PATH", "/tmp/mouth_open_alert.flag"
        )
        self.pipeline_script = os.environ.get(
            "CUP_STEREO_SCRIPT",
            os.path.expanduser("~/start_gemini_cup_pipeline.sh"),
        )
        # Free BPU for cup YOLO: pause mono2d + face landmarks while seeking.
        self.freeze_face = _env_bool("CUP_FREEZE_FACE", True)
        self.model_path = os.environ.get(
            "CUP_YOLO_MODEL",
            "/opt/hobot/model/x5/basic/yolov5s_v7_640x640_nv12.bin",
        )
        if not os.path.isfile(self.model_path):
            alt = "/opt/hobot/model/x5/basic/yolov5s_672x672_nv12.bin"
            if os.path.isfile(alt):
                self.model_path = alt

        # Goblets often classify as bottle / wine glass on yolov5s COCO.
        self.want_names = {
            n.strip().lower()
            for n in os.environ.get(
                "CUP_CLASS_NAMES", "cup,bottle,wine glass,bowl"
            ).split(",")
            if n.strip()
        }
        self.want_cls_ids = {
            i
            for i, name in enumerate(COCO_NAMES)
            if name.lower() in self.want_names
        }
        # Low default score so goblets are easier to lock (override via CUP_SCORE_TH).
        self.score_th = _env_float("CUP_SCORE_TH", 0.18)
        self.nms_th = _env_float("CUP_NMS_TH", 0.50)
        self.infer_every = max(1, _env_int("CUP_INFER_EVERY", 1))
        self.cup_confirm_n = max(1, _env_int("CUP_CONFIRM_N", 1))
        self.auto_start_stereo = _env_bool("CUP_AUTO_START_STEREO", True)
        # USB Gemini: start early so :8012 always has a live preview (CSI may be down).
        self.start_gemini_at_boot = _env_bool("CUP_START_GEMINI_AT_BOOT", True)
        # Scenario: mouth-open → YOLO cup → Gemini depth. Keep gate ON by default.
        self.require_mouth = _env_bool("CUP_REQUIRE_MOUTH", True)
        self.stereo_wait_s = _env_float("CUP_STEREO_WAIT_S", 25.0)
        self.allow_demo = _env_bool("CUP_ALLOW_DEMO_FALLBACK", False)
        self.force_demo = _env_bool("CUP_FORCE_DEMO", False)
        self.demo_z_m = _env_float("CUP_DEMO_Z_M", 0.85)
        self.mjpeg_port = _env_int("CUP_MJPEG_PORT", 8012)
        self.mjpeg_quality = _env_int("CUP_MJPEG_QUALITY", 70)
        _MJPEG.quality = self.mjpeg_quality
        _MJPEG.max_fps = _env_float("CUP_MJPEG_MAX_FPS", 20.0)

        self.fx = _env_float("CUP_STEREO_FX", 450.0)
        self.fy = _env_float("CUP_STEREO_FY", 450.0)
        self.cx = _env_float("CUP_STEREO_CX", 320.0)
        self.cy = _env_float("CUP_STEREO_CY", 176.0)
        self.baseline_m = _env_float("CUP_STEREO_BASELINE_M", 0.08)

        self._lock = threading.Lock()
        self._phase = PHASE_IDLE
        self._phase_t0 = time.monotonic()
        self._seek_since: Optional[float] = None
        self._stereo_since: Optional[float] = None
        self._mono_bgr: Optional[np.ndarray] = None
        self._left_bgr: Optional[np.ndarray] = None
        self._depth_msg: Optional[Image] = None
        # Face offer: landmarks / mono2d ROI + Gemini depth → cam-frame XYZ.
        self._face_uv: Optional[tuple[float, float]] = None
        self._face_uv_ts = 0.0
        self._face_lm_wh: Optional[tuple[int, int]] = None
        self._face_xyz: Optional[tuple[float, float, float]] = None
        self._face_offer_active = False
        self._face_offer_detecting = False
        self._face_sample_log_t = 0.0
        self._face_lm_fresh_s = _env_float("AIRBOT_FACE_OFFER_LM_FRESH_S", 1.2)
        # Mouth-open stereo snapshot for post-grasp offer (no live re-detect).
        self._stored_face_pose: Optional[dict[str, Any]] = None
        self._face_pose_path = os.environ.get(
            "MOUTH_FACE_POSE_PATH", "/tmp/mouth_face_pose.json"
        )
        self._face_pose_stale_s = _env_float("AIRBOT_FACE_OFFER_STALE_S", 120.0)
        self._face_pose_snap_fresh_s = _env_float(
            "AIRBOT_FACE_POSE_SNAP_FRESH_S", 2.5
        )
        self._frame_i = 0
        self._cup_hits = 0
        self._yolo: Optional[YoloRunner] = None
        self._yolo_lock = threading.Lock()
        self._yolo_loading = False
        self._pipeline_proc: Optional[subprocess.Popen] = None
        self._last_dets: list[dict[str, Any]] = []
        self._last_cup: Optional[dict[str, Any]] = None
        self._last_distance: dict[str, Any] = {}
        self._demo_done = False
        self._last_left_t = 0.0
        self._last_seek_log = 0.0
        self._flux_kill_reason: Optional[str] = None
        self._httpd = _start_mjpeg(self.mjpeg_port)
        # Decode Orbbec color at most this rate (idle MJPEG was eating the CPU).
        # 4Hz is enough for IDLE preview; raise via CUP_LEFT_MAX_HZ when seeking.
        self._left_max_hz = _env_float("CUP_LEFT_MAX_HZ", 4.0)
        self.flux_trace = os.environ.get(
            "MOUTH_FLUX_TRACE", "/tmp/yolo_flux_trace.log"
        )
        # Long YOLO.detect must NOT block camera callbacks (default exclusive group
        # otherwise freezes _left_bgr on the first frame → display stuck).
        self._cg_sensor = MutuallyExclusiveCallbackGroup()
        self._cg_logic = MutuallyExclusiveCallbackGroup()
        self._infer_busy = False
        self._infer_busy_since: Optional[float] = None

        topic_alert = os.environ.get("MOUTH_TOPIC_ALERT", "/mouth_open_alert")
        topic_mono = os.environ.get("CUP_YOLO_IMAGE_TOPIC", "/image")
        # Orbbec Gemini 335 defaults (color + depth HW-aligned).
        topic_left = os.environ.get(
            "CUP_LEFT_IMAGE_TOPIC", "/camera/color/image_raw"
        )
        topic_depth = os.environ.get(
            "CUP_DEPTH_TOPIC", "/camera/depth/image_raw"
        )
        topic_info = os.environ.get(
            "CUP_DEPTH_INFO_TOPIC", "/camera/color/camera_info"
        )
        self.mono_compressed = _env_bool("CUP_YOLO_IMAGE_COMPRESSED", True)
        self.color_compressed = _env_bool("CUP_COLOR_COMPRESSED", False)

        self.pub_dist = self.create_publisher(Float32, "/cup_distance_m", 10)
        self.pub_state = self.create_publisher(String, "/cup_seek_state", 10)
        self.pub_xyz = self.create_publisher(String, "/cup_relative_xyz", 10)

        self.create_subscription(
            Bool, topic_alert, self._on_alert, 10, callback_group=self._cg_logic
        )
        if self.mono_compressed:
            self.create_subscription(
                CompressedImage,
                topic_mono,
                self._on_mono_compressed,
                10,
                callback_group=self._cg_sensor,
            )
        else:
            self.create_subscription(
                Image,
                topic_mono,
                self._on_mono_raw,
                10,
                callback_group=self._cg_sensor,
            )
        if self.color_compressed:
            self.create_subscription(
                CompressedImage,
                topic_left,
                self._on_left_compressed,
                10,
                callback_group=self._cg_sensor,
            )
        else:
            self.create_subscription(
                Image,
                topic_left,
                self._on_left,
                10,
                callback_group=self._cg_sensor,
            )
        self.create_subscription(
            Image, topic_depth, self._on_depth, 10, callback_group=self._cg_sensor
        )
        self.create_subscription(
            CameraInfo, topic_info, self._on_info, 10, callback_group=self._cg_sensor
        )
        # Face landmarks / mono2d ROI for post-grasp OFFER_TO_FACE (~10 cm).
        if PerceptionTargets is not None:
            topic_lm = os.environ.get(
                "MOUTH_TOPIC_IN", "/hobot_face_landmarks_detection"
            )
            topic_mono2d = os.environ.get(
                "FACE_MONO2D_TOPIC", "/hobot_mono2d_body_detection"
            )
            self.create_subscription(
                PerceptionTargets,
                topic_lm,
                self._on_face_landmarks,
                10,
                callback_group=self._cg_sensor,
            )
            self.create_subscription(
                PerceptionTargets,
                topic_mono2d,
                self._on_face_mono2d,
                10,
                callback_group=self._cg_sensor,
            )
            self._log(
                f"face offer subs: landmarks={topic_lm} mono2d={topic_mono2d}"
            )
        else:
            self._log("face offer: ai_msgs.PerceptionTargets missing — offer disabled")
        # Fast flag poll so mouth→YOLO does not wait up to 0.5s on the file path.
        self.create_timer(
            0.1, self._tick_watch_flag, callback_group=self._cg_logic
        )
        self.create_timer(0.12, self._tick_infer, callback_group=self._cg_logic)
        # Keep YOLO bin warm across cycles (reload was the main post-alert delay).
        self.keep_yolo_warm = _env_bool("CUP_KEEP_YOLO_WARM", True)
        self.preload_yolo = _env_bool(
            "CUP_PRELOAD_YOLO", self.keep_yolo_warm or (not self.require_mouth)
        )
        # Gemini preview at boot (USB) — does not steal CSI / Face.
        if self.start_gemini_at_boot and self.auto_start_stereo:
            threading.Thread(target=self._ensure_stereo, daemon=True).start()
        if self.preload_yolo:
            self._log(
                "preload YOLO warm "
                f"(keep={int(self.keep_yolo_warm)} require_mouth={int(self.require_mouth)})"
            )
            threading.Thread(
                target=self._ensure_yolo, daemon=True, name="yolo-preload"
            ).start()
        elif not self.require_mouth:
            self._log("CUP_REQUIRE_MOUTH=0 → YOLO+Gemini depth sans alerte bouche")
            threading.Thread(target=self._ensure_yolo, daemon=True).start()

        # Long seek: user must place the cup; do not kill YOLO after a few seconds.
        self.seek_timeout_s = _env_float("CUP_SEEK_TIMEOUT_S", 180.0)
        # After cup lock: stay in YOLO+depth while the target is visible.
        # CUP_FOUND_HOLD_S = grace (s) without cup before aborting to mouth/idle.
        # During approach/center we do NOT abort on brief YOLO miss — only long
        # approach_timeout / Relancer / ESTOP (reacquire instead of mouth-wait).
        # CUP_FOUND_MAX_S  = hard wall-clock cap (0 = unlimited).
        self.found_hold_s = _env_float("CUP_FOUND_HOLD_S", 90.0)
        self.found_max_s = _env_float("CUP_FOUND_MAX_S", 0.0)
        self._found_since: Optional[float] = None
        self._cup_lost_since: Optional[float] = None
        # One cup cycle per mouth-open rising edge (no re-trigger while alert latched).
        self._alert_armed = True
        self._last_flag_ignore_log = 0.0
        # After idle, ignore stale mouth flag briefly (mouth clears it async).
        self._idle_cooldown_until = 0.0
        # Post-alert latency: alert → YOLO ready / armed / first infer / first jog.
        self._latency_t0: Optional[float] = None
        self._latency_logged_ready = False
        self._latency_logged_infer = False
        self._latency_logged_armed = False
        self._latency_logged_jog = False

        # AIRBOT P7 eye-in-hand approach + grasp (optional; DRY_RUN by default).
        self.arm_enable = _env_bool("AIRBOT_ENABLE", True)
        self.arm_auto_approach = _env_bool("AIRBOT_AUTO_APPROACH", True)
        # 2D bbox→servo even before depth; FOLLOW_ONLY skips grasp.
        self.arm_follow_2d = _env_bool("AIRBOT_FOLLOW_2D", True)
        self.arm_follow_only = _env_bool("AIRBOT_FOLLOW_ONLY", False)
        self.grasp_z_m = _env_float("AIRBOT_GRASP_Z_M", 0.25)
        # Stereo range band (~±8 cm). ±5 left CENTER stuck; ±14 grabbed too early.
        self.grasp_z_tol = _env_float("AIRBOT_GRASP_Z_TOL_M", 0.08)
        self.grasp_xy_tol = _env_float("AIRBOT_GRASP_XY_TOL_M", 0.04)
        # Camera-frame |Y| (optical down) — cup height vs gripper axis.
        # ±0.04/±0.06 blocked live bottles at y≈0.06–0.08 m.
        self.grasp_height_tol = _env_float("AIRBOT_GRASP_HEIGHT_TOL_M", 0.10)
        # Image vertical error (normalized half-height) for height gate.
        self.grasp_v_tol = _env_float("AIRBOT_GRASP_V_TOL", 0.18)
        # Approach/center wall-clock — independent of YOLO seek_timeout.
        # Raised so far starts can keep converging past ~80–90 s.
        self.approach_timeout_s = _env_float("AIRBOT_APPROACH_TIMEOUT_S", 150.0)
        self.center_timeout_s = _env_float(
            "AIRBOT_CENTER_TIMEOUT_S", self.approach_timeout_s
        )
        # If >0, after N s in CENTER try PRISE when stereo Z/height gate passes
        # AND image is already decently centered (never force a poorly aligned grab).
        self.center_good_enough_s = _env_float("AIRBOT_CENTER_GOOD_ENOUGH_S", 8.0)
        # Max |err_u|/|err_v| (half-image) allowed for good_enough forced PRISE.
        self.center_good_enough_max_frac = _env_float(
            "AIRBOT_CENTER_GOOD_ENOUGH_MAX_FRAC", 0.28
        )
        self.estop_flag = os.environ.get("AIRBOT_ESTOP_FLAG", "/tmp/airbot_estop.flag")
        self._arm = None
        self._servo = None
        self._grasp_seq = None
        self._grasp_started = False
        self._approach_since: Optional[float] = None
        self._center_since: Optional[float] = None
        self._center_timeout_recovered = False
        self._arm_lock = threading.Lock()
        self._competitors_cleared = False
        self._prime_arm_started = False
        self._last_arm_try_ts = 0.0
        # FOV lock: stop jogs when YOLO loses the bottle; abort grasp mid-push.
        self.lost_hold_frames = max(
            1, int(_env_float("AIRBOT_LOST_HOLD_FRAMES", 3))
        )
        self.lost_reverse_frames = max(
            self.lost_hold_frames,
            int(_env_float("AIRBOT_LOST_REVERSE_FRAMES", 6)),
        )
        self._miss_frames = 0
        self._lost_reversed = False
        self._grasp_visual_lost = False
        self._grasp_need_visual = False
        self._last_cup_seen_mono: Optional[float] = None

        idle_msg = (
            MSG_IDLE_MOUTH
            if not self.arm_follow_only
            else f"{MSG_IDLE_MOUTH} → YOLO suivi (sans prise)"
        )
        self._write_status(
            phase=PHASE_IDLE,
            message=idle_msg,
            cup_found=False,
        )
        self._set_active_flag(False)
        self.get_logger().info(
            f"cup_stereo_distance ready | sequential mouth→YOLO→depth→grasp | "
            f"score_th={self.score_th} confirm={self.cup_confirm_n} "
            f"classes={sorted(self.want_names)} seek_timeout={self.seek_timeout_s:.0f}s "
            f"infer_every={self.infer_every} freeze_face={self.freeze_face} "
            f"keep_yolo_warm={self.keep_yolo_warm} preload_yolo={self.preload_yolo} "
            f"mono={topic_mono} color={topic_left} depth={topic_depth} "
            f"pipeline={self.pipeline_script} mjpeg=:{self.mjpeg_port} "
            f"arm_enable={self.arm_enable} follow_only={self.arm_follow_only} "
            f"grasp_z={self.grasp_z_m:.2f}m tol=±{self.grasp_z_tol:.2f}m "
            f"height_tol=±{self.grasp_height_tol:.2f}m v_tol={self.grasp_v_tol:.2f} "
            f"good_enough={self.center_good_enough_s:.1f}s "
            f"ge_max_frac={self.center_good_enough_max_frac:.2f} "
            f"approach_timeout={self.approach_timeout_s:.0f}s "
            f"center_timeout={self.center_timeout_s:.0f}s"
        )

    def _log(self, msg: str) -> None:
        self.get_logger().info(msg)

    def _latency_ms(self) -> Optional[float]:
        if self._latency_t0 is None:
            return None
        return (time.monotonic() - self._latency_t0) * 1000.0

    def _log_latency(self, mark: str) -> None:
        ms = self._latency_ms()
        if ms is None:
            return
        self._log(f"LATENCY alert→{mark}={ms:.0f}ms ({ms/1000.0:.2f}s)")
        self._trace_flux("LATENCY", mark=mark, ms=round(ms, 1), s=round(ms / 1000.0, 3))

    def _log_phase_latency(self, phase_from: str, phase_to: str) -> None:
        """Wall-clock spent in phase_from before entering phase_to."""
        now = time.monotonic()
        t0 = getattr(self, "_phase_t0", None)
        dur_ms = (now - t0) * 1000.0 if t0 is not None else 0.0
        self._phase_t0 = now
        self._log(
            f"PHASE_LATENCY {phase_from}→{phase_to} duration_ms={dur_ms:.0f} "
            f"({dur_ms/1000.0:.2f}s)"
        )
        self._trace_flux(
            "PHASE_LATENCY",
            phase_from=phase_from,
            phase_to=phase_to,
            duration_ms=round(dur_ms, 1),
            duration_s=round(dur_ms / 1000.0, 3),
        )

    def _mark_cup_seen(self) -> None:
        self._miss_frames = 0
        self._lost_reversed = False
        self._last_cup_seen_mono = time.monotonic()
        with self._lock:
            self._cup_lost_since = None

    def _on_cup_lost_servo(self, phase: str, tag: str) -> None:
        """Hold (no blind jog); after N misses optionally reverse last Z step."""
        self._miss_frames += 1
        with self._lock:
            if self._cup_lost_since is None:
                self._cup_lost_since = time.monotonic()
        if self._servo is None or self._arm is None or self._arm_estopped():
            self._write_status(
                phase=phase,
                message=f"{tag} — cible perdue, HOLD",
                cup_found=False,
            )
            return
        # Immediate hold: never keep jogging with stale XYZ.
        if (
            self._miss_frames >= self.lost_reverse_frames
            and not self._lost_reversed
            and phase == PHASE_APPROACH
        ):
            st = self._servo.reverse_last_z(0.8)
            self._lost_reversed = True
            self._write_status(
                phase=phase,
                message=f"{tag} — {st.message}",
                cup_found=False,
            )
            self._log(f"lost-target reverse: {st.message}")
        else:
            st = self._servo.hold(
                f"{tag} — HOLD (perdu {self._miss_frames} frames, "
                f"pas de jog aveugle)"
            )
            self._write_status(
                phase=phase,
                message=st.message,
                cup_found=False,
            )

    def _servo_once(
        self,
        x_m: float,
        y_m: float,
        z_m: float,
        u: Optional[float] = None,
        v: Optional[float] = None,
        iw: Optional[float] = None,
        ih: Optional[float] = None,
    ) -> None:
        """APPROACH_TO_25CM: coupled 2D+depth until Z≈25 cm, then CENTER."""
        if self._arm_estopped():
            return
        if not self._ensure_armed_for_jog() or self._servo is None or self._arm is None:
            return
        with self._lock:
            if self._phase not in (PHASE_APPROACH,):
                return
        from airbot.visual_servo import ServoTarget

        self._mark_cup_seen()
        st = self._servo.step(
            ServoTarget(x_m=x_m, y_m=y_m, z_m=z_m),
            u=u,
            v=v,
            iw=iw,
            ih=ih,
        )
        if not self._latency_logged_jog:
            self._latency_logged_jog = True
            self._log_latency("first_jog")
            ms = self._latency_ms()
            if ms is not None:
                self._log(f"LATENCY alert→first_jog={ms/1000.0:.2f}s (target <3s)")
        self._write_status(
            phase=PHASE_APPROACH,
            message=st.message,
            cup_found=True,
            distance_m=round(z_m, 3),
            distance_cm=round(z_m * 100.0, 1),
            x_m=round(x_m, 3),
            y_m=round(y_m, 3),
            z_m=round(z_m, 3),
        )
        if st.ready and not self.arm_follow_only:
            self._enter_center()

    def _servo_2d_once(self, cup: dict[str, Any], iw: int, ih: int) -> None:
        """2D visual follow / CENTER_IN_IMAGE from bbox center (no Z approach)."""
        if not self.arm_follow_2d:
            return
        if self._arm_estopped():
            return
        with self._lock:
            ph = self._phase
            if ph not in (
                PHASE_YOLO,
                PHASE_STEREO,
                PHASE_FOUND,
                PHASE_APPROACH,
                PHASE_CENTER,
            ):
                return
            # Without depth we may still 2D-follow during approach, but grasp
            # centering only runs in PHASE_CENTER (after Z≈25 cm from stereo).
            entered_approach = False
            prev_ph = ph
            if ph in (PHASE_YOLO, PHASE_STEREO, PHASE_FOUND):
                self._phase = PHASE_APPROACH
                if self._approach_since is None:
                    self._approach_since = time.monotonic()
                ph = PHASE_APPROACH
                entered_approach = True
        if entered_approach:
            self._log_phase_latency(prev_ph, PHASE_APPROACH)
        if not self._ensure_armed_for_jog() or self._servo is None or self._arm is None:
            return
        x0, y0, x1, y1 = cup["xyxy"]
        uc = 0.5 * (x0 + x1)
        vc = 0.5 * (y0 + y1)
        self._mark_cup_seen()
        report_ready = ph == PHASE_CENTER and not self.arm_follow_only
        # Good-enough wall: only after min time AND image already decently
        # centered AND stereo Z/height gate passes (never force a crooked grab).
        if report_ready and self.center_good_enough_s > 0.0:
            with self._lock:
                t_c = self._center_since
            if t_c is not None and (time.monotonic() - t_c) >= self.center_good_enough_s:
                cx = max(1.0, float(iw) * 0.5)
                cy = max(1.0, float(ih) * 0.5)
                err_u_ge = (float(uc) - cx) / cx
                err_v_ge = (float(vc) - cy) / cy
                max_uv_ge = max(abs(err_u_ge), abs(err_v_ge))
                if max_uv_ge > self.center_good_enough_max_frac:
                    self._log(
                        f"CENTER_GOOD_ENOUGH deferred after "
                        f"{self.center_good_enough_s:.1f}s — still off-center "
                        f"max_uv={max_uv_ge:.2f}>{self.center_good_enough_max_frac:.2f} "
                        f"(keep aligning)"
                    )
                else:
                    ok, why = self._stereo_grasp_gate(
                        u=uc, v=vc, iw=float(iw), ih=float(ih)
                    )
                    if ok:
                        self._log(
                            f"CENTER_GOOD_ENOUGH after {self.center_good_enough_s:.1f}s "
                            f"max_uv={max_uv_ge:.2f} → PRISE ({why})"
                        )
                        self._enter_grasp()
                        return
                    self._log(
                        f"CENTER_GOOD_ENOUGH blocked after "
                        f"{self.center_good_enough_s:.1f}s — {why}"
                    )
                    if "Z_out" in why:
                        self._reenter_approach_for_z(why)
                        return
        st = self._servo.step_image(
            uc, vc, float(iw), float(ih), report_ready=report_ready
        )
        if not self._latency_logged_jog:
            self._latency_logged_jog = True
            self._log_latency("first_jog")
            ms = self._latency_ms()
            if ms is not None:
                self._log(f"LATENCY alert→first_jog={ms/1000.0:.2f}s (target <3s)")
        self._write_status(
            phase=ph,
            message=(
                st.message
                if ph != PHASE_CENTER
                else f"CENTRAGE image — {st.message}"
            ),
            cup_found=True,
            cup_name=cup.get("name"),
            cup_score=None if cup.get("score") is None else round(float(cup["score"]), 3),
            bbox=[round(x0, 1), round(y0, 1), round(x1, 1), round(y1, 1)],
            img_w=iw,
            img_h=ih,
        )
        if st.ready and report_ready:
            ok, why = self._stereo_grasp_gate(u=uc, v=vc, iw=float(iw), ih=float(ih))
            if ok:
                self._enter_grasp()
            else:
                self._log(f"CENTER_READY blocked — {why}")
                if "Z_out" in why:
                    self._reenter_approach_for_z(why)

    @staticmethod
    def _post_json(url: str, body: Optional[dict] = None, timeout_s: float = 0.5) -> bool:
        """Best-effort POST (used to ask competitors to drop the arm lease)."""
        try:
            import urllib.request

            data = json.dumps(body if body is not None else {}).encode("utf-8")
            req = urllib.request.Request(
                url, data=data, method="POST", headers={"Content-Type": "application/json"}
            )
            with urllib.request.urlopen(req, timeout=timeout_s) as resp:
                return 200 <= int(getattr(resp, "status", 200)) < 300
        except Exception:
            return False

    def _yield_arm_competitors(self) -> None:
        """Ask live HTTP clients to release the gRPC lease before we SIGKILL."""
        # Manual UI — critical: SIGKILL alone left the lease stuck ~1–2 min.
        if self._post_json("http://127.0.0.1:8014/api/yield", {}, 0.5):
            self._log("arm lease: POST :8014/api/yield OK")
        else:
            self._log("arm lease: POST :8014/api/yield skipped/fail (will kill)")
        # Teleop holds lease when armed — disarm before kill.
        if self._post_json(
            "http://127.0.0.1:8015/api/arm", {"armed": False}, 0.4
        ):
            self._log("arm lease: POST :8015/api/arm armed=false OK")

    def _release_arm_competitors(self) -> None:
        """Stop mouth-tube / teleop / manual UI so cup grab owns the AIRBOT lease.

        Manual UI (:8014) holds the gRPC controller; preempt is denied for
        default clients, so we must stop it. Restarted on return to idle.
        Does NOT touch the ESTOP flag (that would abort our own grasp).

        Always POST /api/yield first so the lease is released cleanly —
        SIGKILL alone left AcquireControl stuck for ~1–2 minutes.
        """
        if self._competitors_cleared:
            return
        self._competitors_cleared = True
        self._yield_arm_competitors()
        # Prefer pidfile kills so we don't match our own SSH/shell cmdline.
        for pidfile in (
            "/tmp/airbot_manual_ui.pid",
            "/tmp/mouth_approach_ptp.pid",
            "/tmp/ee_teleop.pid",
        ):
            try:
                if os.path.isfile(pidfile):
                    pid = int(open(pidfile, encoding="utf-8").read().strip())
                    os.kill(pid, 9)
                    os.remove(pidfile)
            except (OSError, ValueError):
                pass
        for needle in (
            "airbot_manual_ui.py",
            "mouth_approach_ptp.py",
            "ee_teleop_bridge.py",
        ):
            try:
                subprocess.run(
                    ["pkill", "-9", "-f", needle],
                    check=False,
                    timeout=2,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                )
            except Exception:
                pass
        try:
            subprocess.run(
                ["fuser", "-k", "8014/tcp"],
                check=False,
                timeout=2,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
        except Exception:
            pass
        for path in (
            "/tmp/mouth_approach_ptp.pid",
            "/tmp/airbot_manual_ui.active",
            "/tmp/airbot_manual_ui.pid",
        ):
            try:
                if os.path.isfile(path):
                    os.remove(path)
            except OSError:
                pass
        # Brief pause so P7 drops the yielded client's lease (was 0.8s / 0.15s).
        time.sleep(0.05)
        self._log("arm lease: stopped manual_ui/mouth_tube/teleop (will restore UI on idle)")

    def _prime_arm_async(self) -> None:
        """Background: yield competitors + arm() ASAP after mouth alert (~1s).

        Must NOT wait for YOLO / FOV / home — first jog latency is dominated by
        a stuck lease if we only arm later in the approach phase.
        """
        if not self.arm_enable:
            return
        if self._prime_arm_started:
            return
        self._prime_arm_started = True

        def _run() -> None:
            try:
                self._log("LATENCY prime_arm: start (yield+connect+arm)")
                self._release_arm_competitors()
                if not self._ensure_arm() or self._arm is None:
                    self._log("LATENCY prime_arm: ensure_arm failed")
                    return
                if not bool(getattr(self._arm, "_armed", False)):
                    self._arm.arm()
                if not self._latency_logged_armed:
                    self._latency_logged_armed = True
                    self._log_latency("armed")
                self._log("LATENCY prime_arm: armed ok")
                # Arm still at idle pose → enrich stored cam pose into base frame.
                self._enrich_stored_face_pose_base()
            except Exception as exc:
                self.get_logger().warn(f"LATENCY prime_arm failed: {exc}")

        threading.Thread(target=_run, daemon=True, name="prime-arm").start()

    def _ensure_armed_for_jog(self) -> bool:
        """Ensure driver exists + servo armed; retry ~1 Hz until first_jog."""
        if not self._ensure_arm() or self._arm is None:
            return False
        if bool(getattr(self._arm, "_armed", False)):
            if not self._latency_logged_armed:
                self._latency_logged_armed = True
                self._log_latency("armed")
            return True
        now = time.monotonic()
        # Was 1.0s — left approach idle a full second between lease retries.
        if (now - self._last_arm_try_ts) < 0.25:
            return False
        self._last_arm_try_ts = now
        try:
            self._arm.arm()
            if not self._latency_logged_armed:
                self._latency_logged_armed = True
                self._log_latency("armed")
            return True
        except Exception as exc:
            self.get_logger().warn(f"re-arm for jog failed: {exc}")
            # Force another yield+kill cycle — lease may still be stuck.
            self._competitors_cleared = False
            try:
                self._release_arm_competitors()
            except Exception:
                pass
            return False

    def _restore_manual_ui(self) -> None:
        """Bring back :8014 after grab cycle (best-effort)."""
        try:
            if os.path.isfile("/tmp/airbot_manual_ui.pid"):
                pid = int(open("/tmp/airbot_manual_ui.pid", encoding="utf-8").read().strip())
                os.kill(pid, 0)
                return  # already up
        except (OSError, ValueError):
            pass
        script = os.environ.get(
            "AIRBOT_UI_START", "/home/sunrise/start_airbot_manual_ui.sh"
        )
        if not os.path.isfile(script):
            return
        try:
            subprocess.Popen(
                ["bash", script],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
            self._log("restored airbot_manual_ui after grab")
        except Exception as exc:
            self.get_logger().warn(f"manual UI restore failed: {exc}")

    @staticmethod
    def _grab_limits():
        """Play-safe speeds — MUST be ≥ ~0.55 rad/s (SDK floor) or set_arm_speed fails."""
        from airbot.safety import SafetyLimits

        # Logs showed: "Max speed ... no less than 0.5499" when we set 0.12.
        # Modest +~15% over prior Play-safe caps (still well under SDK 1.50).
        return SafetyLimits(
            max_vel=[0.80, 0.80, 0.80, 0.98, 1.15, 1.15, 1.26],
            max_torque=[7.0, 7.0, 6.0, 6.0, 3.0, 3.0, 2.5],
            z_min_m=_env_float("AIRBOT_Z_MIN_M", 0.10),
            soft_margin_rad=0.05,
            cart_max_step_m=_env_float("AIRBOT_CART_MAX_STEP_M", 0.018),
            cart_max_rot_rad=0.06,
            gripper_effort=2.5,
            gripper_speed_mms=_env_float("AIRBOT_GRIPPER_SPEED_MMS", 65.0),
        )

    def _ensure_arm(self) -> bool:
        """Lazy-init AIRBOT driver (dry-run if unreachable)."""
        if not self.arm_enable:
            return False
        if self._arm is not None:
            return True
        with self._arm_lock:
            if self._arm is not None:
                return True
            try:
                from airbot.driver import AirbotArm
                from airbot.grasp_sequence import GraspSequence
                from airbot.visual_servo import EyeInHandServo

                self._release_arm_competitors()
                limits = self._grab_limits()
                force_dry = _env_bool("AIRBOT_DRY_RUN", False)
                base = os.environ.get(
                    "AIRBOT_CLIENT_NAME", f"rdk-x5-cup-grab-{os.getpid()}"
                )
                last_exc: Optional[BaseException] = None
                arm: Any = None
                if force_dry:
                    arm = AirbotArm(
                        dry_run=True, client_name=f"{base}-dry", limits=limits
                    )
                    arm.connect(timeout_s=1.0)
                else:
                    for attempt in range(1, 4):
                        try:
                            # Unique name each try — MultiThreadedExecutor races + SDK lease.
                            arm = AirbotArm(
                                dry_run=False,
                                client_name=f"{base}-a{attempt}-{int(time.time())}",
                                limits=limits,
                            )
                            arm.connect(timeout_s=3.0)
                            last_exc = None
                            break
                        except Exception as exc:
                            last_exc = exc
                            self._log(
                                f"AIRBOT connect try {attempt}/3 failed: {exc}"
                            )
                            time.sleep(0.2)
                    if last_exc is not None or arm is None:
                        self._log(
                            f"AIRBOT unreachable after retries — DRY_RUN ({last_exc})"
                        )
                        arm = AirbotArm(
                            dry_run=True,
                            client_name=f"rdk-cup-dry-{os.getpid()}",
                            limits=limits,
                        )
                        arm.connect()
                self._arm = arm
                self._servo = EyeInHandServo(arm)
                self._grasp_seq = GraspSequence(arm)
                mode = "FOLLOW_ONLY" if self.arm_follow_only else "GRAB"
                cam = getattr(self._servo, "ext", None)
                cam_desc = cam.describe() if cam is not None else "?"
                self._log(
                    f"AIRBOT ready mode={mode} dry_run={arm.dry_run} "
                    f"host={arm.host}:{arm.port} client={arm.client_name} "
                    f"cart_step={arm.limits.cart_max_step_m*1000:.0f}mm "
                    f"max_vel0={arm.limits.max_vel[0]:.2f} cam=[{cam_desc}]"
                )
                return True
            except Exception as exc:
                self.get_logger().error(f"AIRBOT init failed: {exc}")
                self.arm_enable = False
                return False

    def _arm_estopped(self) -> bool:
        return os.path.isfile(self.estop_flag)

    def _enter_approach(self) -> None:
        with self._lock:
            if self._phase in (
                PHASE_APPROACH,
                PHASE_CENTER,
                PHASE_GRASP,
                PHASE_OFFER_FACE,
            ):
                return
            prev = self._phase
            self._phase = PHASE_APPROACH
            self._approach_since = time.monotonic()
            self._center_since = None
            self._grasp_started = False
        self._log_phase_latency(prev, PHASE_APPROACH)
        self._miss_frames = 0
        self._lost_reversed = False
        self._grasp_visual_lost = False
        self._grasp_need_visual = False
        # Already primed on mouth alert — don't re-yield/kill UI lease path.
        if not self._ensure_arm() or self._servo is None or self._arm is None:
            self._write_status(
                phase=PHASE_APPROACH,
                message="approche sans bras (AIRBOT_ENABLE=0 ou init fail)",
                cup_found=True,
            )
            return
        self._servo.reset()
        if not self._ensure_armed_for_jog():
            # Keep approaching visually; servo loop will re-arm ~1 Hz.
            self._write_status(
                phase=PHASE_APPROACH,
                message="approche: arm() en cours (lease)…",
                cup_found=True,
            )
        next_msg = (
            "APPROCHE → 25 cm puis CENTRAGE image puis PRISE (vitesse réduite)"
            if not self.arm_follow_only
            else "APPROCHE bras — suivi eye-in-hand (sans prise)"
        )
        self._write_status(
            phase=PHASE_APPROACH,
            message=next_msg,
            cup_found=True,
        )
        self._log("enter APPROACH_TO_25CM (eye-in-hand)")

    def _stereo_range_m(self) -> Optional[float]:
        """Live stereo range used for approach/grasp (prefer 3D range)."""
        dist = self._last_distance or {}
        for key in ("distance_m", "z_m"):
            val = dist.get(key)
            if val is not None:
                try:
                    f = float(val)
                except (TypeError, ValueError):
                    continue
                if f > 0.05:
                    return f
        return None

    def _stereo_grasp_gate(
        self,
        u: Optional[float] = None,
        v: Optional[float] = None,
        iw: Optional[float] = None,
        ih: Optional[float] = None,
    ) -> tuple[bool, str]:
        """Require stereo Z≈target and vertical alignment before PRISE."""
        stereo_z = self._stereo_range_m()
        dist = self._last_distance or {}
        y_raw = dist.get("y_m")
        height_err: Optional[float] = None
        if y_raw is not None:
            try:
                height_err = float(y_raw)
            except (TypeError, ValueError):
                height_err = None

        err_v: Optional[float] = None
        if (
            u is not None
            and v is not None
            and iw is not None
            and ih is not None
            and float(iw) > 1.0
            and float(ih) > 1.0
        ):
            cy = max(1.0, float(ih) * 0.5)
            err_v = (float(v) - cy) / cy

        target = self.grasp_z_m
        z_tol = self.grasp_z_tol
        if stereo_z is None:
            msg = (
                f"GRASP_BLOCKED stereo_Z=None target_Z={target:.3f} "
                f"height_err={height_err} err_v={err_v} why=no_stereo_Z"
            )
            self._log(msg)
            return False, "no_stereo_Z"

        err_z = stereo_z - target
        z_ok = abs(err_z) <= z_tol
        metric_ok = (
            height_err is not None and abs(height_err) <= self.grasp_height_tol
        )
        img_ok = err_v is not None and abs(err_v) <= self.grasp_v_tol
        if height_err is None and err_v is None:
            height_ok = True  # no vertical signal yet — Z gate alone
            height_why = "height_na"
        else:
            height_ok = metric_ok or img_ok
            y_s = "na" if height_err is None else f"{abs(height_err):.3f}"
            v_s = "na" if err_v is None else f"{abs(err_v):.3f}"
            height_why = (
                "height_ok"
                if height_ok
                else (
                    f"height_out(|y|={y_s}>{self.grasp_height_tol:.3f} "
                    f"|v|={v_s}>{self.grasp_v_tol:.3f})"
                )
            )

        if not z_ok:
            msg = (
                f"GRASP_BLOCKED stereo_Z={stereo_z:.3f} target_Z={target:.3f} "
                f"err_z={err_z:+.3f} tol=±{z_tol:.3f} "
                f"height_err={height_err} err_v={err_v} why=Z_out_of_band"
            )
            self._log(msg)
            return False, f"Z_out_of_band(stereo_Z={stereo_z:.3f})"

        if not height_ok:
            msg = (
                f"GRASP_BLOCKED stereo_Z={stereo_z:.3f} target_Z={target:.3f} "
                f"err_z={err_z:+.3f} height_err={height_err} err_v={err_v} "
                f"why={height_why}"
            )
            self._log(msg)
            return False, height_why

        msg = (
            f"GRASP_ALLOWED stereo_Z={stereo_z:.3f} target_Z={target:.3f} "
            f"err_z={err_z:+.3f} tol=±{z_tol:.3f} "
            f"height_err={height_err} err_v={err_v} why=z_and_height_ok"
        )
        self._log(msg)
        return True, "z_and_height_ok"

    def _reenter_approach_for_z(self, why: str) -> None:
        """CENTER → APPROACH when stereo says still too far/high for grasp."""
        with self._lock:
            if self._phase != PHASE_CENTER:
                return
            prev = self._phase
            self._phase = PHASE_APPROACH
            self._center_since = None
            if self._approach_since is None:
                self._approach_since = time.monotonic()
        self._log_phase_latency(prev, PHASE_APPROACH)
        if self._servo is not None:
            self._servo.reset()
        stereo_z = self._stereo_range_m()
        self._write_status(
            phase=PHASE_APPROACH,
            message=(
                f"re-APPROCHE — Z stéréo "
                f"{None if stereo_z is None else stereo_z*100:.0f}cm "
                f"(cible {self.grasp_z_m*100:.0f}±{self.grasp_z_tol*100:.0f})"
            ),
            cup_found=True,
            distance_m=None if stereo_z is None else round(stereo_z, 3),
            distance_cm=None if stereo_z is None else round(stereo_z * 100.0, 1),
        )
        self._log(f"CENTER→re-APPROACH ({why})")

    def _enter_center(self) -> None:
        """After Z≈25 cm: 2D center, then PRISE only if stereo Z/height still OK."""
        with self._lock:
            if self._phase in (PHASE_CENTER, PHASE_GRASP, PHASE_OFFER_FACE):
                return
            prev = self._phase
            self._phase = PHASE_CENTER
            now = time.monotonic()
            if self._approach_since is None:
                self._approach_since = now
            self._center_since = now
        self._log_phase_latency(prev, PHASE_CENTER)
        if self._servo is not None:
            self._servo.reset_center()
        ge = self.center_good_enough_s
        ge_frac = self.center_good_enough_max_frac
        msg = (
            "CENTRAGE image — PRISE si Z/hauteur stéréo OK"
            if ge <= 0.0
            else (
                f"CENTRAGE (good_enough≥{ge:.1f}s + max_uv≤{ge_frac:.2f} "
                f"+ Z/hauteur) — puis pince"
            )
        )
        self._write_status(
            phase=PHASE_CENTER,
            message=msg,
            cup_found=True,
        )
        self._center_timeout_recovered = False
        self._log(
            f"enter CENTER_IN_IMAGE (2D, good_enough={ge:.1f}s "
            f"ge_max_frac={ge_frac:.2f}, "
            f"z_tol=±{self.grasp_z_tol:.2f}m height_tol=±{self.grasp_height_tol:.2f}m)"
        )

    def _enter_grasp(self) -> None:
        # Final Z re-check (height already gated by caller with live uv).
        stereo_z = self._stereo_range_m()
        if stereo_z is None or abs(stereo_z - self.grasp_z_m) > self.grasp_z_tol:
            why = (
                "no_stereo_Z"
                if stereo_z is None
                else f"Z_out_of_band(stereo_Z={stereo_z:.3f})"
            )
            self._log(
                f"enter_grasp aborted — stereo_Z={stereo_z} "
                f"target_Z={self.grasp_z_m:.3f} tol=±{self.grasp_z_tol:.3f} why={why}"
            )
            if "Z_out" in why:
                self._reenter_approach_for_z(why)
            return
        with self._lock:
            if self._phase in (PHASE_GRASP, PHASE_OFFER_FACE):
                return
            prev = self._phase
            self._phase = PHASE_GRASP
            self._grasp_started = True
            range_m = self._last_distance.get("distance_m") or self._last_distance.get(
                "z_m"
            )
        self._log_phase_latency(prev, PHASE_GRASP)
        self._grasp_range_m = (
            float(range_m) if range_m is not None else None
        )
        push_est = None
        try:
            if self._grasp_seq is not None:
                push_est = self._grasp_seq.adaptive_push_m(self._grasp_range_m)
        except Exception:
            push_est = None
        self._grasp_visual_lost = False
        self._grasp_need_visual = True
        self._miss_frames = 0
        if self._grasp_range_m is not None and push_est is not None:
            delta_cm = (self._grasp_range_m - self.grasp_z_m) * 100.0
            msg = (
                f"PRISE adaptive — Z={self._grasp_range_m*100:.0f}cm "
                f"(Δ{delta_cm:+.0f} vs {self.grasp_z_m*100:.0f}) → "
                f"avance {push_est*100:.0f}cm"
            )
        else:
            msg = "PRISE — ouvrir → avance → fermer → +5 cm ↑"
        self._write_status(
            phase=PHASE_GRASP,
            message=msg,
            cup_found=True,
            grasp_step="GRASP_OPEN",
        )
        self._log(
            f"enter grasp sequence adaptive range_m={self._grasp_range_m} "
            f"push_est={push_est}"
        )
        threading.Thread(target=self._run_grasp_thread, daemon=True, name="grasp").start()

    def _run_grasp_thread(self) -> None:
        if self._grasp_seq is None:
            self._enter_idle("grasp_no_arm")
            return

        range_m = getattr(self, "_grasp_range_m", None)

        def abort() -> bool:
            # ESTOP only. FOV/YOLO loss must NOT truncate ADVANCE — complete
            # full push then CLOSE (visual watch kept for UI/logging only).
            return self._arm_estopped()

        def on_step(name: str) -> None:
            # After CLOSE the bottle may leave FOV intentionally (lift/offer/retreat).
            if name in (
                "CLOSE",
                "LIFT_5",
                "FACE_DETECT",
                "OFFER_TO_FACE",
                "RETREAT",
                "RETREAT_39",
                "DONE",
            ):
                self._grasp_need_visual = False
            # Distinct post-grasp phase — stored mouth pose only (no re-detect).
            if name in ("FACE_DETECT", "OFFER_TO_FACE"):
                with self._lock:
                    self._phase = PHASE_OFFER_FACE
                self._face_offer_active = True
                self._face_offer_detecting = False
            elif name in ("RETREAT", "RETREAT_39", "DONE") and self._face_offer_active:
                # Stay on offer_face until cycle ends (mouth stays paused via handoff).
                with self._lock:
                    if self._phase == PHASE_OFFER_FACE:
                        pass
            push_cm = None
            try:
                push_cm = self._grasp_seq.adaptive_push_m(range_m) * 100.0
            except Exception:
                push_cm = None
            face_xyz = None
            with self._lock:
                if self._stored_face_pose and self._stored_face_pose.get("face_xyz"):
                    face_xyz = tuple(self._stored_face_pose["face_xyz"])
                else:
                    face_xyz = self._face_xyz
                cur_ph = self._phase
            fr = {
                "GRASP_OPEN": "PRISE — ouverture pince",
                "ADVANCE": (
                    f"PRISE — avance +{push_cm:.0f} cm (adaptive)"
                    if push_cm is not None
                    else "PRISE — avance (adaptive)"
                ),
                "ADVANCE_39": (
                    f"PRISE — avance +{push_cm:.0f} cm (adaptive)"
                    if push_cm is not None
                    else "PRISE — avance (adaptive)"
                ),
                "CLOSE": "PRISE — fermeture pince",
                "LIFT_5": "PRISE — montée +5 cm",
                "FACE_DETECT": f"{MSG_OFFER_FACE} — chargement",
                "OFFER_TO_FACE": f"{MSG_OFFER_FACE} — hold",
                "RETREAT": (
                    f"{MSG_OFFER_FACE} — retrait léger"
                    if self._face_offer_active
                    else (
                        f"PRISE — retrait −{push_cm:.0f} cm"
                        if push_cm is not None
                        else "PRISE — retrait"
                    )
                ),
                "RETREAT_39": (
                    f"PRISE — retrait −{push_cm:.0f} cm"
                    if push_cm is not None
                    else "PRISE — retrait"
                ),
                "DONE": (
                    f"{MSG_OFFER_FACE} — terminée"
                    if self._face_offer_active
                    else "PRISE — terminée"
                ),
            }.get(name, f"PRISE — {name}")
            if self._grasp_visual_lost and self._grasp_need_visual:
                fr = f"{fr} — vision perdue (push continue)"
            # offer_face only after CLOSE+LIFT; grasp steps stay phase=grasp.
            status_phase = (
                PHASE_OFFER_FACE
                if name in ("FACE_DETECT", "OFFER_TO_FACE")
                or (
                    self._face_offer_active
                    and name in ("RETREAT", "RETREAT_39", "DONE")
                )
                or cur_ph == PHASE_OFFER_FACE
                else PHASE_GRASP
            )
            extra: dict[str, Any] = {
                "phase": status_phase,
                "message": fr,
                "cup_found": not self._grasp_visual_lost,
                "grasp_step": name,
            }
            if face_xyz is not None:
                extra["face_xyz_m"] = [
                    round(face_xyz[0], 4),
                    round(face_xyz[1], 4),
                    round(face_xyz[2], 4),
                ]
                extra["face_stereo_z_m"] = round(face_xyz[2], 4)
                extra["face_offer_dist_m"] = round(
                    _env_float("AIRBOT_FACE_OFFER_DIST_M", 0.10), 3
                )
            self._write_status(**extra)

        result = self._grasp_seq.run(
            abort=abort,
            log=self._log,
            on_step=on_step,
            range_m=range_m,
            get_stored_offer_pose=self._get_stored_offer_pose_for_grasp,
        )
        self._log(
            f"grasp result: {result.message} offer_ok={getattr(result, 'offer_ok', None)}"
        )
        self._face_offer_active = False
        self._face_offer_detecting = False
        try:
            if self._arm is not None:
                self._arm.disarm()
        except Exception:
            pass
        self._enter_idle("grasp_done" if result.ok else "grasp_fail")

    def _trace_flux(self, event: str, **extra: Any) -> None:
        payload = {
            "ts": time.time(),
            "iso": _now_iso(),
            "src": "cup_stereo_distance",
            "event": event,
            "phase": None,
            **extra,
        }
        with self._lock:
            payload["phase"] = self._phase
        line = json.dumps(payload, ensure_ascii=False)
        self.get_logger().warn(f"FLUX_TRACE {event} {extra}")
        try:
            with open(self.flux_trace, "a", encoding="utf-8") as f:
                f.write(line + "\n")
        except OSError:
            pass

    def _set_active_flag(self, on: bool) -> None:
        """CSI handoff flag — only while stereo owns the camera."""
        try:
            if on:
                with open(self.active_flag, "w", encoding="utf-8") as f:
                    f.write(f"ts={time.time():.3f}\nphase=stereo\n")
            elif os.path.exists(self.active_flag):
                os.remove(self.active_flag)
        except OSError:
            pass

    def _publish_mjpeg(
        self,
        bgr: np.ndarray,
        dets: list[dict[str, Any]],
        title: str,
        distance_cm: Optional[float] = None,
    ) -> None:
        if self.mjpeg_port <= 0:
            return
        try:
            import cv2

            if distance_cm is None and self._last_distance.get("distance_cm") is not None:
                try:
                    distance_cm = float(self._last_distance["distance_cm"])
                except (TypeError, ValueError):
                    distance_cm = None
            vis = _draw_dets(bgr, dets, title, distance_cm=distance_cm)
            quality = int(_MJPEG.quality) if _MJPEG.quality else self.mjpeg_quality
            ok, buf = cv2.imencode(
                ".jpg", vis, [int(cv2.IMWRITE_JPEG_QUALITY), quality]
            )
            if not ok:
                return
            _MJPEG.push(
                buf.tobytes(),
                width=int(vis.shape[1]),
                height=int(vis.shape[0]),
                title=title,
            )
        except Exception:
            pass

    def _write_status(self, **kwargs: Any) -> None:
        status = {
            "phase": PHASE_IDLE,
            "cup_found": False,
            "cup_name": None,
            "cup_score": None,
            "bbox": None,
            "img_w": None,
            "img_h": None,
            "mjpeg_url": f":{self.mjpeg_port}/" if self.mjpeg_port > 0 else None,
            "distance_m": None,
            "distance_cm": None,
            "x_m": None,
            "y_m": None,
            "z_m": None,
            "disparity_px": None,
            "fx": self.fx,
            "baseline_m": self.baseline_m,
            "message": "",
            "flux_kill_reason": self._flux_kill_reason,
            "ts": time.time(),
            "iso": _now_iso(),
        }
        status.update(kwargs)
        try:
            # Unique tmp avoids races between YOLO/servo/timer threads.
            tmp = f"{self.status_path}.{os.getpid()}.{threading.get_ident()}.tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(status, f, ensure_ascii=False)
            os.replace(tmp, self.status_path)
        except OSError as e:
            self.get_logger().warn(f"status write failed: {e}")
            try:
                if "tmp" in locals() and os.path.isfile(tmp):
                    os.remove(tmp)
            except OSError:
                pass
        phase = status.get("phase", "")
        msg = status.get("message", "")
        self.pub_state.publish(String(data=f"{phase}: {msg}"))
        d = status.get("distance_m")
        if d is not None:
            self.pub_dist.publish(Float32(data=float(d)))
        if status.get("x_m") is not None:
            self.pub_xyz.publish(
                String(
                    data=json.dumps(
                        {
                            "x_m": status["x_m"],
                            "y_m": status["y_m"],
                            "z_m": status["z_m"],
                            "distance_m": status.get("distance_m"),
                        }
                    )
                )
            )

    def _kill_pat(self, pat: str) -> None:
        try:
            out = subprocess.check_output(["pgrep", "-f", pat], text=True)
        except Exception:
            return
        for line in out.splitlines():
            try:
                pid = int(line.strip())
                os.kill(pid, 15)
            except Exception:
                pass

    def _face_bpu_procs_alive(self) -> list[str]:
        """Return live mono2d / face_landmarks command lines (empty = BPU free)."""
        pats = (
            "mono2d_body_detection",
            "face_landmarks_detection",
            "body_det_face_landmarks",
            "mono2d_watchdog",
        )
        alive: list[str] = []
        for pat in pats:
            try:
                out = subprocess.check_output(["pgrep", "-af", pat], text=True)
            except Exception:
                continue
            for line in out.splitlines():
                s = line.strip()
                if not s or "pgrep" in s:
                    continue
                alive.append(s[:160])
        return alive

    def _pause_face_bpu(self) -> None:
        """Stop Face stack so YOLO owns BPU; wait until mono2d/landmarks are dead."""
        if not self.freeze_face:
            self._log("YOLO_STAGE face_pause skipped (CUP_FREEZE_FACE=0)")
            return
        self._log("YOLO_STAGE face_pause begin")
        try:
            open("/tmp/face_bpu_pause.flag", "w").write(f"ts={time.time():.3f}\n")
        except OSError:
            pass
        # Stop watchdog first so it does not immediately respawn mono2d.
        self._kill_pat("mono2d_watchdog")
        self._kill_pat("/opt/tros/humble/lib/mono2d_body_detection/mono2d_body_detection")
        self._kill_pat("/opt/tros/humble/lib/face_landmarks_detection/face_landmarks_detection")
        self._kill_pat("ros2 run mono2d_body_detection")
        self._kill_pat("ros2 run face_landmarks_detection")
        self._kill_pat("body_det_face_landmarks")
        # Keep gemini_bridge + codec alive so :8000 / overlay never freeze.
        deadline = time.monotonic() + 2.0
        last = self._face_bpu_procs_alive()
        while last and time.monotonic() < deadline:
            time.sleep(0.05)
            # Re-signal in case watchdog respawned mid-wait.
            self._kill_pat("mono2d_watchdog")
            self._kill_pat("mono2d_body_detection")
            self._kill_pat("face_landmarks_detection")
            last = self._face_bpu_procs_alive()
        # Brief BPU scheduler yield before first YOLO infer.
        time.sleep(0.12)
        if last:
            self._log(
                f"YOLO_STAGE face_pause TIMEOUT still_alive={len(last)} "
                f"sample={last[0]}"
            )
        else:
            self._log("YOLO_STAGE face_pause done (mono2d/landmarks stopped)")
        self._log("face BPU paused for cup YOLO (bridge kept alive for live video)")

    def _resume_face_bpu(self) -> None:
        if not self.freeze_face:
            return
        try:
            if os.path.exists("/tmp/face_bpu_pause.flag"):
                os.remove("/tmp/face_bpu_pause.flag")
        except OSError:
            pass
        script = os.path.expanduser("~/resume_face_bpu.sh")
        if os.path.isfile(script):
            self._log("resume face BPU via resume_face_bpu.sh")
            subprocess.Popen(
                ["bash", script],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )

    def _ensure_yolo(self) -> bool:
        with self._yolo_lock:
            if self._yolo is not None:
                return True
            last_err: Optional[BaseException] = None
            for attempt in range(1, 4):
                try:
                    if not os.path.isfile(self.model_path):
                        raise FileNotFoundError(self.model_path)
                    self._log(
                        f"YOLO_STAGE load attempt={attempt}/3 path={self.model_path}"
                    )
                    self._yolo = YoloRunner(self.model_path, self.score_th, self.nms_th)
                    cores = getattr(self._yolo, "bpu_cores", None)
                    self._log(
                        f"YOLO loaded {self.model_path} | bpu_cores={cores} "
                        f"(sys core_num={_bpu_core_num()})"
                    )
                    return True
                except Exception as e:
                    last_err = e
                    self._yolo = None
                    self.get_logger().error(
                        f"YOLO load failed attempt={attempt}/3: {e}"
                    )
                    time.sleep(0.25 * attempt)
            self._write_status(
                phase=PHASE_YOLO,
                message=f"YOLO load failed (retrying next tick): {last_err}",
                cup_found=False,
                mjpeg_url=f":{self.mjpeg_port}/",
            )
            # Keep :8012 alive — do NOT enter PHASE_ERROR hard-stop.
            return False

    def _ensure_stereo(self) -> None:
        if not self.auto_start_stereo:
            return
        if os.path.isfile("/tmp/cup_stereo_pipeline.pgid"):
            try:
                pid = int(open("/tmp/cup_stereo_pipeline.pgid").read().strip())
                os.kill(pid, 0)
                return
            except (ValueError, OSError):
                pass
        if self._pipeline_proc and self._pipeline_proc.poll() is None:
            return
        script = self.pipeline_script
        if not os.path.isfile(script):
            self.get_logger().error(f"missing stereo script: {script}")
            self._write_status(
                phase=PHASE_ERROR,
                message=f"missing {script}",
                cup_found=False,
            )
            return
        self._log(f"starting Gemini pipeline: {script}")
        # Don't overwrite active YOLO/FOUND status when booting preview early.
        with self._lock:
            ph = self._phase
        if ph in (PHASE_STEREO, PHASE_FOUND) or ph == PHASE_IDLE:
            self._write_status(
                phase=ph if ph != PHASE_IDLE else PHASE_IDLE,
                message=(
                    "Orbbec Gemini 335 démarrage…"
                    if ph == PHASE_IDLE
                    else "lancement Orbbec Gemini 335…"
                ),
                cup_found=(ph != PHASE_IDLE),
            )
        env = os.environ.copy()
        self._pipeline_proc = subprocess.Popen(
            ["bash", script],
            env=env,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )

    def _enter_idle(self, reason: str) -> None:
        """Return to mouth-wait; optionally keep YOLO warm for next alert."""
        with self._lock:
            was = self._phase
            self._phase = PHASE_IDLE
            self._seek_since = None
            self._stereo_since = None
            self._found_since = None
            self._cup_lost_since = None
            self._cup_hits = 0
            self._demo_done = False
            self._last_cup = None
            self._infer_busy = False
            self._approach_since = None
            self._center_since = None
            self._center_timeout_recovered = False
            self._grasp_started = False
            self._miss_frames = 0
            self._lost_reversed = False
            self._grasp_visual_lost = False
            self._grasp_need_visual = False
            self._face_offer_active = False
            self._face_offer_detecting = False
            self._latency_t0 = None
            self._latency_logged_ready = False
            self._latency_logged_infer = False
            self._latency_logged_armed = False
            self._latency_logged_jog = False
            self._prime_arm_started = False
            self._last_arm_try_ts = 0.0
            yolo = None
            if not self.keep_yolo_warm:
                with self._yolo_lock:
                    yolo = self._yolo
                    self._yolo = None
        if was != PHASE_IDLE:
            self._log_phase_latency(was, PHASE_IDLE)
        if yolo is not None:
            try:
                del yolo
            except Exception:
                pass
        self._set_active_flag(False)
        # Drop stale mouth flag so we don't instantly re-enter YOLO.
        try:
            if os.path.isfile(self.mouth_flag):
                os.remove(self.mouth_flag)
        except OSError:
            pass
        self._alert_armed = False
        # Short cooldown only — was 3.0s and delayed re-arm after a cycle.
        self._idle_cooldown_until = time.monotonic() + 0.4
        if was in (
            PHASE_APPROACH,
            PHASE_CENTER,
            PHASE_GRASP,
            PHASE_OFFER_FACE,
        ) and self._arm is not None:
            # Disarm + release lease for UI, but KEEP gRPC connection so the next
            # cycle skips connect retries (often 2–5s of post-alert dead time).
            try:
                self._arm.disarm()
            except Exception:
                pass
        if was != PHASE_IDLE:
            self._flux_kill_reason = reason
            warm_note = (
                "YOLO kept warm for next mouth alert"
                if self.keep_yolo_warm
                else "YOLO unloaded; Face stack may resume"
            )
            self._trace_flux(
                "YOLO_FLUX_KILLED",
                reason=reason,
                was_phase=was,
                note=warm_note,
                keep_yolo_warm=self.keep_yolo_warm,
            )
            self._log(f"IDLE ({reason}) — {warm_note}")
            self._resume_face_bpu()
            # Hand lease back to manual UI for jog/ESTOP.
            self._competitors_cleared = False
            threading.Thread(
                target=self._restore_manual_ui, daemon=True, name="restore-ui"
            ).start()
        kill_msg = (
            f"cycle done: {reason}" + (" (YOLO chaud)" if self.keep_yolo_warm else "")
            if was != PHASE_IDLE
            else (
                MSG_IDLE_MOUTH
                if not self.arm_follow_only
                else f"{MSG_IDLE_MOUTH} → YOLO suivi"
            )
        )
        self._write_status(
            phase=PHASE_IDLE,
            message=kill_msg,
            cup_found=False,
            mjpeg_url=f":{self.mjpeg_port}/",
            flux_kill_reason=self._flux_kill_reason,
        )

    def _enter_yolo_seek(self, reason: str) -> None:
        with self._lock:
            if self._phase in (
                PHASE_YOLO,
                PHASE_STEREO,
                PHASE_FOUND,
                PHASE_APPROACH,
                PHASE_CENTER,
                PHASE_GRASP,
                PHASE_OFFER_FACE,
            ):
                return
            prev = self._phase
            self._phase = PHASE_YOLO
            self._seek_since = time.monotonic()
            self._stereo_since = None
            self._found_since = None
            self._cup_lost_since = None
            self._cup_hits = 0
            self._demo_done = False
            self._last_cup = None
            self._infer_busy = False
            self._mono_bgr = None
            self._face_offer_active = False
            self._face_offer_detecting = False
            # Keep latest Gemini color for seek fallback; don't clear _left_bgr.
            self._latency_t0 = time.monotonic()
            self._latency_logged_ready = False
            self._latency_logged_infer = False
            self._latency_logged_armed = False
            self._latency_logged_jog = False
            self._prime_arm_started = False
            self._last_arm_try_ts = 0.0
        self._log_phase_latency(prev, PHASE_YOLO)
        self._flux_kill_reason = None
        self._set_active_flag(True)
        # Snapshot face stereo BEFORE pausing landmarks (bottle will block camera later).
        self._log(f"YOLO_STAGE handoff begin reason={reason}")
        pose_ok = self._snapshot_mouth_face_pose(reason)
        if pose_ok:
            self._write_status(
                phase=PHASE_YOLO,
                message=MSG_POSE_STORED,
                cup_found=False,
                mjpeg_url=f":{self.mjpeg_port}/",
                flux_kill_reason=None,
            )
        # Order matters on X5 (1 BPU): pause face → yield → arm → YOLO infer.
        self._pause_face_bpu()
        self._log("YOLO_STAGE arm_prime async")
        self._prime_arm_async()
        warm = False
        with self._yolo_lock:
            warm = self._yolo is not None
        self._trace_flux(
            "YOLO_FLUX_START",
            reason=reason,
            yolo_warm=warm,
            note="face pose snapshotted; face paused; arm lease primed async",
            pose_stored=bool(pose_ok),
        )
        grab_note = "→ PRISE" if not self.arm_follow_only else "→ suivi"
        self._log(
            f"YOLO seek start ({reason}) warm={int(warm)} "
            f"face_freeze={int(self.freeze_face)} pose_stored={int(pose_ok)} "
            f"{grab_note}"
        )
        seek_msg = (
            f"{MSG_POSE_STORED} → YOLO gobelet {grab_note} ({reason})"
            if pose_ok
            else f"BOUCHE OUVERTE → YOLO gobelet {grab_note} ({reason})"
        )
        self._write_status(
            phase=PHASE_YOLO,
            message=seek_msg,
            cup_found=False,
            mjpeg_url=f":{self.mjpeg_port}/",
            flux_kill_reason=None,
        )
        # Push a live Gemini frame immediately so :8000 can swap without a black freeze.
        with self._lock:
            preview = None if self._left_bgr is None else self._left_bgr.copy()
        if preview is not None:
            tip = "YOLO chaud — inférence…" if warm else "YOLO — chargement modèle…"
            self._publish_mjpeg(preview, [], tip)
        if self.force_demo:
            self._publish_demo_distance("CUP_FORCE_DEMO=1")
            return
        self._log(f"YOLO_STAGE kick warm={int(warm)}")
        # Infer immediately (warm path skips bin reload).
        threading.Thread(
            target=self._load_yolo_and_kick, daemon=True, name="yolo-kick"
        ).start()

    def _load_yolo_and_kick(self) -> None:
        self._yolo_loading = True
        self._mark_infer_busy()
        already = False
        with self._yolo_lock:
            already = self._yolo is not None
        if not already:
            self._write_status(
                phase=PHASE_YOLO,
                message="chargement YOLO cup…",
                cup_found=False,
                mjpeg_url=f":{self.mjpeg_port}/",
            )
        try:
            self._log("YOLO_STAGE ensure_model")
            ok = self._ensure_yolo()
            self._yolo_loading = False
            if not ok:
                with self._lock:
                    left = None if self._left_bgr is None else self._left_bgr.copy()
                if left is not None:
                    self._publish_mjpeg(
                        left, [], "YOLO load FAILED — :8012 alive, retry on tick"
                    )
                self._log("YOLO_STAGE load FAILED — staying in yolo_seek for retry")
                return
            if not self._latency_logged_ready:
                self._latency_logged_ready = True
                self._log_latency("yolo_ready")
            self._log("YOLO_STAGE first_infer begin")
            with self._lock:
                left = None if self._left_bgr is None else self._left_bgr.copy()
                mono = None if self._mono_bgr is None else self._mono_bgr.copy()
            frame = left if left is not None else mono
            if frame is None:
                self._log("YOLO ready — waiting for Gemini/Face frame")
                self._write_status(
                    phase=PHASE_YOLO,
                    message="YOLO prêt — attente image Gemini…",
                    cup_found=False,
                    mjpeg_url=f":{self.mjpeg_port}/",
                )
                return
            try:
                with self._yolo_lock:
                    yolo = self._yolo
                    if yolo is None:
                        return
                    dets = yolo.detect(frame)
            except Exception as e:
                self.get_logger().error(f"YOLO first detect failed: {e}")
                self._log(f"YOLO_STAGE first_infer FAILED: {e}")
                # Drop warm handle so next tick reloads cleanly.
                with self._yolo_lock:
                    self._yolo = None
                if frame is not None:
                    self._publish_mjpeg(
                        frame, [], f"YOLO infer fail — reload next tick ({e})"
                    )
                return
            if not self._latency_logged_infer:
                self._latency_logged_infer = True
                self._log_latency("first_yolo_frame")
            self._last_dets = dets
            cup = self._pick_cup(dets)
            names = ", ".join(
                f"{d['name']}:{d['score']:.2f}" for d in dets[:6]
            ) or "aucun"
            self._log(
                f"YOLO_STAGE first_infer ok dets={len(dets)} [{names}]"
            )
            self._log(f"YOLO first frame dets={len(dets)} [{names}]")
            self._publish_mjpeg(
                frame,
                dets,
                f"YOLO ACTIF — {names}"
                if cup is None
                else f"YOLO cup {cup['score']:.2f}",
            )
            if cup is not None:
                self._cup_hits = 1
                if self._cup_hits >= self.cup_confirm_n:
                    self._log("YOLO_STAGE mouth_handoff → approach/stereo")
                    if self.arm_follow_2d and self.arm_enable:
                        self._servo_2d_once(cup, frame.shape[1], frame.shape[0])
                    if self.auto_start_stereo:
                        self._enter_stereo(cup, frame.shape[1], frame.shape[0])
                    return
            self._write_status(
                phase=PHASE_YOLO,
                message=f"YOLO ACTIF — vu: {names}",
                cup_found=cup is not None,
                cup_name=None if cup is None else cup["name"],
                cup_score=None if cup is None else round(cup["score"], 3),
                bbox=None if cup is None else [round(v, 1) for v in cup["xyxy"]],
                img_w=frame.shape[1],
                img_h=frame.shape[0],
                mjpeg_url=f":{self.mjpeg_port}/",
            )
        finally:
            self._yolo_loading = False
            self._clear_infer_busy()

    def _enter_stereo(self, cup: dict[str, Any], img_w: int, img_h: int) -> None:
        with self._lock:
            if self._phase == PHASE_STEREO:
                return
            prev = self._phase
            # Never demote an active motion phase back to stereo_ranging —
            # old path did approach→stereo→found→approach (+1–2 s dead handoff).
            if self._phase in (
                PHASE_APPROACH,
                PHASE_CENTER,
                PHASE_GRASP,
                PHASE_OFFER_FACE,
            ):
                if self._stereo_since is None:
                    self._stereo_since = time.monotonic()
                if self._found_since is None:
                    self._found_since = time.monotonic()
                self._cup_lost_since = None
                self._last_cup = cup
                self._infer_busy = False
                keep_motion = True
            else:
                self._phase = PHASE_STEREO
                self._stereo_since = time.monotonic()
                self._found_since = time.monotonic()
                self._cup_lost_since = None
                # Keep latest color/depth — clearing them freezes MJPEG until next pair.
                self._last_cup = cup
                self._infer_busy = False
                keep_motion = False
        if not keep_motion:
            self._log_phase_latency(prev, PHASE_STEREO)
        # Cup YOLO still on BPU — keep face paused.
        self._set_active_flag(True)
        x0, y0, x1, y1 = cup["xyxy"]
        with self._lock:
            status_phase = self._phase
        self._write_status(
            phase=status_phase,
            message=(
                "FOLLOW/APPROCHE + profondeur Orbbec…"
                if keep_motion
                else "gobelet vu → Orbbec Gemini 335 (profondeur)"
            ),
            cup_found=True,
            cup_name=cup["name"],
            cup_score=round(cup["score"], 3),
            bbox=[round(x0, 1), round(y0, 1), round(x1, 1), round(y1, 1)],
            img_w=img_w,
            img_h=img_h,
        )
        self._ensure_stereo()

    def _publish_demo_distance(self, reason: str) -> None:
        z_m = self.demo_z_m
        x_m, y_m = 0.05, 0.0
        range_m = math.sqrt(x_m * x_m + y_m * y_m + z_m * z_m)
        disp = self.fx * self.baseline_m / z_m if z_m > 1e-6 else None
        msg = f"DEMO cup Z={z_m:.2f}m range={range_m:.2f}m ({reason})"
        self._log(msg)
        with self._lock:
            self._phase = PHASE_FOUND
            self._found_since = time.monotonic()
            self._demo_done = True
        self._set_active_flag(True)
        self._write_status(
            phase=PHASE_FOUND,
            message=msg,
            cup_found=True,
            cup_name="cup",
            cup_score=1.0,
            bbox=[200.0, 120.0, 360.0, 280.0],
            distance_m=round(range_m, 3),
            distance_cm=round(range_m * 100.0, 1),
            x_m=round(x_m, 3),
            y_m=round(y_m, 3),
            z_m=round(z_m, 3),
            disparity_px=None if disp is None else round(disp, 2),
        )

    def _phase_busy(self, phase: Optional[str] = None) -> bool:
        """True while a cup cycle owns the scenario (ignore new mouth alerts)."""
        ph = self._phase if phase is None else phase
        return ph in (
            PHASE_YOLO,
            PHASE_STEREO,
            PHASE_FOUND,
            PHASE_APPROACH,
            PHASE_CENTER,
            PHASE_GRASP,
            PHASE_OFFER_FACE,
        )

    def _on_alert(self, msg: Bool) -> None:
        with self._lock:
            phase = self._phase
            since = self._seek_since
        if msg.data:
            if self._phase_busy(phase):
                now = time.monotonic()
                if (now - self._last_flag_ignore_log) >= 2.0:
                    self._last_flag_ignore_log = now
                    self._log(
                        f"mouth alert IGNORED — seek in progress (phase={phase})"
                    )
                return
            if not self._alert_armed:
                now = time.monotonic()
                if (now - self._last_flag_ignore_log) >= 2.0:
                    self._last_flag_ignore_log = now
                    self._log(
                        f"mouth alert IGNORED — not armed (phase={phase})"
                    )
                return
            self._alert_armed = False
            self._enter_yolo_seek("mouth_open_alert")
            return
        # Falling edge: never re-arm mid-cycle (would allow dual alert → idle regress).
        # Mouth handoff ends only after we return to idle ourselves.
        if phase != PHASE_IDLE:
            return
        self._alert_armed = True
        if since is not None:
            return

    def _tick_watch_flag(self) -> None:
        with self._lock:
            phase = self._phase
            seek_since = self._seek_since
            found_since = self._found_since
            cup_lost_since = self._cup_lost_since
        flag_on = os.path.isfile(self.mouth_flag)
        now = time.monotonic()
        if phase == PHASE_IDLE:
            if now < self._idle_cooldown_until:
                if not flag_on:
                    self._alert_armed = True
                return
            if flag_on and self._alert_armed:
                self._alert_armed = False
                self._enter_yolo_seek("mouth_flag")
            elif not flag_on:
                self._alert_armed = True
            return
        # Active cycle: never start a new seek from a stale/re-fired mouth flag.
        if flag_on and (now - self._last_flag_ignore_log) >= 2.0:
            self._last_flag_ignore_log = now
            self._log(
                f"mouth flag IGNORED — seek in progress (phase={phase})"
            )
        if phase == PHASE_YOLO and seek_since is not None:
            # Soft timeout: only abort if we never locked a cup candidate.
            if (now - seek_since) >= self.seek_timeout_s:
                with self._lock:
                    left = None if self._left_bgr is None else self._left_bgr.copy()
                    dets = list(self._last_dets)
                if left is not None:
                    self._publish_mjpeg(
                        left,
                        dets,
                        f"TIMEOUT {self.seek_timeout_s:.0f}s — pas de gobelet, retour Face",
                    )
                self._log(
                    f"seek timeout {self.seek_timeout_s:.0f}s — no cup/bottle/wineglass lock"
                )
                self._enter_idle(f"seek_timeout_{self.seek_timeout_s:.0f}s")
                return
        if self._arm_estopped() and phase not in (PHASE_IDLE, PHASE_ERROR):
            self._log("AIRBOT ESTOP flag — abort cycle")
            try:
                if self._arm is not None:
                    self._arm.estop()
            except Exception:
                pass
            self._enter_idle("airbot_estop")
            return
        if phase in (PHASE_STEREO, PHASE_FOUND):
            # Hard wall-clock cap (optional).
            if (
                self.found_max_s > 0.0
                and found_since is not None
                and (now - found_since) >= self.found_max_s
            ):
                self._enter_idle(f"found_max_{self.found_max_s:.0f}s")
                return
            # Long miss before approach: stay searching (do not regress to mouth).
            # Abort only after found_hold_s (default 90s) — brief YOLO gaps reacquire.
            if (
                cup_lost_since is not None
                and (now - cup_lost_since) >= self.found_hold_s
            ):
                self._enter_idle(f"cup_lost_{self.found_hold_s:.0f}s")
                return
        if phase == PHASE_APPROACH:
            with self._lock:
                t0 = self._approach_since
            if t0 is not None and (now - t0) >= self.approach_timeout_s:
                self._enter_idle("approach_timeout")
                return
        if phase == PHASE_CENTER:
            # Center has its OWN clock — do not inherit leftover approach time.
            with self._lock:
                t_c = self._center_since
                last_cup = self._last_cup
            if t_c is not None and (now - t_c) >= self.center_timeout_s:
                # Auto-recover: re-APPROACH once if cup still tracked — avoid
                # looking "dead" (idle + not armed) after a stuck center.
                if last_cup is not None and not self._center_timeout_recovered:
                    self._center_timeout_recovered = True
                    self._log(
                        "YOLO_STAGE center_timeout → re-APPROACH "
                        f"(keep YOLO warm, flux alive; "
                        f"budget={self.center_timeout_s:.0f}s)"
                    )
                    with self._lock:
                        self._approach_since = time.monotonic()
                        self._center_since = None
                    self._reenter_approach_for_z("center_timeout_recover")
                else:
                    self._center_timeout_recovered = False
                    self._enter_idle("center_timeout")
                return
            # Brief/long visual loss: HOLD + reacquire — do NOT idle→mouth mid-approach.

    def _on_info(self, msg: CameraInfo) -> None:
        k = list(msg.k) if msg.k is not None else []
        if len(k) >= 6 and float(k[0]) > 1.0:
            self.fx = float(k[0])
            self.fy = float(k[4]) if float(k[4]) > 1.0 else self.fx
            self.cx = float(k[2])
            self.cy = float(k[5])
        p = list(msg.p) if msg.p is not None else []
        if len(p) >= 4 and abs(float(p[3])) > 1e-6 and self.fx > 1:
            b = abs(float(p[3]) / self.fx)
            if 0.01 < b < 0.5:
                self.baseline_m = b

    def _on_mono_compressed(self, msg: CompressedImage) -> None:
        with self._lock:
            if self._phase != PHASE_YOLO:
                return
        bgr = _compressed_to_bgr(msg)
        if bgr is None:
            return
        with self._lock:
            self._mono_bgr = bgr

    def _on_mono_raw(self, msg: Image) -> None:
        with self._lock:
            if self._phase != PHASE_YOLO:
                return
        bgr = _image_to_bgr(msg)
        if bgr is None:
            return
        with self._lock:
            self._mono_bgr = bgr

    def _on_left(self, msg: Image) -> None:
        # Throttle: full-res Orbbec decode was starving YOLO timers (~100% CPU).
        now = time.monotonic()
        min_dt = 1.0 / max(1.0, self._left_max_hz)
        if (now - self._last_left_t) < min_dt:
            return
        bgr = _image_to_bgr(msg)
        if bgr is None:
            return
        self._last_left_t = now
        with self._lock:
            self._left_bgr = bgr

    def _on_left_compressed(self, msg: CompressedImage) -> None:
        now = time.monotonic()
        min_dt = 1.0 / max(1.0, self._left_max_hz)
        if (now - self._last_left_t) < min_dt:
            return
        bgr = _compressed_to_bgr(msg)
        if bgr is None:
            return
        self._last_left_t = now
        with self._lock:
            self._left_bgr = bgr

    def _on_depth(self, msg: Image) -> None:
        with self._lock:
            self._depth_msg = msg

    def _cache_face_uv(
        self, uv: tuple[float, float], lm_wh: Optional[tuple[int, int]]
    ) -> None:
        with self._lock:
            self._face_uv = uv
            self._face_uv_ts = time.monotonic()
            if lm_wh is not None:
                self._face_lm_wh = lm_wh

    def _on_face_landmarks(self, msg) -> None:
        """Prefer 106-pt landmarks center (nose) for OFFER_TO_FACE."""
        best = None
        best_n = 0
        for t in msg.targets:
            for p in t.points:
                if (
                    p.type in ("face_kps", "face_landmarks", "landmarks")
                    or len(p.point) >= 68
                ):
                    if len(p.point) > best_n:
                        best = p.point
                        best_n = len(p.point)
        if best is None:
            return
        uv = _face_center_uv_from_kps(best)
        if uv is None:
            return
        xs = [float(p.x) for p in best]
        ys = [float(p.y) for p in best]
        w_guess = max(320, int(max(xs) * 1.05) + 8)
        h_guess = max(240, int(max(ys) * 1.05) + 8)
        if max(xs) <= 960 and max(ys) <= 544:
            w_guess, h_guess = 960, 544
        self._cache_face_uv(uv, (w_guess, h_guess))

    def _on_face_mono2d(self, msg) -> None:
        """Fallback: mono2d face ROI center when landmarks are sparse."""
        with self._lock:
            # Landmarks win when fresh.
            if (
                self._face_uv is not None
                and (time.monotonic() - self._face_uv_ts) < self._face_lm_fresh_s
            ):
                return
        best = None
        best_area = 0.0
        for t in msg.targets:
            ttype = (getattr(t, "type", None) or "").lower()
            for r in t.rois:
                rtype = (r.type or "").lower()
                if not (
                    "face" in rtype
                    or rtype in ("head", "face_box")
                    or ttype in ("face", "head")
                    or "face" in ttype
                ):
                    continue
                rect = r.rect
                w = float(rect.width)
                h = float(rect.height)
                if w < 8 or h < 8:
                    continue
                area = w * h
                if area > best_area:
                    best_area = area
                    best = (
                        float(rect.x_offset) + w * 0.5,
                        float(rect.y_offset) + h * 0.5,
                    )
        if best is None:
            return
        # mono2d body model is 960×544 on this stack.
        self._cache_face_uv(best, (960, 544))

    @staticmethod
    def _offer_xyz_from_face(
        face_xyz: Sequence[float], offer_dist_m: float
    ) -> tuple[float, float, float]:
        """Point on cam→face ray at (face_dist − offer_dist) — 10 cm in front."""
        fx, fy, fz = float(face_xyz[0]), float(face_xyz[1]), float(face_xyz[2])
        r = math.sqrt(fx * fx + fy * fy + fz * fz)
        offer = max(0.04, float(offer_dist_m))
        if r < 1e-4:
            return (0.0, 0.0, 0.0)
        scale = max(0.0, (r - offer) / r)
        return (fx * scale, fy * scale, fz * scale)

    def _project_face_uv_depth(
        self,
        *,
        fresh_s: Optional[float] = None,
    ) -> Optional[dict[str, Any]]:
        """UV + Orbbec median depth → face_xyz (camera optical)."""
        with self._lock:
            uv = self._face_uv
            uv_ts = self._face_uv_ts
            depth = self._depth_msg
            lm_wh = self._face_lm_wh
            fx, fy, cx, cy = self.fx, self.fy, self.cx, self.cy
        now = time.monotonic()
        max_age = self._face_lm_fresh_s if fresh_s is None else float(fresh_s)
        if uv is None or depth is None:
            return None
        age = now - uv_ts
        if age > max_age:
            return None
        u_lm, v_lm = uv
        dw, dh = depth.width, depth.height
        if lm_wh is not None and lm_wh[0] > 1 and lm_wh[1] > 1:
            u = u_lm * (dw / float(lm_wh[0]))
            v = v_lm * (dh / float(lm_wh[1]))
        else:
            u, v = u_lm, v_lm
        half = _env_int("AIRBOT_FACE_OFFER_DEPTH_HALF_PX", 10)
        z_m = _depth_point_median_m(depth, u, v, half=half)
        if z_m is None or z_m < 0.12 or z_m > 2.5:
            return None
        if abs(dw - 2 * cx) > 120:
            cx = dw / 2.0
            cy = dh / 2.0
        x_m = (u - cx) * z_m / fx if fx > 1 else 0.0
        y_m = (v - cy) * z_m / fy if fy > 1 else 0.0
        return {
            "uv": [float(u), float(v)],
            "uv_lm": [float(u_lm), float(v_lm)],
            "z_depth": float(z_m),
            "face_xyz": (float(x_m), float(y_m), float(z_m)),
            "depth_wh": [int(dw), int(dh)],
            "uv_age_s": float(age),
        }

    def _cam_point_to_base(
        self, xyz_cam: Sequence[float]
    ) -> Optional[tuple[list[float], list[float], list[float]]]:
        """Cam-frame point → absolute base XYZ using live TCP pose + cam_tcp.

        Returns (xyz_base, tcp_pos, tcp_ori) or None.
        """
        if self._arm is None:
            return None
        try:
            from airbot.cam_tcp import CamTcpExtrinsic

            pos, ori = self._arm.get_pose()
            ext = CamTcpExtrinsic.from_env()
            d_base = ext.cam_to_base(list(xyz_cam), ori)
            base = [
                float(pos[0]) + float(d_base[0]),
                float(pos[1]) + float(d_base[1]),
                float(pos[2]) + float(d_base[2]),
            ]
            return base, [float(pos[0]), float(pos[1]), float(pos[2])], list(ori)
        except Exception as exc:
            self._log(f"face pose cam→base warn: {exc}")
            return None

    def _snapshot_mouth_face_pose(self, reason: str) -> bool:
        """At mouth-open handoff: store face_xyz + offer_xyz for post-grasp offer."""
        offer_dist = _env_float("AIRBOT_FACE_OFFER_DIST_M", 0.10)
        sample = None
        # Brief retry — depth/UV must be fresh at the last mouth-open frame.
        t0 = time.monotonic()
        while (time.monotonic() - t0) < 0.45:
            sample = self._project_face_uv_depth(
                fresh_s=self._face_pose_snap_fresh_s
            )
            if sample is not None:
                break
            time.sleep(0.05)
        if sample is None:
            with self._lock:
                has_uv = self._face_uv is not None
                has_depth = self._depth_msg is not None
                uv_age = (
                    time.monotonic() - self._face_uv_ts if has_uv else None
                )
            self._log(
                f"MOUTH_FACE_POSE FAIL reason={reason} "
                f"uv={'yes' if has_uv else 'no'} "
                f"depth={'yes' if has_depth else 'no'} "
                f"uv_age={uv_age}"
            )
            self._stored_face_pose = None
            return False

        face = sample["face_xyz"]
        offer = self._offer_xyz_from_face(face, offer_dist)
        wall_ts = time.time()
        pose: dict[str, Any] = {
            "ts": wall_ts,
            "iso": _now_iso(),
            "reason": reason,
            "uv": sample["uv"],
            "uv_lm": sample.get("uv_lm"),
            "z_depth": sample["z_depth"],
            "face_xyz": [float(face[0]), float(face[1]), float(face[2])],
            "offer_xyz": [float(offer[0]), float(offer[1]), float(offer[2])],
            "offer_dist_m": float(offer_dist),
            "depth_wh": sample.get("depth_wh"),
            "uv_age_s": sample.get("uv_age_s"),
        }
        # Best-effort base frame while arm still at idle observation pose.
        for key, cam_pt in (("face_xyz", face), ("offer_xyz", offer)):
            converted = self._cam_point_to_base(cam_pt)
            if converted is not None:
                base, tcp_pos, tcp_ori = converted
                pose[f"{key}_base"] = base
                pose["tcp_pos"] = tcp_pos
                pose["tcp_ori"] = [float(x) for x in tcp_ori]

        with self._lock:
            self._face_xyz = face
            self._stored_face_pose = pose
        try:
            tmp = self._face_pose_path + ".tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(pose, f, indent=2)
            os.replace(tmp, self._face_pose_path)
        except OSError as exc:
            self._log(f"MOUTH_FACE_POSE write warn: {exc}")

        self._log(
            f"MOUTH_FACE_POSE OK {MSG_POSE_STORED} path={self._face_pose_path} "
            f"face=({face[0]:+.3f},{face[1]:+.3f},{face[2]:.3f}) "
            f"offer=({offer[0]:+.3f},{offer[1]:+.3f},{offer[2]:.3f}) "
            f"uv=({sample['uv'][0]:.0f},{sample['uv'][1]:.0f}) "
            f"z={sample['z_depth']:.3f} "
            f"base={'yes' if 'offer_xyz_base' in pose else 'no'}"
        )
        return True

    def _enrich_stored_face_pose_base(self) -> None:
        """Fill offer/face *_base once arm TCP pose is available (still idle)."""
        with self._lock:
            pose = None if self._stored_face_pose is None else dict(self._stored_face_pose)
        if not pose or pose.get("offer_xyz_base"):
            return
        face = pose.get("face_xyz")
        offer = pose.get("offer_xyz")
        if not face or not offer:
            return
        converted_o = self._cam_point_to_base(offer)
        converted_f = self._cam_point_to_base(face)
        if converted_o is None:
            return
        base_o, tcp_pos, tcp_ori = converted_o
        pose["offer_xyz_base"] = base_o
        pose["tcp_pos"] = tcp_pos
        pose["tcp_ori"] = [float(x) for x in tcp_ori]
        if converted_f is not None:
            pose["face_xyz_base"] = converted_f[0]
        with self._lock:
            self._stored_face_pose = pose
        try:
            tmp = self._face_pose_path + ".tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(pose, f, indent=2)
            os.replace(tmp, self._face_pose_path)
            self._log(
                f"MOUTH_FACE_POSE base enriched "
                f"offer_base=({base_o[0]:+.3f},{base_o[1]:+.3f},{base_o[2]:.3f})"
            )
        except OSError as exc:
            self._log(f"MOUTH_FACE_POSE base write warn: {exc}")

    def _get_stored_offer_pose_for_grasp(self) -> Optional[dict[str, Any]]:
        """Load mouth-open stored pose for OFFER_TO_FACE (stale → None)."""
        pose: Optional[dict[str, Any]] = None
        with self._lock:
            if self._stored_face_pose is not None:
                pose = dict(self._stored_face_pose)
        if pose is None:
            try:
                with open(self._face_pose_path, encoding="utf-8") as f:
                    pose = json.load(f)
            except (OSError, json.JSONDecodeError, TypeError) as exc:
                self._log(f"OFFER stored pose load fail: {exc}")
                return None
        if not isinstance(pose, dict):
            return None
        ts = float(pose.get("ts") or 0.0)
        age = time.time() - ts if ts > 0 else 1e9
        if age > self._face_pose_stale_s:
            self._log(
                f"OFFER stored pose STALE age={age:.1f}s "
                f">(>{self._face_pose_stale_s:.0f}s) path={self._face_pose_path}"
            )
            return None
        if not pose.get("offer_xyz") and not pose.get("offer_xyz_base"):
            if pose.get("face_xyz"):
                offer = self._offer_xyz_from_face(
                    pose["face_xyz"],
                    float(pose.get("offer_dist_m") or _env_float("AIRBOT_FACE_OFFER_DIST_M", 0.10)),
                )
                pose["offer_xyz"] = [float(offer[0]), float(offer[1]), float(offer[2])]
            else:
                return None
        pose["age_s"] = float(age)
        with self._lock:
            self._stored_face_pose = pose
            if pose.get("face_xyz"):
                fx = pose["face_xyz"]
                self._face_xyz = (float(fx[0]), float(fx[1]), float(fx[2]))
        self._face_offer_active = True
        self._face_offer_detecting = False
        self._log(
            f"OFFER {MSG_OFFER_FACE} age={age:.1f}s "
            f"offer={pose.get('offer_xyz')} base={pose.get('offer_xyz_base')}"
        )
        return pose

    def _sample_face_cam_xyz(self) -> Optional[tuple[float, float, float]]:
        """Face 3D in camera optical frame via landmarks/ROI UV + Orbbec depth."""
        sample = self._project_face_uv_depth(fresh_s=self._face_lm_fresh_s)
        now = time.monotonic()
        if sample is None:
            with self._lock:
                uv = self._face_uv
                depth = self._depth_msg
                uv_ts = self._face_uv_ts
            if now - self._face_sample_log_t > 1.0:
                self._face_sample_log_t = now
                if uv is None or depth is None:
                    self._log(
                        f"face sample: uv={'yes' if uv else 'no'} "
                        f"depth={'yes' if depth else 'no'}"
                    )
                else:
                    self._log(
                        f"face sample: UV/depth invalid age={now - uv_ts:.2f}s"
                    )
            return None
        xyz = sample["face_xyz"]
        with self._lock:
            self._face_xyz = xyz
        if now - self._face_sample_log_t > 0.8:
            self._face_sample_log_t = now
            u, v = sample["uv"]
            self._log(
                f"face stereo face_xyz=({xyz[0]:+.3f},{xyz[1]:+.3f},{xyz[2]:.3f}) "
                f"uv=({u:.0f},{v:.0f})"
            )
        return xyz

    def _pick_cup(self, dets: list[dict[str, Any]]) -> Optional[dict[str, Any]]:
        """Pick closest cup/bottle: largest bbox area (w*h) among allowed classes."""
        cups: list[dict[str, Any]] = []
        for d in dets:
            if not (
                d["name"].lower() in self.want_names or d["cls"] in self.want_cls_ids
            ):
                continue
            if float(d.get("score", 0.0)) < self.score_th:
                continue
            x0, y0, x1, y1 = d["xyxy"]
            area = max(0.0, float(x1) - float(x0)) * max(0.0, float(y1) - float(y0))
            cups.append({**d, "_area": area})
        if not cups:
            return None
        # Closest ≈ biggest surface in the image.
        best = max(cups, key=lambda d: d["_area"])
        area = float(best.pop("_area"))
        self.get_logger().info(
            f"YOLO pick closest: name={best['name']} score={best['score']:.3f} "
            f"area={area:.0f}px² (n={len(cups)})"
        )
        return best

    def _finish_distance(self, cup: dict[str, Any], bgr: np.ndarray, depth: Image) -> None:
        x0, y0, x1, y1 = cup["xyxy"]
        dw, dh = depth.width, depth.height
        iw, ih = bgr.shape[1], bgr.shape[0]
        sx, sy = dw / float(iw), dh / float(ih)
        z_m = _depth_roi_median_m(
            depth,
            int(x0 * sx), int(y0 * sy), int(x1 * sx), int(y1 * sy),
        )
        if z_m is None:
            self._write_status(
                phase=PHASE_STEREO,
                message="gobelet vu (stéréo) mais profondeur invalide — follow 2D",
                cup_found=True,
                cup_name=cup["name"],
                cup_score=round(cup["score"], 3),
                bbox=[round(x0, 1), round(y0, 1), round(x1, 1), round(y1, 1)],
                img_w=iw,
                img_h=ih,
            )
            self._publish_mjpeg(bgr, [cup], "stereo: depth invalid → 2D follow")
            if self.arm_follow_2d and self.arm_enable:
                self._servo_2d_once(cup, iw, ih)
            return

        uc = 0.5 * (x0 + x1)
        vc = 0.5 * (y0 + y1)
        fx, fy, cx, cy = self.fx, self.fy, self.cx, self.cy
        if abs(iw - 2 * cx) > 80:
            cx = iw / 2.0
            cy = ih / 2.0
        x_m = (uc - cx) * z_m / fx if fx > 1 else 0.0
        y_m = (vc - cy) * z_m / fy if fy > 1 else 0.0
        range_m = math.sqrt(x_m * x_m + y_m * y_m + z_m * z_m)
        disp = (fx * self.baseline_m / z_m) if z_m > 1e-6 else None
        msg = (
            f"frame {self._frame_i} YOLO→stéréo  "
            f"gobelet {cup['score']:.2f}  dist={range_m*100:.0f}cm  "
            f"XYZ=({x_m:+.2f},{y_m:+.2f},{z_m:.2f})m"
        )
        with self._lock:
            # Keep approach/center/grasp/offer if already past found.
            if self._phase not in (
                PHASE_APPROACH,
                PHASE_CENTER,
                PHASE_GRASP,
                PHASE_OFFER_FACE,
            ):
                self._phase = PHASE_FOUND
            if self._found_since is None:
                self._found_since = time.monotonic()
            # Target still visible → do not count toward cup-lost grace.
            self._cup_lost_since = None
            cur_phase = self._phase
        self._set_active_flag(True)
        # Auto-start eye-in-hand approach once we have a stable 3D lock.
        if (
            self.arm_auto_approach
            and cur_phase == PHASE_FOUND
            and range_m > 0.05
        ):
            self._enter_approach()
            with self._lock:
                cur_phase = self._phase
        # Preserve phase-specific FR message during approach/center/grasp/offer.
        if cur_phase == PHASE_APPROACH:
            disp_msg = f"APPROCHE→25cm Z={range_m*100:.0f}cm"
        elif cur_phase == PHASE_CENTER:
            disp_msg = f"CENTRAGE image Z={range_m*100:.0f}cm (servo 2D)"
        elif cur_phase == PHASE_GRASP:
            disp_msg = f"PRISE en cours Z={range_m*100:.0f}cm"
        elif cur_phase == PHASE_OFFER_FACE:
            disp_msg = MSG_OFFER_FACE
        else:
            disp_msg = msg
        payload = {
            "phase": cur_phase,
            "message": disp_msg,
            "cup_found": True,
            "cup_name": cup["name"],
            "cup_score": round(cup["score"], 3),
            "bbox": [round(x0, 1), round(y0, 1), round(x1, 1), round(y1, 1)],
            "img_w": iw,
            "img_h": ih,
            "distance_m": round(range_m, 3),
            "distance_cm": round(range_m * 100.0, 1),
            "x_m": round(x_m, 3),
            "y_m": round(y_m, 3),
            "z_m": round(z_m, 3),
            "disparity_px": None if disp is None else round(disp, 2),
            "fx": fx,
            "baseline_m": self.baseline_m,
        }
        self._last_distance = dict(payload)
        self._write_status(**payload)
        # Draw all YOLO boxes; distance label uses the selected cup.
        title = f"YOLO+depth  score={cup['score']:.2f}"
        if cur_phase == PHASE_APPROACH:
            title = f"APPROCHE→25cm Z={range_m*100:.0f}cm"
        elif cur_phase == PHASE_CENTER:
            title = f"CENTRAGE Z={range_m*100:.0f}cm"
        elif cur_phase == PHASE_GRASP:
            title = f"PRISE Z={range_m*100:.0f}cm"
        elif cur_phase == PHASE_OFFER_FACE:
            title = MSG_OFFER_FACE
        self._publish_mjpeg(
            bgr,
            self._last_dets or [cup],
            title,
            distance_cm=range_m * 100.0,
        )
        if self._frame_i % 15 == 0:
            self._log(msg)
        # APPROACH: coupled 2D+depth (FOV-gated Z).
        # CENTER: keep refreshing stereo; re-APPROACH if Z drifts out of band.
        if cur_phase == PHASE_APPROACH and self._servo is not None and self._arm is not None:
            if self.arm_follow_only and self.arm_follow_2d:
                self._servo_2d_once(cup, iw, ih)
            else:
                self._servo_once(
                    x_m, y_m, range_m, u=uc, v=vc, iw=float(iw), ih=float(ih)
                )
        elif cur_phase == PHASE_CENTER and self._servo is not None and self._arm is not None:
            if abs(range_m - self.grasp_z_m) > self.grasp_z_tol:
                self._log(
                    f"CENTER Z drift stereo_Z={range_m:.3f} target_Z={self.grasp_z_m:.3f} "
                    f"tol=±{self.grasp_z_tol:.3f} height_err={y_m:+.3f} → re-APPROACH"
                )
                self._reenter_approach_for_z(
                    f"Z_out_of_band(stereo_Z={range_m:.3f})"
                )
            else:
                self._servo_2d_once(cup, iw, ih)

    def _mark_infer_busy(self) -> None:
        self._infer_busy = True
        self._infer_busy_since = time.monotonic()

    def _clear_infer_busy(self) -> None:
        self._infer_busy = False
        self._infer_busy_since = None

    def _tick_infer(self) -> None:
        with self._lock:
            phase = self._phase
            mono = None if self._mono_bgr is None else self._mono_bgr.copy()
            left = None if self._left_bgr is None else self._left_bgr.copy()
            depth = self._depth_msg
            since = self._seek_since
            stereo_since = self._stereo_since

        # Prevent a hung YOLO/arm call from freezing the follow loop forever.
        if (
            self._infer_busy
            and self._infer_busy_since is not None
            and (time.monotonic() - self._infer_busy_since) > 3.0
        ):
            self._log("infer_busy watchdog — reset after 3s")
            self._clear_infer_busy()

        if phase == PHASE_ERROR:
            return
        if phase == PHASE_IDLE:
            # Strict scenario: wait for mouth-open alert before any YOLO/depth.
            if left is not None:
                if self._frame_i % 15 == 0:
                    self._write_status(
                        phase=PHASE_IDLE,
                        message=MSG_IDLE_MOUTH,
                        cup_found=False,
                        img_w=left.shape[1],
                        img_h=left.shape[0],
                        mjpeg_url=f":{self.mjpeg_port}/",
                    )
                self._frame_i += 1
                self._publish_mjpeg(left, [], f"IDLE — {MSG_IDLE_MOUTH}")
            return
        if self._demo_done:
            return

        # Post-grasp offer_face: stored mouth pose only (no live re-detect).
        if phase == PHASE_OFFER_FACE or (
            phase == PHASE_GRASP and self._face_offer_active
        ):
            self._frame_i += 1
            if left is not None:
                dist_cm = None
                with self._lock:
                    fx = self._face_xyz
                    if (
                        fx is None
                        and self._stored_face_pose
                        and self._stored_face_pose.get("face_xyz")
                    ):
                        fx = tuple(self._stored_face_pose["face_xyz"])
                if fx is not None:
                    dist_cm = float(fx[2]) * 100.0
                title = f"{MSG_OFFER_FACE} — hold" if fx is not None else MSG_OFFER_FACE
                self._publish_mjpeg(left, [], title, distance_cm=dist_cm)
            return

        if not self._ensure_yolo() or self._yolo is None:
            return

        self._frame_i += 1
        if self._frame_i % self.infer_every != 0:
            return

        if phase == PHASE_GRASP:
            # Grasp runs in its own thread; publish MJPEG + optional YOLO watch
            # for UI only — FOV loss no longer aborts ADVANCE (full push→CLOSE).
            if left is not None:
                dist_cm = None
                if self._last_distance.get("distance_cm") is not None:
                    try:
                        dist_cm = float(self._last_distance["distance_cm"])
                    except (TypeError, ValueError):
                        dist_cm = None
                title = "PRISE en cours…"
                if self._grasp_need_visual and self._grasp_visual_lost:
                    title = "PRISE — vision perdue (push continue)"
                self._publish_mjpeg(
                    left, list(self._last_dets), title, distance_cm=dist_cm
                )
                if (
                    self._grasp_need_visual
                    and not self._infer_busy
                    and self._yolo is not None
                ):
                    self._mark_infer_busy()
                    threading.Thread(
                        target=self._yolo_grasp_watch_frame,
                        args=(left.copy(),),
                        daemon=True,
                        name="yolo-grasp-watch",
                    ).start()
            return

        if phase == PHASE_CENTER:
            # Prefer stereo+depth so Z/height stay live during CENTER (gate PRISE).
            frame = left if left is not None else mono
            if frame is not None:
                dist_cm = None
                if self._last_distance.get("distance_cm") is not None:
                    try:
                        dist_cm = float(self._last_distance["distance_cm"])
                    except (TypeError, ValueError):
                        dist_cm = None
                title = (
                    f"CENTRAGE+stéréo Z={dist_cm:.0f}cm"
                    if dist_cm is not None
                    else "CENTRAGE image (2D)"
                )
                self._publish_mjpeg(
                    frame,
                    list(self._last_dets),
                    title,
                    distance_cm=dist_cm,
                )
            if depth is not None and left is not None and not self._infer_busy:
                self._mark_infer_busy()
                threading.Thread(
                    target=self._stereo_yolo_distance_frame,
                    args=(left.copy(), depth, stereo_since),
                    daemon=True,
                    name="yolo-center-stereo",
                ).start()
            elif self.arm_follow_2d and frame is not None and not self._infer_busy:
                self._mark_infer_busy()
                threading.Thread(
                    target=self._yolo_follow_2d_frame,
                    args=(frame.copy(),),
                    daemon=True,
                    name="yolo-center-2d",
                ).start()
            return

        if phase == PHASE_APPROACH:
            # Continue YOLO (+depth when available) so servo tracks the cup to 25 cm.
            frame = left if left is not None else mono
            if frame is not None:
                dist_cm = None
                if self._last_distance.get("distance_cm") is not None:
                    try:
                        dist_cm = float(self._last_distance["distance_cm"])
                    except (TypeError, ValueError):
                        dist_cm = None
                title = (
                    "FOLLOW 2D (pas de profondeur — pas de prise auto)"
                    if (self.arm_follow_only or depth is None)
                    else "APPROCHE→25cm eye-in-hand"
                )
                self._publish_mjpeg(
                    frame,
                    list(self._last_dets),
                    title,
                    distance_cm=dist_cm,
                )
            # Prefer live 2D bbox tracking when follow-only or depth missing.
            # Fallback sans profondeur: suivi 2D only — pas de GRASP (Z inconnu).
            # Never jog on stale XYZ without a fresh YOLO hit (FOV lock).
            if (
                self.arm_follow_2d
                and (self.arm_follow_only or depth is None)
                and frame is not None
                and not self._infer_busy
            ):
                if depth is None and self._frame_i % 30 == 0:
                    self._log(
                        "APPROACH fallback: profondeur absente → suivi 2D "
                        "(prise auto nécessite Z≈25 cm stéréo/Gemini)"
                    )
                self._mark_infer_busy()
                threading.Thread(
                    target=self._yolo_follow_2d_frame,
                    args=(frame.copy(),),
                    daemon=True,
                    name="yolo-follow-2d",
                ).start()
                return
            if depth is not None and left is not None and not self._infer_busy:
                self._mark_infer_busy()
                threading.Thread(
                    target=self._stereo_yolo_distance_frame,
                    args=(left.copy(), depth, stereo_since),
                    daemon=True,
                    name="yolo-approach",
                ).start()
            return

        # Stereo/found: keep MJPEG paced by the timer; YOLO+depth runs async.
        if phase in (PHASE_STEREO, PHASE_FOUND):
            waited = (
                0.0 if stereo_since is None else (time.monotonic() - stereo_since)
            )
            if left is None:
                self._write_status(
                    phase=PHASE_STEREO if phase == PHASE_STEREO else phase,
                    message=f"Gemini: attente color ({waited:.0f}s)",
                    cup_found=bool(self._last_cup),
                    cup_name=(self._last_cup or {}).get("name"),
                    cup_score=(self._last_cup or {}).get("score"),
                    bbox=(self._last_cup or {}).get("xyxy"),
                )
                return
            dist_cm = None
            if self._last_distance.get("distance_cm") is not None:
                try:
                    dist_cm = float(self._last_distance["distance_cm"])
                except (TypeError, ValueError):
                    dist_cm = None
            title = (
                f"YOLO+depth {dist_cm:.0f}cm"
                if dist_cm is not None
                else "YOLO+depth — mesure…"
            )
            self._publish_mjpeg(
                left, list(self._last_dets), title, distance_cm=dist_cm
            )
            if depth is None:
                if self.allow_demo and waited >= self.stereo_wait_s:
                    self._publish_demo_distance(
                        f"no stereo frames after {waited:.0f}s"
                    )
                return
            if self._infer_busy:
                return
            self._mark_infer_busy()
            # Pair the same color+depth snapshot for one YOLO→distance pass.
            depth_snap = depth
            threading.Thread(
                target=self._stereo_yolo_distance_frame,
                args=(left.copy(), depth_snap, stereo_since),
                daemon=True,
                name="yolo-stereo",
            ).start()
            return

        if phase == PHASE_YOLO:
            if self._yolo_loading:
                return
            # Prefer Gemini color (USB always up); Face /image is optional.
            frame = left if left is not None else mono
            src = "Gemini" if left is not None else ("Face" if mono is not None else None)
            if frame is None:
                waited = 0.0 if since is None else (time.monotonic() - since)
                self._write_status(
                    phase=PHASE_YOLO,
                    message=f"YOLO ACTIF — attente image Gemini ({waited:.0f}s)",
                    cup_found=False,
                    mjpeg_url=f":{self.mjpeg_port}/",
                )
                return
            # Live preview every tick (camera keeps updating via _cg_sensor).
            title = f"YOLO ACTIF ({src}) — cherche gobelet"
            self._publish_mjpeg(frame, list(self._last_dets), title)
            if self._infer_busy:
                return
            self._mark_infer_busy()
            threading.Thread(
                target=self._yolo_seek_once,
                args=(frame.copy(), src, since),
                daemon=True,
                name="yolo-seek",
            ).start()
            return

    def _yolo_grasp_watch_frame(self, frame: np.ndarray) -> None:
        """During OPEN/ADVANCE: log FOV loss for UI — do NOT abort the push."""
        try:
            if not self._grasp_need_visual:
                return
            with self._yolo_lock:
                yolo = self._yolo
                if yolo is None:
                    return
                dets = yolo.detect(frame)
            self._last_dets = dets
            cup = self._pick_cup(dets)
            if cup is None:
                self._miss_frames += 1
                if self._miss_frames >= self.lost_hold_frames:
                    if not self._grasp_visual_lost:
                        self._log(
                            f"grasp visual lost ({self._miss_frames} frames) — "
                            f"push continues (no FOV abort)"
                        )
                    self._grasp_visual_lost = True
                    self._write_status(
                        phase=PHASE_GRASP,
                        message=(
                            f"PRISE — vision perdue "
                            f"({self._miss_frames} frames, push continue)"
                        ),
                        cup_found=False,
                        img_w=frame.shape[1],
                        img_h=frame.shape[0],
                    )
                return
            self._miss_frames = 0
            self._grasp_visual_lost = False
            self._last_cup = cup
        except Exception as exc:
            self.get_logger().warn(f"grasp_watch: {exc}")
        finally:
            self._clear_infer_busy()

    def _yolo_follow_2d_frame(self, frame: np.ndarray) -> None:
        """YOLO + 2D visual follow (APPROACH sans profondeur, ou CENTER_IN_IMAGE)."""
        try:
            with self._lock:
                ph = self._phase
            with self._yolo_lock:
                yolo = self._yolo
                if yolo is None:
                    return
                dets = yolo.detect(frame)
            self._last_dets = dets
            cup = self._pick_cup(dets)
            if cup is None:
                with self._lock:
                    ph = self._phase
                tag = "CENTRAGE" if ph == PHASE_CENTER else "FOLLOW 2D"
                self._publish_mjpeg(frame, dets, f"{tag} — cible perdue HOLD")
                self._on_cup_lost_servo(
                    ph if ph in (PHASE_APPROACH, PHASE_CENTER) else PHASE_APPROACH,
                    tag,
                )
                return
            with self._lock:
                self._last_cup = cup
                ph = self._phase
            tag = "CENTRAGE" if ph == PHASE_CENTER else "FOLLOW 2D"
            self._publish_mjpeg(
                frame,
                dets,
                f"{tag} {cup['name']} {cup['score']:.2f}",
            )
            self._servo_2d_once(cup, frame.shape[1], frame.shape[0])
            if self._frame_i % 8 == 0:
                self._log(
                    f"{tag} {cup['name']} score={cup['score']:.2f} "
                    f"bbox={cup['xyxy']}"
                )
        except Exception as exc:
            self.get_logger().warn(f"follow_2d: {exc}")
        finally:
            self._clear_infer_busy()

    def _yolo_seek_once(
        self, frame: np.ndarray, src: str, since: Optional[float]
    ) -> None:
        """Run one YOLO pass off the ROS timer so camera callbacks stay live."""
        try:
            try:
                with self._yolo_lock:
                    yolo = self._yolo
                    if yolo is None:
                        return
                    dets = yolo.detect(frame)
            except Exception as e:
                self.get_logger().warn(f"yolo {src} error: {e}")
                return
            with self._lock:
                if self._phase != PHASE_YOLO:
                    return
            self._last_dets = dets
            if not self._latency_logged_infer:
                self._latency_logged_infer = True
                self._log_latency("first_yolo_frame")
            cup = self._pick_cup(dets)
            names = ", ".join(
                f"{d['name']}:{d['score']:.2f}" for d in dets[:5]
            ) or "aucun"
            now = time.monotonic()
            if now - self._last_seek_log > 2.0:
                self._last_seek_log = now
                waited = 0.0 if since is None else (now - since)
                self._log(f"YOLO seek {waited:.0f}s src={src} dets=[{names}]")
            title = f"YOLO ACTIF ({src}) — cherche gobelet"
            if cup is None:
                self._cup_hits = 0
                self._write_status(
                    phase=PHASE_YOLO,
                    message=f"YOLO ACTIF ({src}) — pas de gobelet (vu: {names})",
                    cup_found=False,
                    img_w=frame.shape[1],
                    img_h=frame.shape[0],
                    mjpeg_url=f":{self.mjpeg_port}/",
                )
                self._publish_mjpeg(frame, dets, title)
                return

            # Locked a cup/bottle/wineglass — keep seeking window alive.
            with self._lock:
                self._seek_since = time.monotonic()
            self._cup_hits += 1
            x0, y0, x1, y1 = cup["xyxy"]
            self._write_status(
                phase=PHASE_YOLO,
                message=(
                    f"YOLO ACTIF ({src}) {cup['name']} {cup['score']:.2f} "
                    f"({self._cup_hits}/{self.cup_confirm_n}) → profondeur"
                ),
                cup_found=True,
                cup_name=cup["name"],
                cup_score=round(cup["score"], 3),
                bbox=[round(x0, 1), round(y0, 1), round(x1, 1), round(y1, 1)],
                img_w=frame.shape[1],
                img_h=frame.shape[0],
                mjpeg_url=f":{self.mjpeg_port}/",
            )
            self._publish_mjpeg(
                frame, dets, f"YOLO({src}) {cup['name']} {cup['score']:.2f}"
            )
            # Start arm follow as soon as cup is confirmed (2D), then depth if available.
            if self._cup_hits >= self.cup_confirm_n:
                if self.arm_follow_2d and self.arm_enable:
                    self._servo_2d_once(cup, frame.shape[1], frame.shape[0])
                if self.auto_start_stereo:
                    self._enter_stereo(cup, frame.shape[1], frame.shape[0])
                elif self.arm_follow_2d and self.arm_enable:
                    # Pure 2D follow mode — stay on YOLO frames.
                    with self._lock:
                        if self._phase == PHASE_YOLO:
                            self._phase = PHASE_APPROACH
                            self._approach_since = time.monotonic()
        finally:
            self._clear_infer_busy()

    def _stereo_yolo_distance_frame(
        self,
        left: Optional[np.ndarray],
        depth: Optional[Image],
        stereo_since: Optional[float],
    ) -> None:
        """Async YOLO+depth on a paired color/depth snapshot (timer stays free)."""
        try:
            with self._lock:
                # CENTER must run here too — otherwise depth+left ticks no-op for
                # ~90s then center_timeout kills the flux (looks like YOLO crash).
                if self._phase not in (
                    PHASE_STEREO,
                    PHASE_FOUND,
                    PHASE_APPROACH,
                    PHASE_CENTER,
                ):
                    return
            if left is None or depth is None:
                return
            try:
                with self._yolo_lock:
                    yolo = self._yolo
                    if yolo is None:
                        return
                    dets = yolo.detect(left)
            except Exception as e:
                self.get_logger().warn(f"yolo gemini frame error: {e}")
                return
            with self._lock:
                if self._phase not in (
                    PHASE_STEREO,
                    PHASE_FOUND,
                    PHASE_APPROACH,
                    PHASE_CENTER,
                ):
                    return
            self._last_dets = dets
            cup = self._pick_cup(dets)
            if cup is None:
                with self._lock:
                    ph = self._phase
                    if self._cup_lost_since is None:
                        self._cup_lost_since = time.monotonic()
                    lost_for = time.monotonic() - self._cup_lost_since
                # During approach/center: HOLD / optional reverse — never jog on stale XYZ.
                if ph in (PHASE_APPROACH, PHASE_CENTER):
                    tag = "CENTRAGE" if ph == PHASE_CENTER else "APPROCHE"
                    self._publish_mjpeg(
                        left, dets, f"{tag} — cible perdue HOLD"
                    )
                    self._on_cup_lost_servo(ph, tag)
                    return
                keep = dict(self._last_distance) if self._last_distance else {}
                keep.update(
                    {
                        "phase": (
                            PHASE_FOUND if self._last_distance else PHASE_STEREO
                        ),
                        "message": (
                            f"frame {self._frame_i}: YOLO sans gobelet "
                            f"(th={self.score_th:.2f}) — dernière dist gardée "
                            f"(perdu {lost_for:.0f}s/{self.found_hold_s:.0f}s)"
                            if self._last_distance
                            else (
                                f"frame {self._frame_i}: YOLO sans gobelet "
                                f"(th={self.score_th:.2f}) "
                                f"(perdu {lost_for:.0f}s/{self.found_hold_s:.0f}s)"
                            )
                        ),
                        "cup_found": False,
                        "img_w": left.shape[1],
                        "img_h": left.shape[0],
                    }
                )
                self._write_status(**keep)
                self._publish_mjpeg(
                    left, dets, f"YOLO miss th={self.score_th:.2f}"
                )
                return

            # Same Gemini snapshot: YOLO bbox on color + depth ROI.
            self._finish_distance(cup, left, depth)
        finally:
            self._clear_infer_busy()


def main() -> None:
    rclpy.init()
    node = CupStereoDistance()
    # Multi-threaded: Orbbec callbacks must not starve YOLO timers.
    # 4 threads: sensor + logic groups; 6 burned idle CPU under Orbbec flood.
    executor = MultiThreadedExecutor(num_threads=4)
    executor.add_node(node)
    try:
        executor.spin()
    except KeyboardInterrupt:
        pass
    finally:
        node._set_active_flag(False)
        if node._httpd is not None:
            try:
                node._httpd.shutdown()
            except Exception:
                pass
        executor.shutdown()
        node.destroy_node()
        if rclpy.ok():
            rclpy.shutdown()


if __name__ == "__main__":
    main()
