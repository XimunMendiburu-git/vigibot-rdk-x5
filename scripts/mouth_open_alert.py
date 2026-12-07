#!/usr/bin/env python3
"""
Mouth open/closed detector from TROS 106-pt face landmarks.

Subscribes: /hobot_face_landmarks_detection (ai_msgs/PerceptionTargets)
Publishes:  /mouth_open_alert (std_msgs/Bool)  — True when mouth stayed open > HOLD_S
Also:       /mouth_open_state (std_msgs/String) — human-readable status
Flag file:  /tmp/mouth_open_alert.flag when alert asserts (removed on reset)

HTTP status (for Face Landmarks browser overlay):
  GET /status     → JSON {alert, open, held_s, hold_s, ratio, state, ...}
  GET /overlay.js → injects DETECTED / UNDETECTED overlay into the video page
  GET|POST /restart → spawn ui_restart_pipeline.sh (Face+mouth+cup)
  GET /           → tiny debug page

106-point model (faceLandmark106pts / InsightFace-style):
  0-32   face contour
  33-42  left eyebrow   43-50 right eyebrow
  51-57  nose bridge/tip region
  58-65  nose lower     66-73 left eye   74-83 right eye
  84-95  outer mouth    96-103 inner mouth
  104-105 pupils

Mouth indices used:
  outer corners : 84 (L), 90 (R)
  outer mid lip : 87 (upper), 93 (lower)
  inner mid lip : 98 (upper), 102 (lower)

Ratio = (0.6*inner_h + 0.4*outer_h) / mouth_width.
Env tunables:
  MOUTH_OPEN_THRESH   default 0.22   (assert open when ratio >= — soft / slight opens)
  MOUTH_CLOSE_THRESH  default 0.14   (hysteresis close when ratio <=)
  MOUTH_OPEN_CONFIRM_N default 1     (good open samples before bout starts)
  MOUTH_HOLD_S        default 0.0    (wall-clock open seconds before alert; 0 = first open sample)
  MOUTH_GAP_GRACE_S   default 0.60   (tolerate brief missing/bad/closed; clock keeps running)
  MOUTH_HANDOFF_MAX_S default 180    (only if cup never starts; ignored while YOLO busy)
  MOUTH_FLUX_TRACE    default /tmp/yolo_flux_trace.log
  MOUTH_TOPIC_IN      default /hobot_face_landmarks_detection
  MOUTH_TOPIC_ALERT   default /mouth_open_alert
  MOUTH_TOPIC_STATE   default /mouth_open_state
  MOUTH_FLAG_PATH     default /tmp/mouth_open_alert.flag
  MOUTH_LOG_PATH      default /tmp/mouth_open_alert.log
  MOUTH_HTTP_PORT     default 8011   (0 disables HTTP status server)
  MOUTH_STATUS_JSON   default /tmp/mouth_open_status.json
"""
from __future__ import annotations

import json
import math
import os
import subprocess
import threading
import time
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any
from urllib.parse import urlparse

_RESTART_LOCK = threading.Lock()
_RESTART_TS = 0.0

import rclpy
from rclpy.node import Node
from std_msgs.msg import Bool, String
from ai_msgs.msg import PerceptionTargets

# --- 106-pt mouth indices ---
IDX_OUTER_L, IDX_OUTER_R = 84, 90
IDX_OUTER_UP, IDX_OUTER_LO = 87, 93
IDX_INNER_UP, IDX_INNER_LO = 98, 102

# Shared latest status for HTTP /status (updated by ROS callback)
_STATUS_LOCK = threading.Lock()
_STATUS: dict[str, Any] = {
    "alert": False,
    "open": False,
    "accumulating": False,
    "held_s": 0.0,
    "held_wall_s": 0.0,
    "hold_s": 0.0,
    "gaps_tolerated": 0,
    "ratio": None,
    "state": "starting",
    "ts": time.time(),
    # Optional cup-seek fields (merged from /tmp/cup_seek_status.json)
    "cup_phase": None,
    "cup_found": False,
    "cup_distance_m": None,
    "cup_distance_cm": None,
    "cup_xyz_m": None,
    "cup_message": None,
    "cup_bbox": None,
    "cup_img_w": None,
    "cup_img_h": None,
    "cup_mjpeg_url": None,
    "flux_event": None,
    "flux_kill_reason": None,
}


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


def _dist(a, b) -> float:
    return math.hypot(a.x - b.x, a.y - b.y)


def _face_geometry_ok(pts) -> bool:
    """Reject collapsed / off-screen / tiny faces that yield false mouth ratios."""
    if len(pts) < 106:
        return False
    xs = [float(p.x) for p in pts]
    ys = [float(p.y) for p in pts]
    span_x = max(xs) - min(xs)
    span_y = max(ys) - min(ys)
    # Degenerate: all points on a line / tiny blob (common when ROI is wrong).
    if span_x < 18.0 or span_y < 22.0:
        return False
    mouth_w = _dist(pts[IDX_OUTER_L], pts[IDX_OUTER_R])
    if mouth_w < 8.0 or mouth_w > 220.0:
        return False
    # Eyes roughly horizontal and present.
    eye_l = pts[66]
    eye_r = pts[74]
    eye_w = abs(float(eye_r.x) - float(eye_l.x))
    if eye_w < 8.0:
        return False
    return True


def mouth_ratio(pts) -> float | None:
    """Return opening ratio or None if points missing/degenerate."""
    need = max(IDX_OUTER_L, IDX_OUTER_R, IDX_OUTER_UP, IDX_OUTER_LO, IDX_INNER_UP, IDX_INNER_LO)
    if len(pts) <= need:
        return None
    if not _face_geometry_ok(pts):
        return None
    width = _dist(pts[IDX_OUTER_L], pts[IDX_OUTER_R])
    if width < 8.0:
        return None
    outer_h = _dist(pts[IDX_OUTER_UP], pts[IDX_OUTER_LO])
    inner_h = _dist(pts[IDX_INNER_UP], pts[IDX_INNER_LO])
    # Prefer inner lip gap (true opening); outer only stabilizes.
    height = 0.75 * inner_h + 0.25 * outer_h
    ratio = height / width
    # Sanity: real mouths rarely exceed ~1.0; collapsed kps explode this.
    if ratio < 0.0 or ratio > 1.2:
        return None
    return ratio


def _set_status(**kwargs: Any) -> None:
    with _STATUS_LOCK:
        _STATUS.update(kwargs)
        _STATUS["ts"] = time.time()


def _get_status() -> dict[str, Any]:
    with _STATUS_LOCK:
        return dict(_STATUS)


