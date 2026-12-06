#!/usr/bin/env python3
"""Republish Orbbec Gemini color → /image_raw NV12 960x544 for Face Landmarks.

Throttled + drop-if-busy so conversion never collapses the pipeline FPS.
"""
from __future__ import annotations

import os
import time

import numpy as np
import rclpy
from rclpy.node import Node
from rclpy.qos import qos_profile_sensor_data
from sensor_msgs.msg import Image

OUT_W = int(os.environ.get("FACE_HBMEM_W", "960"))
OUT_H = int(os.environ.get("FACE_HBMEM_H", "544"))
OUT_TOPIC = os.environ.get("FACE_IMAGE_TOPIC", "/image_raw")
TARGET_FPS = float(os.environ.get("FACE_BRIDGE_FPS", "12"))


class GeminiToImageRaw(Node):
    def __init__(self) -> None:
        super().__init__("gemini_to_image_raw")
        topic = os.environ.get("CUP_LEFT_IMAGE_TOPIC", "/camera/color/image_raw")
        # RELIABLE end-to-end — face_landmarks/codec and Orbbec color expect it.
        self.pub = self.create_publisher(Image, OUT_TOPIC, 10)
        self.create_subscription(Image, topic, self._on_img, 10)
        self._i = 0
        self._last_log = 0.0
        self._last_pub = 0.0
        self._busy = False
        self._min_dt = 1.0 / max(1.0, TARGET_FPS)
        self.get_logger().info(
            f"gemini→{OUT_TOPIC} ready in={topic} size={OUT_W}x{OUT_H} "
            f"target_fps={TARGET_FPS}"
        )

    def _on_img(self, msg: Image) -> None:
        if self._busy:
            return
        now = time.monotonic()
        if (now - self._last_pub) < self._min_dt:
            return
        self._busy = True
        try:
            import cv2

            h, w = msg.height, msg.width
            enc = (msg.encoding or "").lower()
            data = np.frombuffer(msg.data, dtype=np.uint8)
            try:
                if enc == "bgr8":
                    bgr = data.reshape((h, w, 3))
                elif enc == "rgb8":
                    bgr = data.reshape((h, w, 3))[:, :, ::-1]
                elif enc in ("nv12", "yuv420sp", "yuv420"):
                    bgr = cv2.cvtColor(
                        data.reshape((h * 3 // 2, w)), cv2.COLOR_YUV2BGR_NV12
                    )
                else:
                    return
            except Exception:
                return

            if bgr.shape[1] != OUT_W or bgr.shape[0] != OUT_H:
                bgr = cv2.resize(bgr, (OUT_W, OUT_H), interpolation=cv2.INTER_LINEAR)

            # Fast NV12
            yuv = cv2.cvtColor(bgr, cv2.COLOR_BGR2YUV_I420)
            y = yuv[:OUT_H, :]
            u = yuv[OUT_H : OUT_H + OUT_H // 4].reshape(OUT_H // 2, OUT_W // 2)
            v = yuv[OUT_H + OUT_H // 4 :].reshape(OUT_H // 2, OUT_W // 2)
            uv = np.empty((OUT_H // 2, OUT_W), dtype=np.uint8)
            uv[:, 0::2] = u
            uv[:, 1::2] = v
            nv12 = np.vstack([y, uv])

            out = Image()
            out.header = msg.header
            out.height = OUT_H
            out.width = OUT_W
            out.encoding = "nv12"
            out.is_bigendian = 0
            out.step = OUT_W
            out.data = nv12.tobytes()
            self.pub.publish(out)
            self._i += 1
            self._last_pub = now
            if now - self._last_log > 5.0:
                self._last_log = now
                self.get_logger().info(
                    f"image_raw frames={self._i} {OUT_W}x{OUT_H} nv12"
                )
        finally:
            self._busy = False


def main() -> None:
    rclpy.init()
    node = GeminiToImageRaw()
    try:
        rclpy.spin(node)
    except KeyboardInterrupt:
        pass
    finally:
        node.destroy_node()
        rclpy.shutdown()


if __name__ == "__main__":
    main()
