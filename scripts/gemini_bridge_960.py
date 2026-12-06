#!/usr/bin/env python3
"""Orbbec Gemini color → /image JPEG 960x544 for TROS modelzoo (codec→hbmem).

Pipeline: camera callback only keeps the latest frame; a dedicated encode
worker does resize+JPEG so ROS spin is never blocked by OpenCV. Publish QoS
is RELIABLE (hobot_codec requires it); depth=8 reduces stall under load.
"""
from __future__ import annotations

import os
import threading
import time
from typing import Optional

import numpy as np
import rclpy
from rclpy.executors import MultiThreadedExecutor
from rclpy.node import Node
from rclpy.qos import HistoryPolicy, QoSProfile, ReliabilityPolicy
from sensor_msgs.msg import CompressedImage, Image

OUT_W = int(os.environ.get("FACE_HBMEM_W", "960"))
OUT_H = int(os.environ.get("FACE_HBMEM_H", "544"))
# 5fps keeps landmarks shared_mem timestamp match reliable (10fps → "find ai ts fail").
TARGET_FPS = float(os.environ.get("FACE_BRIDGE_FPS", "5"))
JPEG_Q = int(os.environ.get("FACE_JPEG_QUALITY", "45"))
COLOR_TOPIC = os.environ.get("CUP_LEFT_IMAGE_TOPIC", "/camera/color/image_raw")

SUB_QOS = QoSProfile(
    reliability=ReliabilityPolicy.BEST_EFFORT,
    history=HistoryPolicy.KEEP_LAST,
    depth=1,
)
# hobot_codec requires RELIABLE on /image. Depth>1 reduces stall under load.
PUB_QOS = QoSProfile(
    reliability=ReliabilityPolicy.RELIABLE,
    history=HistoryPolicy.KEEP_LAST,
    depth=8,
)


