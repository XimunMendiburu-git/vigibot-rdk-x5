#!/usr/bin/env python3
"""Orbbec Gemini color → /image JPEG 960x544 for TROS modelzoo (codec→hbmem).

No AI. Throttled hard — Orbbec + cup must not starve mono2d.
"""
from __future__ import annotations

import os
import time

import numpy as np
import rclpy
from rclpy.node import Node
from rclpy.qos import HistoryPolicy, QoSProfile, ReliabilityPolicy
from sensor_msgs.msg import CompressedImage, Image

OUT_W = int(os.environ.get("FACE_HBMEM_W", "960"))
OUT_H = int(os.environ.get("FACE_HBMEM_H", "544"))
TARGET_FPS = float(os.environ.get("FACE_BRIDGE_FPS", "5"))
JPEG_Q = int(os.environ.get("FACE_JPEG_QUALITY", "45"))
COLOR_TOPIC = os.environ.get("CUP_LEFT_IMAGE_TOPIC", "/camera/color/image_raw")

SUB_QOS = QoSProfile(
    reliability=ReliabilityPolicy.BEST_EFFORT,
    history=HistoryPolicy.KEEP_LAST,
    depth=1,
)
PUB_QOS = QoSProfile(
    reliability=ReliabilityPolicy.RELIABLE,
    history=HistoryPolicy.KEEP_LAST,
    depth=1,
)


class GeminiBridge960(Node):
    def __init__(self) -> None:
        super().__init__("gemini_bridge_960")
        self.pub_jpg = self.create_publisher(CompressedImage, "/image", PUB_QOS)
        # Prefer compressed camera if present (set FACE_COLOR_COMPRESSED=1).
        self._compressed = os.environ.get("FACE_COLOR_COMPRESSED", "0") == "1"
        if self._compressed:
            topic = os.environ.get(
                "FACE_COLOR_COMPRESSED_TOPIC", "/camera/color/image_raw/compressed"
            )
            self.create_subscription(
                CompressedImage, topic, self._on_jpg, SUB_QOS
            )
            self.get_logger().info(f"sub compressed {topic}")
        else:
            self.create_subscription(Image, COLOR_TOPIC, self._on_img, SUB_QOS)
            self.get_logger().info(f"sub raw {COLOR_TOPIC}")
        self._busy = False
        self._last_pub = 0.0
        self._n = 0
        self._last_log = 0.0
        self._min_dt = 1.0 / max(1.0, TARGET_FPS)
        self.get_logger().info(
            f"gemini_bridge_960 → /image {OUT_W}x{OUT_H} @{TARGET_FPS}fps q={JPEG_Q}"
        )

    def _maybe_skip(self) -> bool:
        if self._busy:
            return True
        now = time.monotonic()
        if (now - self._last_pub) < self._min_dt:
            return True
        return False

    def _publish_bgr(self, bgr, stamp, frame_id: str) -> None:
        import cv2

        if bgr.shape[1] != OUT_W or bgr.shape[0] != OUT_H:
            bgr = cv2.resize(bgr, (OUT_W, OUT_H), interpolation=cv2.INTER_AREA)
        ok, buf = cv2.imencode(
            ".jpg", bgr, [int(cv2.IMWRITE_JPEG_QUALITY), JPEG_Q]
        )
        if not ok:
            return
        jpg = CompressedImage()
        jpg.header.stamp = stamp
        jpg.header.frame_id = frame_id or "camera_color_optical_frame"
        jpg.format = "jpeg"
        jpg.data = buf.tobytes()
        self.pub_jpg.publish(jpg)
        self._n += 1
        self._last_pub = time.monotonic()
        now = self._last_pub
        if now - self._last_log > 3.0:
            self._last_log = now
            self.get_logger().info(f"bridge pub={self._n} {OUT_W}x{OUT_H}")
            self._n = 0

    def _on_jpg(self, msg: CompressedImage) -> None:
        if self._maybe_skip():
            return
        self._busy = True
        try:
            import cv2

            arr = np.frombuffer(msg.data, dtype=np.uint8)
            bgr = cv2.imdecode(arr, cv2.IMREAD_COLOR)
            if bgr is None:
                return
            self._publish_bgr(bgr, msg.header.stamp, msg.header.frame_id)
        finally:
            self._busy = False

    def _on_img(self, msg: Image) -> None:
        if self._maybe_skip():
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
            self._publish_bgr(bgr, msg.header.stamp, msg.header.frame_id)
        finally:
            self._busy = False


def main() -> None:
    rclpy.init()
    node = GeminiBridge960()
    try:
        rclpy.spin(node)
    except KeyboardInterrupt:
        pass
    finally:
        node.destroy_node()
        rclpy.shutdown()


if __name__ == "__main__":
    main()
