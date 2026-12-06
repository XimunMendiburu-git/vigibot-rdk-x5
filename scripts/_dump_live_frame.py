#!/usr/bin/env python3
"""Dump one /image JPEG + basic stats."""
import os
import rclpy
from sensor_msgs.msg import CompressedImage
import numpy as np

OUT = "/tmp/live_face_frame.jpg"
rclpy.init()
node = rclpy.create_node("dump_live_frame")
done = {"ok": False}


def cb(msg: CompressedImage):
    if done["ok"]:
        return
    open(OUT, "wb").write(bytes(msg.data))
    import cv2

    arr = np.frombuffer(msg.data, dtype=np.uint8)
    bgr = cv2.imdecode(arr, cv2.IMREAD_COLOR)
    if bgr is None:
        print("decode fail", len(msg.data))
    else:
        mean = bgr.mean(axis=(0, 1))
        print(
            f"saved {OUT} shape={bgr.shape} meanBGR={mean} "
            f"min={bgr.min()} max={bgr.max()} bytes={len(msg.data)}"
        )
    done["ok"] = True
    raise SystemExit(0)


node.create_subscription(CompressedImage, "/image", cb, 10)
try:
    rclpy.spin(node)
except SystemExit:
    pass
finally:
    node.destroy_node()
    rclpy.shutdown()