class GeminiBridge960(Node):
    def __init__(self) -> None:
        super().__init__("gemini_bridge_960")
        self.pub_jpg = self.create_publisher(CompressedImage, "/image", PUB_QOS)
        # Default RAW: Orbbec compressed→decode→re-JPEG(q~40) kills multitask face
        # head (body-only ROIs). Compressed remains opt-in via FACE_COLOR_COMPRESSED=1.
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

        self._lock = threading.Lock()
        self._pending_bgr: Optional[np.ndarray] = None
        self._pending_stamp = None
        self._pending_frame_id = "camera_color_optical_frame"
        self._wake = threading.Event()
        self._stop = False

        self._min_dt = 1.0 / max(1.0, TARGET_FPS)
        self._last_pub = 0.0
        # Only convert when we are about to need a frame for the next publish
        # slot. Converting every Orbbec frame (15–30fps RAW) pegged a core and
        # starved mono2d/landmarks (comm delay 600ms+ → find ai ts fail).
        self._n = 0
        self._drop = 0
        self._last_log = 0.0
        self._ms_cap = 0.0
        self._ms_pre = 0.0
        self._ms_enc = 0.0
        self._ms_total = 0.0

        self._worker = threading.Thread(
            target=self._encode_loop, name="bridge_encode", daemon=True
        )
        self._worker.start()
        self.get_logger().info(
            f"gemini_bridge_960 → /image {OUT_W}x{OUT_H} @{TARGET_FPS}fps "
            f"q={JPEG_Q} qos=RELIABLE compressed={int(self._compressed)} "
            f"worker=1 (CAPTURE|PRE|ENCODE overlap)"
        )

    def destroy_node(self) -> bool:
        self._stop = True
        self._wake.set()
        return super().destroy_node()

    def _queue_bgr(self, bgr: np.ndarray, stamp, frame_id: str) -> None:
        with self._lock:
            if self._pending_bgr is not None:
                self._drop += 1
            self._pending_bgr = bgr
            self._pending_stamp = stamp
            self._pending_frame_id = frame_id or "camera_color_optical_frame"
        self._wake.set()

    def _encode_loop(self) -> None:
        import cv2

        while not self._stop and rclpy.ok():
            with self._lock:
                has_pending = self._pending_bgr is not None
            if not has_pending:
                self._wake.wait(timeout=0.05)
                self._wake.clear()
                if self._stop:
                    break
                continue

            now = time.monotonic()
            wait_s = self._min_dt - (now - self._last_pub)
            if wait_s > 0.0:
                # Keep pending frame; sleep until next publish slot.
                time.sleep(min(wait_s, 0.02))
                continue

            # Reserve the slot BEFORE encode so period ~= max(min_dt, encode),
            # not min_dt+encode (that bug capped us at ~6fps when target=10).
            self._last_pub = now

            with self._lock:
                if self._pending_bgr is None:
                    continue
                bgr = self._pending_bgr
                stamp = self._pending_stamp
                frame_id = self._pending_frame_id
                self._pending_bgr = None
            t0 = time.perf_counter()
            if bgr.shape[1] != OUT_W or bgr.shape[0] != OUT_H:
                bgr = cv2.resize(
                    bgr, (OUT_W, OUT_H), interpolation=cv2.INTER_AREA
                )
            t1 = time.perf_counter()
            ok, buf = cv2.imencode(
                ".jpg", bgr, [int(cv2.IMWRITE_JPEG_QUALITY), JPEG_Q]
            )
            t2 = time.perf_counter()
            if not ok:
                continue
            jpg = CompressedImage()
            jpg.header.stamp = stamp
            jpg.header.frame_id = frame_id
            jpg.format = "jpeg"
            jpg.data = buf.tobytes()
            self.pub_jpg.publish(jpg)
            t3 = time.perf_counter()
            self._n += 1
            self._ms_pre = (t1 - t0) * 1000.0
            self._ms_enc = (t2 - t1) * 1000.0
            self._ms_total = (t3 - t0) * 1000.0
            log_now = time.monotonic()
            if log_now - self._last_log >= 3.0:
                dt = log_now - self._last_log
                fps = self._n / dt if dt > 0 else 0.0
                self.get_logger().info(
                    f"STAGE bridge fps={fps:.1f} drop={self._drop} "
                    f"CAP={self._ms_cap:.1f}ms PRE={self._ms_pre:.1f}ms "
                    f"ENCODE={self._ms_enc:.1f}ms TOTAL={self._ms_total:.1f}ms "
                    f"{OUT_W}x{OUT_H}"
                )
                self._n = 0
                self._drop = 0
                self._last_log = log_now

    def _should_capture(self) -> bool:
        """Drop early before decode/convert unless the next publish slot needs us."""
        now = time.monotonic()
        with self._lock:
            has_pending = self._pending_bgr is not None
        if has_pending:
            self._drop += 1
            return False
        # ~1 capture per publish period (leave 40ms headroom for convert+encode).
        until_slot = self._min_dt - (now - self._last_pub)
        if until_slot > 0.04:
            self._drop += 1
            return False
        return True

    def _on_jpg(self, msg: CompressedImage) -> None:
        if not self._should_capture():
            return
        t0 = time.perf_counter()
        import cv2

        arr = np.frombuffer(msg.data, dtype=np.uint8)
        bgr = cv2.imdecode(arr, cv2.IMREAD_COLOR)
        self._ms_cap = (time.perf_counter() - t0) * 1000.0
        if bgr is None:
            return
        self._queue_bgr(bgr, msg.header.stamp, msg.header.frame_id)

    def _on_img(self, msg: Image) -> None:
        if not self._should_capture():
            return
        t0 = time.perf_counter()
        import cv2

        h, w = msg.height, msg.width
        enc = (msg.encoding or "").lower()
        data = np.frombuffer(msg.data, dtype=np.uint8)
        try:
            if enc == "bgr8":
                bgr = data.reshape((h, w, 3)).copy()
            elif enc == "rgb8":
                bgr = data.reshape((h, w, 3))[:, :, ::-1].copy()
            elif enc in ("nv12", "yuv420sp", "yuv420"):
                bgr = cv2.cvtColor(
                    data.reshape((h * 3 // 2, w)), cv2.COLOR_YUV2BGR_NV12
                )
            else:
                return
        except Exception:
            return
        self._ms_cap = (time.perf_counter() - t0) * 1000.0
        self._queue_bgr(bgr, msg.header.stamp, msg.header.frame_id)


def main() -> None:
    rclpy.init()
    node = GeminiBridge960()
    executor = MultiThreadedExecutor(num_threads=2)
    executor.add_node(node)
    try:
        executor.spin()
    except KeyboardInterrupt:
        pass
    finally:
        node.destroy_node()
        executor.shutdown()
        rclpy.shutdown()


if __name__ == "__main__":
    main()
