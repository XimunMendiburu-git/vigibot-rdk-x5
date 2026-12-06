#!/usr/bin/env python3
"""YOLO modelzoo .bin → stable face ROI for faceLandmark106pts.hbm.

Fixes vs first version:
  - stable track_id (IoU match, not ++ every frame)
  - YOLO throttled; ROI reused with matching image timestamps
  - face ROI clamped to landmark filter limits (avoids 'Move far from sensor')
  - single best face only
"""
from __future__ import annotations

import os
import sys
import time
from typing import Optional

import numpy as np
import rclpy
from rclpy.node import Node
from rclpy.qos import qos_profile_sensor_data
from sensor_msgs.msg import Image
from ai_msgs.msg import PerceptionTargets, Target, Roi

sys.path.insert(0, os.environ.get("CUP_PYDEV_ROOT", "/app/pydev_demo"))

COCO_PERSON = 0
MODEL = os.environ.get(
    "FACE_YOLO_MODEL",
    "/opt/hobot/model/x5/basic/yolov5s_v7_640x640_nv12.bin",
)
SCORE = float(os.environ.get("FACE_YOLO_SCORE", "0.40"))
IMG_TOPIC = os.environ.get("FACE_IMAGE_TOPIC", "/image_raw")
OUT_TOPIC = os.environ.get("FACE_BODY_TOPIC", "/hobot_mono2d_body_detection")
# Run heavy YOLO at most this often (Hz). ROI is republished every frame.
YOLO_HZ = float(os.environ.get("FACE_YOLO_HZ", "4.0"))
# Landmark node rejects oversized ROIs ("Move far from sensor").
ROI_MAX = int(os.environ.get("FACE_ROI_MAX", "200"))
ROI_MIN = int(os.environ.get("FACE_ROI_MIN", "72"))


def _iou(a: list[float], b: list[float]) -> float:
    ax0, ay0, ax1, ay1 = a
    bx0, by0, bx1, by1 = b
    ix0, iy0 = max(ax0, bx0), max(ay0, by0)
    ix1, iy1 = min(ax1, bx1), min(ay1, by1)
    iw, ih = max(0.0, ix1 - ix0), max(0.0, iy1 - iy0)
    inter = iw * ih
    if inter <= 0:
        return 0.0
    area_a = max(1.0, (ax1 - ax0) * (ay1 - ay0))
    area_b = max(1.0, (bx1 - bx0) * (by1 - by0))
    return inter / (area_a + area_b - inter)