OVERLAY_JS = r"""
(function () {
  if (window.__mouthOpenOverlayLoaded) return;
  window.__mouthOpenOverlayLoaded = true;

  var PORT = %PORT%;
  var host = (location.hostname || "127.0.0.1");
  var STATUS_URL = "http://" + host + ":" + PORT + "/status";
  var RESTART_URL = "http://" + host + ":" + PORT + "/restart";
  var POLL_MS = 250;
  var restarting = false;

  var style = document.createElement("style");
  style.textContent = [
    "#mouth-open-overlay{position:fixed;left:0;right:0;top:12px;z-index:2147483647;",
    "pointer-events:none;font-family:Arial,Helvetica,sans-serif;display:flex;",
    "justify-content:center;align-items:flex-start;box-sizing:border-box;",
    "padding:0 16px;}",
    "#mouth-open-overlay .badge{min-width:min(86vw,420px);text-align:center;",
    "padding:14px 22px 12px;border-radius:14px;box-sizing:border-box;",
    "border:2px solid transparent;box-shadow:0 8px 28px rgba(0,0,0,.35);",
    "text-shadow:0 1px 2px rgba(0,0,0,.35);letter-spacing:.06em;}",
    "#mouth-open-overlay.detected .badge{background:rgba(12,120,55,.90);",
    "border-color:rgba(120,255,170,.85);color:#f3fff6;}",
    "#mouth-open-overlay.undetected .badge{background:rgba(35,42,52,.88);",
    "border-color:rgba(170,180,195,.55);color:#d7dde6;}",
    "#mouth-open-overlay.alert .badge{background:rgba(160,20,20,.92);",
    "border-color:rgba(255,150,150,.9);color:#fff;",
    "animation:mouthPulse .7s ease-in-out infinite alternate;}",
    "#mouth-open-overlay .logo{font-size:clamp(26px,4.6vw,48px);font-weight:900;",
    "line-height:1.05;text-transform:uppercase;}",
    "#mouth-open-overlay .sub{font-size:clamp(13px,2vw,18px);font-weight:700;",
    "margin-top:6px;opacity:.95;letter-spacing:.02em;}",
    "#mouth-open-overlay .meta{font-size:12px;margin-top:5px;opacity:.82;font-weight:600;",
    "letter-spacing:0;text-transform:none;}",
    "#mouth-open-overlay .actions{margin-top:10px;pointer-events:auto;}",
    "#mouth-open-overlay .btn-restart{cursor:pointer;border:0;border-radius:10px;",
    "padding:8px 14px;font:700 13px/1.2 Arial,Helvetica,sans-serif;",
    "letter-spacing:.04em;text-transform:uppercase;",
    "background:#f0f3f7;color:#1a2330;box-shadow:0 2px 8px rgba(0,0,0,.25);}",
    "#mouth-open-overlay .btn-restart:disabled{opacity:.65;cursor:wait;}",
    "#mouth-open-overlay .restart-hint{margin-top:6px;font-size:11px;opacity:.85;",
    "font-weight:600;letter-spacing:0;text-transform:none;}",
    "#mouth-open-overlay .dist{margin-top:8px;font-size:clamp(28px,6vw,56px);",
    "font-weight:900;line-height:1;letter-spacing:.02em;display:none;}",
    "#mouth-yolo-stage{position:fixed;inset:0;z-index:2147483645;background:#000;",
    "display:none;align-items:center;justify-content:center;}",
    "#mouth-yolo-stage.active{display:flex;}",
    "#mouth-yolo-stage img,#mouth-yolo-stage canvas{max-width:100%;max-height:100%;",
    "width:auto;height:auto;object-fit:contain;background:#000;}",
    "#mouth-yolo-stage .stage-hint{position:absolute;left:12px;bottom:12px;",
    "padding:6px 10px;border-radius:8px;background:rgba(0,0,0,.65);color:#d7ffe6;",
    "font:700 12px/1.2 Arial,sans-serif;letter-spacing:.04em;text-transform:uppercase;}",
    "#mouth-yolo-panel{position:fixed;right:12px;bottom:12px;z-index:2147483646;",
    "width:min(42vw,420px);background:rgba(8,12,18,.92);border:2px solid #2ee66a;",
    "border-radius:12px;overflow:hidden;box-shadow:0 10px 28px rgba(0,0,0,.45);",
    "display:none;pointer-events:none;}",
    "#mouth-yolo-panel .hdr{padding:8px 10px;font:700 12px/1.2 Arial,sans-serif;",
    "color:#d7ffe6;text-transform:uppercase;letter-spacing:.04em;}",
    "#mouth-yolo-panel img{display:block;width:100%;background:#000;min-height:120px;}",
    "@keyframes mouthPulse{from{opacity:.9;transform:scale(1)}to{opacity:1;transform:scale(1.02)}}"
  ].join("");
  document.head.appendChild(style);

  var el = document.createElement("div");
  el.id = "mouth-open-overlay";
  el.innerHTML =
    '<div class="badge">' +
    '<div class="logo"></div>' +
    '<div class="sub"></div>' +
    '<div class="dist"></div>' +
    '<div class="meta"></div>' +
    '<div class="actions"><button type="button" class="btn-restart">Relancer</button>' +
    '<div class="restart-hint"></div></div>' +
    "</div>";
  document.body.appendChild(el);

  // Full-bleed YOLO stage replaces the frozen Face websocket when cup owns the scene.
  var yoloStage = document.createElement("div");
  yoloStage.id = "mouth-yolo-stage";
  yoloStage.innerHTML =
    '<img id="mouth-yolo-main" alt="YOLO live" />' +
    '<div class="stage-hint">Flux YOLO :8012</div>';
  document.body.appendChild(yoloStage);
  var yoloMain = yoloStage.querySelector("#mouth-yolo-main");
  var yoloStageOn = false;
  var yoloStreamMode = "none"; // mjpeg | poll
  var yoloPollTimer = null;

  var yoloPanel = document.createElement("div");
  yoloPanel.id = "mouth-yolo-panel";
  yoloPanel.innerHTML =
    '<div class="hdr">Aperçu YOLO (secours)</div>' +
    '<canvas id="mouth-yolo-cv" style="display:block;width:100%;background:#000;min-height:120px"></canvas>' +
    '<div class="row" style="display:flex;gap:6px;padding:6px 8px;flex-wrap:wrap;pointer-events:auto">' +
    '<button type="button" id="mouth-yolo-open">Ouvrir :8012</button>' +
    '</div>';
  document.body.appendChild(yoloPanel);
  var yoloCv = yoloPanel.querySelector("#mouth-yolo-cv");
  var yoloCtx = yoloCv.getContext("2d");

  var logo = el.querySelector(".logo");
  var sub = el.querySelector(".sub");
  var distEl = el.querySelector(".dist");
  var meta = el.querySelector(".meta");
  var btnRestart = el.querySelector(".btn-restart");
  var restartHint = el.querySelector(".restart-hint");

  function isYoloUiNode(n) {
    if (!n || !n.id) return false;
    return n.id === "mouth-yolo-main" || n.id === "mouth-yolo-cv" ||
      n.id === "mouth-yolo-main-cv";
  }

  function hideNativeFaceVideo(hide) {
    var nodes = document.querySelectorAll("canvas, video, img");
    for (var i = 0; i < nodes.length; i++) {
      var n = nodes[i];
      if (isYoloUiNode(n)) continue;
      if (yoloStage.contains(n) || yoloPanel.contains(n) || el.contains(n)) continue;
      if (hide) {
        if (n.dataset.mouthPrevVis === undefined) {
          n.dataset.mouthPrevVis = n.style.visibility || "";
        }
        n.style.visibility = "hidden";
      } else if (n.dataset.mouthPrevVis !== undefined) {
        n.style.visibility = n.dataset.mouthPrevVis;
        delete n.dataset.mouthPrevVis;
      }
    }
  }

  var yoloFetchBusy = false;
  function ensureYoloCanvas() {
    var c = document.getElementById("mouth-yolo-main-cv");
    if (!c) {
      c = document.createElement("canvas");
      c.id = "mouth-yolo-main-cv";
      c.style.cssText = "max-width:100%;max-height:100%;width:auto;height:auto;background:#000;";
      if (yoloMain) yoloMain.style.display = "none";
      yoloStage.insertBefore(c, yoloStage.firstChild);
    }
    return c;
  }

  function pullYoloFrame() {
    if (!yoloStageOn && yoloPanel.style.display === "none") return;
    if (yoloFetchBusy) return;
    yoloFetchBusy = true;
    fetch("http://" + host + ":8012/snapshot.jpg?ts=" + Date.now(), { cache: "no-store" })
      .then(function (r) { if (!r.ok) throw new Error("no frame"); return r.blob(); })
      .then(function (blob) { return createImageBitmap(blob); })
      .then(function (bmp) {
        if (yoloStageOn) {
          var c = ensureYoloCanvas();
          if (c.width !== bmp.width || c.height !== bmp.height) {
            c.width = bmp.width;
            c.height = bmp.height;
          }
          c.getContext("2d").drawImage(bmp, 0, 0);
        }
        if (yoloCv && yoloPanel.style.display !== "none") {
          if (yoloCv.width !== bmp.width || yoloCv.height !== bmp.height) {
            yoloCv.width = bmp.width;
            yoloCv.height = bmp.height;
          }
          yoloCtx.drawImage(bmp, 0, 0);
        }
        bmp.close();
      })
      .catch(function () {})
      .then(function () { yoloFetchBusy = false; });
  }

  function startYoloPoll() {
    // Always poll snapshots — multipart MJPEG in <img> cross-port freezes on frame 1.
    yoloStreamMode = "poll";
    if (yoloMain) {
      try { yoloMain.removeAttribute("src"); } catch (e) {}
      yoloMain.style.display = "none";
    }
    ensureYoloCanvas();
    if (yoloPollTimer) {
      clearInterval(yoloPollTimer);
      yoloPollTimer = null;
    }
    yoloPollTimer = setInterval(pullYoloFrame, 100);
    pullYoloFrame();
  }

  function stopYoloStream() {
    yoloStreamMode = "none";
    if (yoloMain) {
      try { yoloMain.removeAttribute("src"); } catch (e) {}
      yoloMain.onload = null;
      yoloMain.onerror = null;
    }
    var dead = document.getElementById("mouth-yolo-main-cv");
    if (dead) dead.remove();
    if (yoloPollTimer) {
      clearInterval(yoloPollTimer);
      yoloPollTimer = null;
    }
    yoloFetchBusy = false;
  }

  function setYoloStage(on) {
    if (on === yoloStageOn) {
      // Already on: keep polling alive if timer was lost.
      if (on && !yoloPollTimer) startYoloPoll();
      return;
    }
    yoloStageOn = on;
    if (on) {
      yoloStage.classList.add("active");
      hideNativeFaceVideo(true);
      startYoloPoll();
    } else {
      yoloStage.classList.remove("active");
      stopYoloStream();
      hideNativeFaceVideo(false);
    }
  }

  function setYoloPanel(on) {
    // Mini panel only as fallback when stage is off (idle preview optional).
    yoloPanel.style.display = (!yoloStageOn && on) ? "block" : "none";
    if (!yoloStageOn && on && !yoloPollTimer) {
      yoloPollTimer = setInterval(pullYoloFrame, 200);
      pullYoloFrame();
    }
  }

  var btnYoloOpen = yoloPanel.querySelector("#mouth-yolo-open");
  if (btnYoloOpen) {
    btnYoloOpen.onclick = function () {
      window.open("http://" + host + ":8012/", "_blank");
    };
  }

  function waitStatusBack(tries) {
    tries = tries || 0;
    fetch(STATUS_URL, { cache: "no-store" })
      .then(function (r) { return r.json(); })
      .then(function (s) {
        restarting = false;
        btnRestart.disabled = false;
        btnRestart.textContent = "Relancer";
        restartHint.textContent = "Prêt — bouche ouverte → lancement immédiat";
        render(s);
      })
      .catch(function () {
        if (tries > 90) {
          restarting = false;
          btnRestart.disabled = false;
          btnRestart.textContent = "Relancer";
          restartHint.textContent = "Timeout — rafraîchis la page";
          return;
        }
        restartHint.textContent = "Redémarrage… (" + tries + "s) flux vidéo revient";
        setTimeout(function () { waitStatusBack(tries + 1); }, 1000);
      });
  }

  btnRestart.addEventListener("click", function () {
    if (restarting) return;
    if (!window.confirm("Relancer Face Landmarks + YOLO / stéréo ?")) return;
    restarting = true;
    btnRestart.disabled = true;
    btnRestart.textContent = "Relance…";
    restartHint.textContent = "Arrêt stéréo + redémarrage caméra…";
    fetch(RESTART_URL, { method: "POST", cache: "no-store" })
      .then(function (r) { return r.json().catch(function () { return {}; }); })
      .then(function () {
        restartHint.textContent = "Pipeline en cours de relance (~15–25s)…";
        setTimeout(function () { waitStatusBack(0); }, 2500);
      })
      .catch(function () {
        // Server dies during restart — still poll until back.
        restartHint.textContent = "Relance lancée — attente du retour…";
        setTimeout(function () { waitStatusBack(0); }, 2500);
      });
  });

  var boxEl = document.createElement("div");
  boxEl.id = "cup-yolo-box";
  boxEl.style.cssText = [
    "position:fixed;display:none;pointer-events:none;z-index:99998;",
    "border:3px solid #2ee66a;box-shadow:0 0 0 1px rgba(0,0,0,.45);",
    "border-radius:4px;"
  ].join("");
  var boxLabel = document.createElement("div");
  boxLabel.style.cssText =
    "position:absolute;left:0;top:-22px;background:rgba(12,120,55,.92);" +
    "color:#fff;font:700 12px/18px sans-serif;padding:1px 6px;border-radius:3px;";
  boxEl.appendChild(boxLabel);
  document.body.appendChild(boxEl);

  function findVideoHost() {
    return document.querySelector("canvas") ||
      document.querySelector("video") ||
      document.querySelector("img");
  }

  function drawCupBox(s) {
    if (!s || !s.cup_bbox || !s.cup_img_w || !s.cup_img_h) {
      boxEl.style.display = "none";
      return;
    }
    var host = findVideoHost();
    if (!host) {
      boxEl.style.display = "none";
      return;
    }
    var r = host.getBoundingClientRect();
    if (r.width < 8 || r.height < 8) {
      boxEl.style.display = "none";
      return;
    }
    var bw = Number(s.cup_img_w), bh = Number(s.cup_img_h);
    var b = s.cup_bbox;
    var x0 = (Number(b[0]) / bw) * r.width + r.left;
    var y0 = (Number(b[1]) / bh) * r.height + r.top;
    var x1 = (Number(b[2]) / bw) * r.width + r.left;
    var y1 = (Number(b[3]) / bh) * r.height + r.top;
    boxEl.style.display = "block";
    boxEl.style.left = Math.max(0, x0) + "px";
    boxEl.style.top = Math.max(0, y0) + "px";
    boxEl.style.width = Math.max(4, x1 - x0) + "px";
    boxEl.style.height = Math.max(4, y1 - y0) + "px";
    boxLabel.textContent = (s.cup_found ? "GOBELET" : "…") +
      (s.cup_distance_cm != null ? (" " + Number(s.cup_distance_cm).toFixed(0) + "cm") : "");
  }

  function cupLine(s) {
    if (!s) return "";
    if (s.cup_phase === "yolo_seek") {
      return s.cup_message || "BOUCHE OUVERTE — YOLO cherche le gobelet → prise";
    }
    if (s.cup_phase === "stereo_ranging" || s.cup_phase === "starting_stereo") {
      return s.cup_message || "Gobelet vu — Gemini 335 profondeur…";
    }
    if (s.cup_phase === "found") {
      return s.cup_message || "Distance YOLO + Gemini — lancement approche";
    }
    if (s.cup_phase === "approach") {
      return s.cup_message || "Approche bras → 25 cm puis centrage";
    }
    if (s.cup_phase === "center") {
      return s.cup_message || "Centrage image (2D) — puis prise";
    }
    if (s.cup_phase === "grasp") {
      return s.cup_message || "PRISE — ouvrir → avance → fermer → +5 cm";
    }
    if (s.cup_phase === "offer_face") {
      return s.cup_message || "offre pose stockée";
    }
    if (s.cup_phase === "seeking") {
      return "Recherche gobelet… " + (s.cup_message || "");
    }
    return "";
  }

  function render(s) {
    if (!s) return;
    var isOpen = !!s.open;
    var ratioTxt = s.ratio != null ? Number(s.ratio).toFixed(3) : "—";
    var held = Number(s.held_s) || 0;
    var hold = (s.hold_s != null && !isNaN(Number(s.hold_s))) ? Number(s.hold_s) : 0;
    var cup = cupLine(s);
    drawCupBox(s);

    var hasDist = s.cup_distance_cm != null && !isNaN(Number(s.cup_distance_cm));
    if (hasDist) {
      distEl.style.display = "block";
      distEl.textContent = Number(s.cup_distance_cm).toFixed(0) + " cm";
    } else {
      distEl.style.display = "none";
      distEl.textContent = "";
    }

    // Replace frozen Face :8000 view with YOLO :8012 as soon as handoff / cup runs.
    var cupLive = !!(s.alert || s.cup_phase === "yolo_seek" || s.cup_phase === "seeking" ||
      s.cup_phase === "stereo_ranging" || s.cup_phase === "starting_stereo" ||
      s.cup_phase === "found" || s.cup_phase === "approach" || s.cup_phase === "center" ||
      s.cup_phase === "grasp" || s.cup_phase === "offer_face");
    setYoloStage(cupLive);
    setYoloPanel(false);

    // Cup YOLO / depth takes priority over mouth badge once handoff fired.
    if (s.cup_phase === "yolo_seek" || s.cup_phase === "seeking") {
      el.className = "alert";
      logo.textContent = "YOLO → PRISE";
      sub.textContent = cup || (s.cup_message || "Recherche du gobelet…");
      meta.textContent = "flux remplacé → :8012 · " + (s.cup_message || "YOLO actif");
    } else if (s.cup_phase === "stereo_ranging" || s.cup_phase === "starting_stereo") {
      el.className = "alert";
      logo.textContent = "PROFONDEUR";
      sub.textContent = cup || (s.cup_message || "Gemini profondeur…");
      meta.textContent = s.cup_message || "";
    } else if (s.cup_phase === "approach") {
      el.className = "alert";
      logo.textContent = "APPROCHE 25cm";
      sub.textContent = cup || (s.cup_message || "Servo bras → 25 cm puis centrage…");
      meta.textContent = s.cup_message || "";
    } else if (s.cup_phase === "center") {
      el.className = "alert";
      logo.textContent = "CENTRAGE";
      sub.textContent = cup || (s.cup_message || "Centrage image 2D — puis prise…");
      meta.textContent = s.cup_message || "";
    } else if (s.cup_phase === "grasp") {
      el.className = "detected";
      logo.textContent = "PRISE";
      sub.textContent = cup || (s.cup_message || "ouvrir → avance → fermer → +5cm");
      meta.textContent = s.cup_message || "";
    } else if (s.cup_phase === "offer_face") {
      el.className = "detected";
      logo.textContent = "OFFRE VISAGE";
      sub.textContent = cup || (s.cup_message || "offre pose stockée");
      meta.textContent = s.cup_message || "face+stéréo post-prise (pas de trigger bouche)";
    } else if (s.cup_phase === "found" || hasDist) {
      el.className = "detected";
      logo.textContent = hasDist
        ? (Number(s.cup_distance_cm).toFixed(0) + " cm")
        : "GOBELET";
      sub.textContent = cup || (s.cup_message || "Gobelet trouvé");
      meta.textContent = s.cup_message || "";
    } else if (s.alert) {
      el.className = "alert";
      logo.textContent = "BOUCHE OUVERTE";
      sub.textContent = cup || ("HANDOFF → bascule flux YOLO…");
      meta.textContent = "tenu " + held.toFixed(1) + "s · ratio " + ratioTxt;
    } else if (isOpen) {
      el.className = "detected";
      logo.textContent = "BOUCHE OUVERTE";
      sub.textContent = cup || ("Ouverture " + held.toFixed(1) + "s / " + hold.toFixed(1) + "s");
      meta.textContent = "ratio " + ratioTxt;
    } else {
      el.className = "undetected";
      logo.textContent = "BOUCHE FERMÉE";
      sub.textContent = cup || "En attente d'ouverture (déclenchement immédiat)";
      var kill = s.flux_kill_reason || s.cup_message || "";
      if (kill && String(kill).indexOf("FLUX YOLO TUE") === 0) {
        sub.textContent = kill;
      }
      meta.textContent = "ratio " + ratioTxt +
        (s.flux_kill_reason ? (" · kill=" + s.flux_kill_reason) : "") +
        (s.state ? " · " + s.state : "");
    }
  }

  function poll() {
    fetch(STATUS_URL, { cache: "no-store" })
      .then(function (r) { return r.json(); })
      .then(render)
      .catch(function () { /* ignore transient errors */ });
  }

  poll();
  setInterval(poll, POLL_MS);
})();
"""

