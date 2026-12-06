#!/usr/bin/env python3
"""Probe faceLandmark106pts.hbm + multitask face model I/O via pyeasy_dnn."""
from __future__ import annotations

import os
import sys

import numpy as np

sys.path.insert(0, "/app/pydev_demo")

from hobot_dnn import pyeasy_dnn as dnn


def dump_model(path: str) -> None:
    print("=" * 60)
    print("MODEL", path, "size", os.path.getsize(path))
    models = dnn.load(path)
    m = models[0]
    print("inputs", len(m.inputs), "outputs", len(m.outputs))
    for i, inp in enumerate(m.inputs):
        props = {
            k: getattr(inp.properties, k, None)
            for k in dir(inp.properties)
            if not k.startswith("_")
        }
        print(f"  IN[{i}]", props)
        try:
            print(f"       shape={inp.properties.shape} dtype={inp.properties.dtype}")
        except Exception as e:
            print("       shape err", e)
    for i, out in enumerate(m.outputs):
        try:
            print(
                f"  OUT[{i}] shape={out.properties.shape} dtype={out.properties.dtype}"
            )
        except Exception as e:
            print(f"  OUT[{i}] err", e)


def try_forward_landmark() -> None:
    path = "/opt/tros/humble/share/face_landmarks_detection/config/faceLandmark106pts.hbm"
    models = dnn.load(path)
    m = models[0]
    # Build dummy NV12 128x128
    h, w = 128, 128
    y = np.full((h, w), 128, dtype=np.uint8)
    uv = np.full((h // 2, w), 128, dtype=np.uint8)
    # Try common layouts
    layouts = [
        ("y_uv_separate", [y, uv]),
        ("packed_nv12", [np.concatenate([y.reshape(-1), uv.reshape(-1)]).astype(np.uint8)]),
        ("nv12_img", [np.concatenate([y, uv.reshape(h // 2, w)], axis=0)]),
    ]
    for name, args in layouts:
        try:
            outs = m.forward(*args)
            print("FORWARD OK", name, "nout", len(outs))
            for i, o in enumerate(outs):
                arr = np.array(o.buffer) if hasattr(o, "buffer") else np.array(o)
                print(f"  out[{i}] shape={arr.shape} dtype={arr.dtype} min={arr.min()} max={arr.max()}")
            return
        except Exception as e:
            print("FORWARD FAIL", name, type(e).__name__, e)


if __name__ == "__main__":
    dump_model(
        "/opt/tros/humble/share/face_landmarks_detection/config/faceLandmark106pts.hbm"
    )
    dump_model(
        "/opt/tros/humble/lib/mono2d_body_detection/config/multitask_body_head_face_hand_kps_960x544.hbm"
    )
    try_forward_landmark()