class YoloFaceRoi(Node):
    def __init__(self) -> None:
        super().__init__("yolo_face_roi_pub")
        import hbm_runtime
        import utils.preprocess_utils as pre_utils
        import utils.postprocess_utils as post_utils

        self._pre = pre_utils
        self._post = post_utils
        self.model = hbm_runtime.HB_HBMRuntime(MODEL)
        self.model_name = self.model.model_names[0]
        self.input_names = self.model.input_names[self.model_name]
        self.output_names = self.model.output_names[self.model_name]
        self.input_shapes = self.model.input_shapes[self.model_name]
        self.output_quants = self.model.output_quants[self.model_name]
        self.input_H = self.input_shapes[self.input_names[0]][2]
        self.input_W = self.input_shapes[self.input_names[0]][3]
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

        self.pub = self.create_publisher(PerceptionTargets, OUT_TOPIC, 10)
        # Match /image_raw RELIABLE (bridge publisher).
        self.create_subscription(Image, IMG_TOPIC, self._on_img, 10)
        self._frame_i = 0
        self._last_yolo_t = 0.0
        self._last_log = 0.0
        self._busy = False
        # Stable track: track_id -> last face xyxy
        self._track_id = 1
        self._face_xyxy: Optional[list[float]] = None  # x0,y0,x1,y1
        self._face_score = 0.0
        self._miss = 0
        self.get_logger().info(
            f"YOLO face-ROI ready model={MODEL} yolo_hz={YOLO_HZ} "
            f"roi_max={ROI_MAX} in={IMG_TOPIC} out={OUT_TOPIC}"
        )

    def _image_to_bgr(self, msg: Image) -> Optional[np.ndarray]:
        import cv2

        h, w = msg.height, msg.width
        enc = (msg.encoding or "").lower()
        data = np.frombuffer(msg.data, dtype=np.uint8)
        try:
            if enc == "bgr8":
                return data.reshape((h, w, 3))
            if enc == "rgb8":
                return data.reshape((h, w, 3))[:, :, ::-1].copy()
            if enc in ("nv12", "yuv420sp", "yuv420"):
                return cv2.cvtColor(
                    data.reshape((h * 3 // 2, w)), cv2.COLOR_YUV2BGR_NV12
                )
        except Exception:
            return None
        return None

    def _detect_persons(self, bgr: np.ndarray) -> list[list[float]]:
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
        xyxy_boxes, score, cls = self._post.filter_predictions(pred, SCORE)
        if len(score) == 0:
            return []
        keep = self._post.NMS(xyxy_boxes, score, cls, 0.45)
        xyxy = self._post.scale_coords_back(
            xyxy_boxes[keep],
            img_w, img_h, self.input_W, self.input_H, self.resize_type,
        )
        boxes = []
        for box, c, s in zip(xyxy, cls[keep], score[keep]):
            if int(c) != COCO_PERSON:
                continue
            boxes.append(
                [float(box[0]), float(box[1]), float(box[2]), float(box[3]), float(s)]
            )
        boxes.sort(key=lambda b: (b[2] - b[0]) * (b[3] - b[1]) * b[4], reverse=True)
        return boxes

    def _person_to_face(self, person: list[float], w: int, h: int) -> list[float]:
        """Upper-body → face box, clamped for faceLandmark106pts filter."""
        x0, y0, x1, y1, _sc = person
        bw, bh = max(1.0, x1 - x0), max(1.0, y1 - y0)
        # Tighter head crop (MIPI multitask faces were smaller / centered).
        fx0 = x0 + 0.18 * bw
        fx1 = x1 - 0.18 * bw
        fy0 = y0 + 0.02 * bh
        fy1 = y0 + 0.30 * bh
        side = max(fx1 - fx0, fy1 - fy0)
        side = float(np.clip(side, ROI_MIN, ROI_MAX))
        cx = 0.5 * (fx0 + fx1)
        cy = fy0 + 0.45 * (fy1 - fy0)
        fx0 = cx - side / 2
        fy0 = cy - side / 2
        fx1 = cx + side / 2
        fy1 = cy + side / 2
        # Keep inside frame
        if fx0 < 0:
            fx1 -= fx0
            fx0 = 0
        if fy0 < 0:
            fy1 -= fy0
            fy0 = 0
        if fx1 > w - 1:
            fx0 -= fx1 - (w - 1)
            fx1 = w - 1
        if fy1 > h - 1:
            fy0 -= fy1 - (h - 1)
            fy1 = h - 1
        fx0 = float(np.clip(fx0, 0, w - 2))
        fy0 = float(np.clip(fy0, 0, h - 2))
        fx1 = float(np.clip(fx1, fx0 + ROI_MIN, w - 1))
        fy1 = float(np.clip(fy1, fy0 + ROI_MIN, h - 1))
        # Final max side clamp
        if fx1 - fx0 > ROI_MAX:
            mid = 0.5 * (fx0 + fx1)
            fx0, fx1 = mid - ROI_MAX / 2, mid + ROI_MAX / 2
        if fy1 - fy0 > ROI_MAX:
            mid = 0.5 * (fy0 + fy1)
            fy0, fy1 = mid - ROI_MAX / 2, mid + ROI_MAX / 2
        return [
            float(np.clip(fx0, 0, w - 2)),
            float(np.clip(fy0, 0, h - 2)),
            float(np.clip(fx1, 1, w - 1)),
            float(np.clip(fy1, 1, h - 1)),
        ]

    def _update_track(self, face: list[float], score: float) -> None:
        if self._face_xyxy is None or _iou(self._face_xyxy, face) < 0.15:
            # New track — keep same id 1 for single-face UX (no counter creep).
            self._track_id = 1
        # EMA smooth box to stabilize keypoints
        if self._face_xyxy is None:
            self._face_xyxy = face
        else:
            a = 0.55
            self._face_xyxy = [
                a * face[i] + (1 - a) * self._face_xyxy[i] for i in range(4)
            ]
        self._face_score = score
        self._miss = 0

    def _publish_roi(self, header) -> None:
        out = PerceptionTargets()
        out.header = header
        out.fps = 0
        if self._face_xyxy is not None:
            x0, y0, x1, y1 = self._face_xyxy
            t = Target()
            t.type = "person"
            t.track_id = self._track_id
            roi = Roi()
            roi.type = "face"
            roi.rect.x_offset = int(max(0, x0))
            roi.rect.y_offset = int(max(0, y0))
            roi.rect.width = int(max(1, x1 - x0))
            roi.rect.height = int(max(1, y1 - y0))
            roi.confidence = float(self._face_score)
            t.rois.append(roi)
            out.targets.append(t)
        self.pub.publish(out)

    def _on_img(self, msg: Image) -> None:
        if self._busy:
            return
        self._busy = True
        try:
            self._frame_i += 1
            bgr = self._image_to_bgr(msg)
            if bgr is None:
                return
            h, w = bgr.shape[:2]
            now = time.monotonic()
            min_dt = 1.0 / max(0.5, YOLO_HZ)
            do_yolo = (now - self._last_yolo_t) >= min_dt

            if do_yolo:
                self._last_yolo_t = now
                try:
                    persons = self._detect_persons(bgr)
                except Exception as e:
                    self.get_logger().warn(f"yolo fail: {e}")
                    persons = []
                if persons:
                    face = self._person_to_face(persons[0], w, h)
                    self._update_track(face, persons[0][4])
                else:
                    self._miss += 1
                    if self._miss >= 8:
                        self._face_xyxy = None

            # Always publish AI msg with THIS image stamp (landmark sync).
            self._publish_roi(msg.header)

            if now - self._last_log > 3.0:
                self._last_log = now
                has = self._face_xyxy is not None
                self.get_logger().info(
                    f"frame={self._frame_i} face={'yes' if has else 'no'} "
                    f"track={self._track_id} yolo_hz~{YOLO_HZ}"
                )
        finally:
            self._busy = False


def main() -> None:
    rclpy.init()
    node = YoloFaceRoi()
    try:
        rclpy.spin(node)
    except KeyboardInterrupt:
        pass
    finally:
        node.destroy_node()
        rclpy.shutdown()


if __name__ == "__main__":
    main()