DEBUG_HTML = """<!DOCTYPE html>
<html lang="fr">
<head>
  <meta charset="utf-8"/>
  <meta name="viewport" content="width=device-width,initial-scale=1"/>
  <title>Mouth open status</title>
  <style>
    body{font-family:Arial,sans-serif;background:#111;color:#eee;margin:24px}
    pre{background:#222;padding:12px;border-radius:8px;overflow:auto}
    a{color:#8cf}
  </style>
</head>
<body>
  <h1>Mouth open status</h1>
  <p>Overlay JS: <a href="/overlay.js">/overlay.js</a> · JSON: <a href="/status">/status</a></p>
  <p>Intégré dans Face Landmarks: <code>http://HOST:8000/TogetheROS/</code></p>
  <pre id="out">…</pre>
  <script src="/overlay.js"></script>
  <script>
    setInterval(function(){
      fetch('/status',{cache:'no-store'}).then(r=>r.json()).then(j=>{
        document.getElementById('out').textContent = JSON.stringify(j,null,2);
      }).catch(e=>{document.getElementById('out').textContent=String(e);});
    }, 250);
  </script>
</body>
</html>
"""


class _StatusHandler(BaseHTTPRequestHandler):
    server_version = "MouthOpenAlertHTTP/1.0"

    def log_message(self, fmt: str, *args) -> None:  # quiet
        return

    def _cors(self) -> None:
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "*")
        self.send_header("Cache-Control", "no-store")

    def do_OPTIONS(self) -> None:  # noqa: N802
        self.send_response(204)
        self._cors()
        self.end_headers()

    def _json(self, code: int, obj: dict[str, Any]) -> None:
        payload = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self._cors()
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def _handle_restart(self) -> None:
        global _RESTART_TS
        script = os.environ.get(
            "MOUTH_RESTART_SCRIPT",
            os.path.expanduser("~/ui_restart_pipeline.sh"),
        )
        with _RESTART_LOCK:
            now = time.monotonic()
            if now - _RESTART_TS < 8.0:
                self._json(
                    429,
                    {"ok": False, "message": "restart already in progress"},
                )
                return
            if not os.path.isfile(script):
                self._json(500, {"ok": False, "message": f"missing {script}"})
                return
            _RESTART_TS = now
            try:
                subprocess.Popen(
                    ["bash", script],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    start_new_session=True,
                )
            except OSError as e:
                self._json(500, {"ok": False, "message": str(e)})
                return
        self._json(
            200,
            {
                "ok": True,
                "message": "pipeline restart launched",
                "script": script,
            },
        )

    def do_POST(self) -> None:  # noqa: N802
        path = urlparse(self.path).path
        if path == "/restart":
            self._handle_restart()
            return
        self.send_response(404)
        self._cors()
        self.end_headers()

    def do_GET(self) -> None:  # noqa: N802
        path = urlparse(self.path).path
        if path in ("/", "/index.html"):
            body = DEBUG_HTML.encode("utf-8")
            self.send_response(200)
            self._cors()
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if path == "/status":
            payload = json.dumps(_get_status(), ensure_ascii=False).encode("utf-8")
            self.send_response(200)
            self._cors()
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)
            return
        if path == "/restart":
            self._handle_restart()
            return
        if path == "/overlay.js":
            port = getattr(self.server, "mouth_port", 8011)
            body = OVERLAY_JS.replace("%PORT%", str(port)).encode("utf-8")
            self.send_response(200)
            self._cors()
            self.send_header("Content-Type", "application/javascript; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        self.send_response(404)
        self._cors()
        self.end_headers()


def start_http_server(port: int) -> ThreadingHTTPServer | None:
    if port <= 0:
        return None
    try:
        httpd = ThreadingHTTPServer(("0.0.0.0", port), _StatusHandler)
    except OSError as e:
        print(f"[mouth_open_alert] HTTP :{port} unavailable ({e}) — status via JSON only")
        return None
    httpd.mouth_port = port  # type: ignore[attr-defined]
    t = threading.Thread(target=httpd.serve_forever, name="mouth-http", daemon=True)
    t.start()
    return httpd


class MouthOpenAlert(Node):
    def __init__(self) -> None:
        super().__init__("mouth_open_alert")
        self.open_thresh = _env_float("MOUTH_OPEN_THRESH", 0.22)
        self.close_thresh = _env_float("MOUTH_CLOSE_THRESH", 0.14)
        self.hold_s = _env_float("MOUTH_HOLD_S", 0.0)
        topic_in = os.environ.get("MOUTH_TOPIC_IN", "/hobot_face_landmarks_detection")
        topic_alert = os.environ.get("MOUTH_TOPIC_ALERT", "/mouth_open_alert")
        topic_state = os.environ.get("MOUTH_TOPIC_STATE", "/mouth_open_state")
        self.flag_path = os.environ.get("MOUTH_FLAG_PATH", "/tmp/mouth_open_alert.flag")
        self.log_path = os.environ.get("MOUTH_LOG_PATH", "/tmp/mouth_open_alert.log")
        self.status_json_path = os.environ.get(
            "MOUTH_STATUS_JSON", "/tmp/mouth_open_status.json"
        )
        self.cup_status_path = os.environ.get(
            "CUP_STATUS_JSON", "/tmp/cup_seek_status.json"
        )
        self.cup_active_flag = os.environ.get(
            "CUP_SEEK_ACTIVE_FLAG", "/tmp/cup_seek_active.flag"
        )
        self.http_port = _env_int("MOUTH_HTTP_PORT", 8011)
        # Must be >= CUP_SEEK_TIMEOUT_S. Never abort while cup is in yolo_seek.
        self.handoff_max_s = _env_float("MOUTH_HANDOFF_MAX_S", 180.0)
        self.flux_trace = os.environ.get(
            "MOUTH_FLUX_TRACE", "/tmp/yolo_flux_trace.log"
        )

        if self.close_thresh >= self.open_thresh:
            self.close_thresh = max(0.0, self.open_thresh - 0.08)

        self.is_open = False
        self.open_since: float | None = None
        self.alert_latched = False
        # After ALERT: stop mouth timing and keep the cup handoff until cup finishes.
        self.handed_off = False
        self._handoff_since: float | None = None
        self._saw_cup_busy = False
        self.last_ratio: float | None = None
        self.last_good_t: float | None = None
        self.last_log_t = 0.0
        # Brief missing/bad/closed dropouts: clock keeps running; sustained > grace resets.
        self.gap_grace_s = _env_float("MOUTH_GAP_GRACE_S", 0.60)
        # One good open sample starts the bout (wall clock + grace handle glitches).
        self.open_confirm_n = max(1, _env_int("MOUTH_OPEN_CONFIRM_N", 1))
        self._open_confirm = 0
        self._ratio_hist: list[float] = []
        # Wall-clock open bout: held_wall_s = now - bout_t0 while bout is live.
        self._bout_t0: float | None = None
        self._last_open_evidence_t: float | None = None
        self._gaps_tolerated = 0
        self._open_held_s = 0.0
        # Analysis-rate stats (does not affect hold timing).
        self._an_n = 0
        self._an_good = 0
        self._an_t0 = time.monotonic()
        self._httpd = start_http_server(self.http_port)

        self.pub_alert = self.create_publisher(Bool, topic_alert, 10)
        self.pub_state = self.create_publisher(String, topic_state, 10)
        self.create_subscription(PerceptionTargets, topic_in, self._on_msg, 10)
        # Merge cup-seek distance into HTTP /status for the Face Landmarks overlay.
        self.create_timer(0.25, self._merge_cup_status)
        self.create_timer(0.5, self._tick_handoff)
        # Advance / check wall-clock hold even between sparse landmark callbacks.
        self.create_timer(0.1, self._tick_hold)

        self.get_logger().info(
            f"mouth_open_alert ready | in={topic_in} alert={topic_alert} "
            f"open>={self.open_thresh} close<={self.close_thresh} "
            f"confirm={self.open_confirm_n} hold_wall>={self.hold_s:.1f}s "
            f"gap_grace={self.gap_grace_s:.2f}s http=:{self.http_port} "
            f"indices outer L/R={IDX_OUTER_L}/{IDX_OUTER_R} "
            f"outer U/L={IDX_OUTER_UP}/{IDX_OUTER_LO} "
            f"inner U/L={IDX_INNER_UP}/{IDX_INNER_LO}"
        )
        self._clear_flag()
        self._publish(False, "idle: no face", held=0.0, open_=False)

    def _log(self, line: str) -> None:
        ts = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
        text = f"[{ts}] {line}"
        self.get_logger().info(line)
        try:
            with open(self.log_path, "a", encoding="utf-8") as f:
                f.write(text + "\n")
        except OSError:
            pass

    def _trace_flux(self, event: str, **extra: Any) -> None:
        """Append one JSON line explaining mouth/cup flux transitions."""
        payload = {
            "ts": time.time(),
            "iso": datetime.now().isoformat(timespec="seconds"),
            "src": "mouth_open_alert",
            "event": event,
            "cup_phase": self._cup_phase(),
            "handed_off": self.handed_off,
            "alert_latched": self.alert_latched,
            **extra,
        }
        line = json.dumps(payload, ensure_ascii=False)
        self.get_logger().warn(f"FLUX_TRACE {event} {extra}")
        try:
            with open(self.flux_trace, "a", encoding="utf-8") as f:
                f.write(line + "\n")
        except OSError:
            pass
        kw: dict[str, Any] = {"flux_event": event}
        if event in ("YOLO_FLUX_KILLED", "HANDOFF_END", "HANDOFF_TIMEOUT_NO_CUP"):
            kw["flux_kill_reason"] = extra.get("reason")
        elif event == "HANDOFF_START":
            kw["flux_kill_reason"] = None
        _set_status(**kw)

    def _write_flag(self, ratio: float, held: float) -> None:
        try:
            with open(self.flag_path, "w", encoding="utf-8") as f:
                f.write(
                    f"alert=1\n"
                    f"ts={time.time():.3f}\n"
                    f"ratio={ratio:.4f}\n"
                    f"held_s={held:.3f}\n"
                    f"hold_s={self.hold_s}\n"
                )
        except OSError as e:
            self.get_logger().warn(f"flag write failed: {e}")

    def _clear_flag(self) -> None:
        try:
            if os.path.exists(self.flag_path):
                os.remove(self.flag_path)
        except OSError:
            pass

    def _write_status_file(self, status: dict[str, Any]) -> None:
        try:
            tmp = self.status_json_path + ".tmp"
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(status, f, ensure_ascii=False)
            os.replace(tmp, self.status_json_path)
        except OSError:
            pass

    def _cup_seek_active(self) -> bool:
        try:
            return os.path.exists(self.cup_active_flag)
        except OSError:
            return False

    def _merge_cup_status(self) -> None:
        """Pull cup distance fields into shared HTTP status (non-blocking)."""
        cup_fields: dict[str, Any] = {
            "cup_phase": None,
            "cup_found": False,
            "cup_distance_m": None,
            "cup_distance_cm": None,
            "cup_xyz_m": None,
            "cup_message": None,
            "cup_bbox": None,
            "cup_img_w": None,
            "cup_img_h": None,
            "cup_mjpeg_url": None,
        }
        try:
            if os.path.isfile(self.cup_status_path):
                with open(self.cup_status_path, encoding="utf-8") as f:
                    cup = json.load(f)
                cup_fields["cup_phase"] = cup.get("phase")
                cup_fields["cup_found"] = bool(cup.get("cup_found"))
                cup_fields["cup_distance_m"] = cup.get("distance_m")
                cup_fields["cup_distance_cm"] = cup.get("distance_cm")
                cup_fields["cup_message"] = cup.get("message")
                cup_fields["cup_bbox"] = cup.get("bbox")
                cup_fields["cup_img_w"] = cup.get("img_w")
                cup_fields["cup_img_h"] = cup.get("img_h")
                cup_fields["cup_mjpeg_url"] = cup.get("mjpeg_url")
                if cup.get("flux_kill_reason") is not None:
                    cup_fields["flux_kill_reason"] = cup.get("flux_kill_reason")
                if cup.get("z_m") is not None:
                    cup_fields["cup_xyz_m"] = {
                        "x_m": cup.get("x_m"),
                        "y_m": cup.get("y_m"),
                        "z_m": cup.get("z_m"),
                    }
        except (OSError, json.JSONDecodeError, TypeError):
            pass
        _set_status(**cup_fields)
        self._write_status_file(_get_status())

    def _publish(
        self,
        alert: bool,
        state: str,
        *,
        held: float = 0.0,
        open_: bool | None = None,
    ) -> None:
        self.pub_alert.publish(Bool(data=alert))
        self.pub_state.publish(String(data=state))
        is_open = self.is_open if open_ is None else open_
        accumulating = bool(is_open and not alert and held > 0)
        status = {
            "alert": bool(alert),
            "open": bool(is_open),
            "accumulating": accumulating,
            "held_s": float(held),
            "held_wall_s": float(held),
            "hold_s": float(self.hold_s),
            "open_thresh": float(self.open_thresh),
            "close_thresh": float(self.close_thresh),
            "gaps_tolerated": int(self._gaps_tolerated),
            "ratio": None if self.last_ratio is None else float(self.last_ratio),
            "state": state,
        }
        _set_status(**status)
        # Re-apply cup fields so a mouth publish does not wipe distance.
        self._merge_cup_status()

    def _extract_kps(self, msg: PerceptionTargets):
        best = None
        best_n = 0
        for t in msg.targets:
            for p in t.points:
                if p.type in ("face_kps", "face_landmarks", "landmarks") or len(p.point) == 106:
                    if len(p.point) > best_n:
                        best = p.point
                        best_n = len(p.point)
        return best

    def _smooth_ratio(self, ratio: float) -> float:
        self._ratio_hist.append(ratio)
        if len(self._ratio_hist) > 4:
            self._ratio_hist.pop(0)
        return sum(self._ratio_hist) / len(self._ratio_hist)

    def _cup_phase(self) -> str | None:
        try:
            with open(self.cup_status_path, encoding="utf-8") as f:
                data = json.load(f)
            ph = data.get("phase")
            return str(ph) if ph else None
        except Exception:
            return None

    def _cup_status_snapshot(self) -> dict[str, Any]:
        try:
            with open(self.cup_status_path, encoding="utf-8") as f:
                data = json.load(f)
            return data if isinstance(data, dict) else {}
        except Exception:
            return {}

    @staticmethod
    def _is_terminal_cup_reason(reason: str | None) -> bool:
        """Idle after a finished cycle (grasp / timeout / Relancer / ESTOP)."""
        if not reason:
            return False
        r = str(reason).lower()
        prefixes = (
            "grasp_done",
            "grasp_fail",
            "grasp_no_arm",
            "seek_timeout",
            "approach_timeout",
            "center_timeout",
            "cup_lost",
            "airbot_estop",
            "found_max",
            "relancer",
            "restart",
            "ui_restart",
        )
        return any(r.startswith(p) or p in r for p in prefixes)

    def _held_wall(self, now: float) -> float:
        """Pure wall-clock seconds since open bout started."""
        if self._bout_t0 is None:
            return 0.0
        return max(0.0, now - self._bout_t0)

    def _start_bout(self, now: float) -> None:
        self.is_open = True
        self.open_since = now
        self._bout_t0 = now
        self._last_open_evidence_t = now
        self._gaps_tolerated = 0
        self._open_held_s = 0.0
        self._open_confirm = 0

    def _enter_handoff(self, ratio: float, held: float) -> None:
        """ALERT fired → stop mouth timing, keep trigger for cup YOLO."""
        self.alert_latched = True
        self.handed_off = True
        self._handoff_since = time.monotonic()
        self._saw_cup_busy = False
        self._idle_since_handoff = None
        self._last_handoff_idle_log = 0.0
        self._bout_t0 = None
        self._last_open_evidence_t = None
        self._write_flag(ratio, held)
        self._trace_flux(
            "HANDOFF_START",
            reason="mouth_open_hold",
            held_wall_s=held,
            held_s=held,
            gaps_tolerated=self._gaps_tolerated,
            ratio=ratio,
        )
        self._log(
            f"ALERT trigger held_wall_s={held:.2f} >= {self.hold_s:.1f}s "
            f"gaps_tolerated={self._gaps_tolerated} ratio={ratio:.3f} "
            f"— HANDOFF cup YOLO (mouth detect paused)"
        )
        self._publish(
            True,
            f"HANDOFF cup YOLO held_wall_s={held:.2f} gaps={self._gaps_tolerated} "
            f"ratio={ratio:.3f}",
            held=held,
            open_=True,
        )

    def _end_handoff(self, reason: str) -> None:
        """Cup cycle done (or timeout) → resume mouth detection."""
        phase = self._cup_phase()
        self._trace_flux(
            "HANDOFF_END",
            reason=reason,
            phase=phase,
            note="mouth resumes; YOLO stage should follow cup_phase only",
        )
        self._log(f"HANDOFF end ({reason}) — resume mouth detect")
        self.handed_off = False
        self._handoff_since = None
        self._saw_cup_busy = False
        self._idle_since_handoff = None
        self.alert_latched = False
        self.is_open = False
        self.open_since = None
        self._open_confirm = 0
        self._open_held_s = 0.0
        self._bout_t0 = None
        self._last_open_evidence_t = None
        self._gaps_tolerated = 0
        self._ratio_hist.clear()
        self._clear_flag()
        self._publish(False, f"resume after {reason}", held=0.0, open_=False)

    def _tick_handoff(self) -> None:
        if not self.handed_off:
            return
        now = time.monotonic()
        since = self._handoff_since or now
        cup = self._cup_status_snapshot()
        phase = cup.get("phase")
        phase = str(phase) if phase else None
        kill = cup.get("flux_kill_reason")
        kill_s = str(kill) if kill is not None else None
        cup_busy = phase in (
            "yolo_seek",
            "stereo_ranging",
            "found",
            "approach",
            "center",
            "grasp",
            "offer_face",
        ) or self._cup_seek_active()
        if cup_busy:
            self._saw_cup_busy = True
            # Mid-cycle status flicker must not clear kill latch for next idle.
            self._idle_since_handoff = None
        # Keep publishing alert=True so cup stays armed until it actually starts.
        ratio = 0.0 if self.last_ratio is None else float(self.last_ratio)
        held = float(self._open_held_s)
        self._write_flag(ratio, held)
        self._publish(
            True,
            f"HANDOFF waiting cup (phase={phase or 'none'})",
            held=held,
            open_=True,
        )
        # CRITICAL: never end HANDOFF while cup is still seeking/approaching/grasping.
        if cup_busy:
            return
        # Resume mouth only after a *terminal* cup cycle (grasp_done / timeout /
        # Relancer / ESTOP). Ignore idle flickers without flux_kill_reason —
        # those used to re-arm mouth while YOLO was still hunting the bottle.
        if self._saw_cup_busy and phase == "idle" and not self._cup_seek_active():
            if self._is_terminal_cup_reason(kill_s):
                if getattr(self, "_idle_since_handoff", None) is None:
                    self._idle_since_handoff = now
                # Short debounce so a single status rewrite cannot race us.
                if (now - self._idle_since_handoff) >= 0.8:
                    self._end_handoff(f"cup_idle:{kill_s}")
                return
            # Idle without terminal reason: keep HANDOFF (cup still mid-cycle intent).
            if (now - since) >= 2.0 and (now - getattr(self, "_last_handoff_idle_log", 0.0)) >= 3.0:
                self._last_handoff_idle_log = now
                self._log(
                    f"HANDOFF keep — cup idle without terminal kill "
                    f"(reason={kill_s or 'none'}); waiting grasp_done/timeout/Relancer"
                )
            return
        # Cup never entered yolo_seek — only then use the absolute handoff timeout.
        if (now - since) >= self.handoff_max_s:
            self._trace_flux(
                "HANDOFF_TIMEOUT_NO_CUP",
                reason=f"timeout_{self.handoff_max_s:.0f}s",
                phase=phase,
                note="cup never entered yolo_seek",
            )
            self._end_handoff(f"timeout_{self.handoff_max_s:.0f}s")

    def _maybe_trigger(self, now: float, ratio: float | None) -> bool:
        """If wall hold reached target, fire handoff. Returns True if triggered."""
        held = self._held_wall(now)
        self._open_held_s = held
        if held < self.hold_s:
            return False
        r = 0.0 if ratio is None else float(ratio)
        if self.last_ratio is None and ratio is None:
            # Still fire — cup only needs the alert edge / flag.
            r = 0.0
        elif ratio is None and self.last_ratio is not None:
            r = float(self.last_ratio)
        self._enter_handoff(r, held)
        return True

    def _tick_hold(self) -> None:
        """Wall-clock hold advances even when landmark callbacks are sparse."""
        if self.handed_off or self.alert_latched:
            return
        if self._bout_t0 is None or self._last_open_evidence_t is None:
            return
        now = time.monotonic()
        gap = now - self._last_open_evidence_t
        if gap > self.gap_grace_s:
            self._reset(f"grace_expired gap={gap:.2f}s", now)
            return
        if self._maybe_trigger(now, self.last_ratio):
            return
        held = self._open_held_s
        if now - self.last_log_t > 1.0:
            self.last_log_t = now
            self._publish(
                False,
                f"open held_wall_s={held:.2f}/{self.hold_s:.1f} "
                f"gaps_tolerated={self._gaps_tolerated} "
                f"ratio={self.last_ratio or 0:.3f}",
                held=held,
                open_=True,
            )
            self.get_logger().info(
                f"open accumulating held_wall_s={held:.2f} "
                f"gaps_tolerated={self._gaps_tolerated} "
                f"ratio={self.last_ratio or 0:.3f}"
            )

    def _on_msg(self, msg: PerceptionTargets) -> None:
        now = time.monotonic()
        # After ALERT: mouth process is paused — cup owns the scenario.
        if self.handed_off or self.alert_latched:
            return

        self._an_n += 1
        pts = self._extract_kps(msg)
        if pts is None:
            self._log_analysis_fps(now)
            self._handle_dropout("no landmarks", now)
            return

        raw = mouth_ratio(pts)
        if raw is None:
            self._log_analysis_fps(now)
            self._handle_dropout("bad landmarks", now)
            return

        self._an_good += 1
        self._log_analysis_fps(now)
        self.last_good_t = now
        ratio = self._smooth_ratio(raw)
        self.last_ratio = ratio

        # Hysteresis for open/closed (+ optional confirm). No face ⇒ no open.
        if not self.is_open:
            if ratio >= self.open_thresh:
                self._open_confirm += 1
            else:
                self._open_confirm = 0
            if self._open_confirm >= self.open_confirm_n:
                self._start_bout(now)
                self._log(
                    f"open bout start ratio={ratio:.3f} "
                    f"hold_wall target={self.hold_s:.1f}s"
                )
            else:
                if now - self.last_log_t > 2.0:
                    self.last_log_t = now
                    self._publish(
                        False, f"closed ratio={ratio:.3f}", held=0.0, open_=False
                    )
                else:
                    self.pub_alert.publish(Bool(data=False))
                    self.pub_state.publish(String(data=f"closed ratio={ratio:.3f}"))
                    _set_status(
                        alert=False,
                        open=False,
                        accumulating=False,
                        held_s=0.0,
                        held_wall_s=0.0,
                        gaps_tolerated=0,
                        hold_s=self.hold_s,
                        ratio=float(ratio),
                        state=f"closed ratio={ratio:.3f}",
                    )
                return
        elif ratio <= self.close_thresh:
            # Brief closed flicker: keep wall clock; sustained closed resets via grace.
            self._handle_dropout("closed", now)
            return

        # Fresh open evidence — refresh grace anchor; wall clock from bout_t0.
        self._last_open_evidence_t = now
        if self._maybe_trigger(now, ratio):
            return
        held = self._open_held_s
        self._publish(
            False,
            f"open held_wall_s={held:.2f}/{self.hold_s:.1f} "
            f"gaps_tolerated={self._gaps_tolerated} ratio={ratio:.3f}",
            held=held,
            open_=True,
        )
        if now - self.last_log_t > 1.0:
            self.last_log_t = now
            self.get_logger().info(
                f"open accumulating held_wall_s={held:.2f} "
                f"gaps_tolerated={self._gaps_tolerated} ratio={ratio:.3f}"
            )

    def _log_analysis_fps(self, now: float) -> None:
        """Periodic STAGE line for mouth analysis rate (hold logic unchanged)."""
        dt = now - self._an_t0
        if dt < 3.0:
            return
        fps = self._an_n / dt if dt > 0 else 0.0
        good_fps = self._an_good / dt if dt > 0 else 0.0
        self.get_logger().info(
            f"STAGE mouth analysis fps={fps:.1f} good_fps={good_fps:.1f} "
            f"n={self._an_n} good={self._an_good} hold_wall_s={self.hold_s} "
            f"gap_grace={self.gap_grace_s:.2f}"
        )
        try:
            with open(self.log_path, "a", encoding="utf-8") as f:
                f.write(
                    f"[{datetime.now().strftime('%Y-%m-%d %H:%M:%S')}] "
                    f"STAGE mouth analysis fps={fps:.1f} good_fps={good_fps:.1f} "
                    f"n={self._an_n} good={self._an_good} "
                    f"hold_wall_s={self.hold_s}\n"
                )
        except OSError:
            pass
        self._an_n = 0
        self._an_good = 0
        self._an_t0 = now

    def _handle_dropout(self, reason: str, now: float) -> None:
        """Missing/bad/closed while in an open bout: keep wall clock during grace."""
        if self.handed_off or self.alert_latched:
            return
        if self._bout_t0 is None or self._last_open_evidence_t is None:
            self._reset(reason, now)
            return
        gap = now - self._last_open_evidence_t
        if gap <= self.gap_grace_s:
            self._gaps_tolerated += 1
            if self._maybe_trigger(now, self.last_ratio):
                return
            held = self._open_held_s
            self._publish(
                False,
                f"gap({reason}) held_wall_s={held:.2f} "
                f"gaps_tolerated={self._gaps_tolerated} "
                f"ratio={self.last_ratio or 0:.3f}",
                held=held,
                open_=True,
            )
            return
        self._reset(f"{reason} grace_expired gap={gap:.2f}s", now)

    def _reset(self, reason: str, now: float) -> None:
        # Never clear a latched handoff on landmark gaps — that killed YOLO before.
        if self.handed_off or self.alert_latched:
            return
        prev_held = self._open_held_s
        gaps = self._gaps_tolerated
        self.is_open = False
        self.open_since = None
        self._open_confirm = 0
        self._open_held_s = 0.0
        self._bout_t0 = None
        self._last_open_evidence_t = None
        self._gaps_tolerated = 0
        self._ratio_hist.clear()
        if now - self.last_log_t > 1.5:
            self.last_log_t = now
            self._log(
                f"hold reset ({reason}) was held_wall_s={prev_held:.2f} "
                f"gaps_tolerated={gaps}"
            )
            self._publish(False, reason, held=0.0, open_=False)
        else:
            self.pub_alert.publish(Bool(data=False))
            self.pub_state.publish(String(data=reason))
            _set_status(
                alert=False,
                open=False,
                accumulating=False,
                held_s=0.0,
                held_wall_s=0.0,
                gaps_tolerated=0,
                hold_s=self.hold_s,
                ratio=self.last_ratio,
                state=reason,
            )


def main() -> None:
    rclpy.init()
    node = MouthOpenAlert()
    try:
        rclpy.spin(node)
    except KeyboardInterrupt:
        pass
    finally:
        httpd = getattr(node, "_httpd", None)
        if httpd is not None:
            try:
                httpd.shutdown()
            except Exception:
                pass
        node.destroy_node()
        if rclpy.ok():
            rclpy.shutdown()


if __name__ == "__main__":
    main()
