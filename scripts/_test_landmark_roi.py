#!/usr/bin/env python3
"""Test faceLandmark106pts ROI infer on a live Gemini frame (or synthetic)."""
from __future__ import annotations

import sys
import time

import numpy as np

sys.path.insert(0, "/app/pydev_demo")

from hobot_dnn import pyeasy_dnn as dnn

LANDMARK = "/opt/tros/humble/share/face_landmarks_detection/config/faceLandmark106pts.hbm"


def bgr_to_nv12(bgr: np.ndarray) -> np.ndarray:
    import cv2

    h, w = bgr.shape[:2]
    # even dims
    h2, w2 = h - (h % 2), w - (w % 2)
    bgr = bgr[:h2, :w2]
    yuv = cv2.cvtColor(bgr, cv2.COLOR_BGR2YUV_I420)
    # I420 -> NV12 packed (Y then interleaved UV) as (h*3/2, w)
    y = yuv[:h2, :]
    u = yuv[h2 : h2 + h2 // 4].reshape(h2 // 2, w2 // 2)
    v = yuv[h2 + h2 // 4 :].reshape(h2 // 2, w2 // 2)
    uv = np.empty((h2 // 2, w2), dtype=np.uint8)
    uv[:, 0::2] = u
    uv[:, 1::2] = v
    return np.vstack([y, uv])


def try_forms(nv12: np.ndarray, roi: list[int]) -> None:
    m = dnn.load(LANDMARK)[0]
    h = nv12.shape[0] * 2 // 3
    w = nv12.shape[1]
    y = nv12[:h, :]
    uv = nv12[h:, :]
    candidates = [
        ("nv12+roi", [[nv12, roi]]),
        ("y_uv+roi", [[y, uv, roi]]),
        ("list_y_uv_roi", [[[y, uv], roi]]),
        ("nested", [[nv12, list(roi)]]),
    ]
    for name, args in candidates:
        try:
            outs = m.forward(*args) if name == "broken" else m.forward(args)
            print("OK", name, "type", type(outs), "len", len(outs))
            # resizer returns tuple of per-roi outputs
            first = outs[0] if isinstance(outs, (list, tuple)) else outs
            if isinstance(first, (list, tuple)):
                for i, t in enumerate(first):
                    arr = np.array(t.buffer)
                    print(f"  tensor[{i}] {arr.shape} {arr.dtype}")
            else:
                arr = np.array(first.buffer)
                print("  tensor", arr.shape, arr.dtype)
            return
        except Exception as e:
            print("FAIL", name, type(e).__name__, e)


def grab_gemini() -> np.ndarray:
    import rclpy
    from rclpy.node import Node
    from sensor_msgs.msg import Image

    rclpy.init()
    node = Node("grab")
    box = {"img": None}

    def cb(msg: Image):
        h, w = msg.height, msg.width
        enc = (msg.encoding or "").lower()
        data = np.frombuffer(msg.data, dtype=np.uint8)
        import cv2

        if enc == "bgr8":
            box["img"] = data.reshape((h, w, 3)).copy()
        elif enc == "rgb8":
            box["img"] = data.reshape((h, w, 3))[:, :, ::-1].copy()
        elif enc in ("nv12", "yuv420sp"):
            yuv = data.reshape((h * 3 // 2, w))
            box["img"] = cv2.cvtColor(yuv, cv2.COLOR_YUV2BGR_NV12)
        else:
            print("unsupported enc", enc)

    node.create_subscription(Image, "/camera/color/image_raw", cb, 10)
    t0 = time.time()
    while box["img"] is None and time.time() - t0 < 8:
        rclpy.spin_once(node, timeout_sec=0.2)
    rclpy.shutdown()
    if box["img"] is None:
        raise RuntimeError("no gemini frame")
    return box["img"]


def main() -> None:
    try:
        bgr = grab_gemini()
        print("gemini", bgr.shape)
    except Exception as e:
        print("gemini fail", e, "→ synthetic")
        bgr = np.full((720, 1280, 3), 90, dtype=np.uint8)
        # fake face patch
        bgr[200:450, 500:750] = 180

    nv12 = bgr_to_nv12(bgr)
    h, w = bgr.shape[:2]
    h2, w2 = nv12.shape[0] * 2 // 3, nv12.shape[1]
    # center ROI as stand-in face
    cx, cy = w2 // 2, h2 // 2
    side = min(300, w2 // 3, h2 // 3)
    roi = [cx - side // 2, cy - side // 2, cx + side // 2, cy + side // 2]
    print("nv12", nv12.shape, "roi", roi)
    try_forms(nv12, roi)


if __name__ == "__main__":
    main()
