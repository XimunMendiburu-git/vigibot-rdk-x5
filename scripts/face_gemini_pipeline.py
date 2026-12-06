#!/usr/bin/env python3
"""Face on Gemini — 960x544 TROS-native, landmarks burned into JPEG.

Hobot websocket smart-overlay often mismatches resolution; we therefore:
  - process + publish NV12/JPEG at 960x544 (same pixel space as kps)
  - draw face ROI + 106 kps onto the JPEG ourselves
  - set websocket only_show_image:=True (no second overlay)

Mouth detector still consumes /hobot_face_landmarks_detection.
"""
from __future__ import annotations

import json
import os
import sys
import threading
import time
from typing import Optional

import numpy as np
import rclpy
from rclpy.node import Node
from rclpy.qos import HistoryPolicy, QoSProfile, ReliabilityPolicy
from sensor_msgs.msg import CompressedImage, Image
from ai_msgs.msg import PerceptionTargets, Target, Roi
from std_msgs.msg import Header

sys.path.insert(0, os.environ.get("CUP_PYDEV_ROOT", "/app/pydev_demo"))

COCO_PERSON = 0
MODEL = os.environ.get(
    "FACE_YOLO_MODEL", "/opt/hobot/model/x5/basic/yolov5s_v7_640x640_nv12.bin"
)
SCORE = float(os.environ.get("FACE_YOLO_SCORE", "0.25"))
# TROS / Face Landmarks native size on X5 (matches MIPI demos).
OUT_W = int(os.environ.get("FACE_HBMEM_W", "960"))
OUT_H = int(os.environ.get("FACE_HBMEM_H", "544"))
TARGET_FPS = float(os.environ.get("FACE_BRIDGE_FPS", "8"))
YOLO_HZ = float(os.environ.get("FACE_YOLO_HZ", "4"))
ROI_MAX = int(os.environ.get("FACE_ROI_MAX", "160"))
ROI_MIN = int(os.environ.get("FACE_ROI_MIN", "80"))
JPEG_Q = int(os.environ.get("FACE_JPEG_QUALITY", "45"))
COLOR_TOPIC = os.environ.get("CUP_LEFT_IMAGE_TOPIC", "/camera/color/image_raw")
KPS_TOPIC = os.environ.get(
    "FACE_KPS_OUT_TOPIC", "/hobot_face_landmarks_detection"
)
CUP_STATUS = os.environ.get("CUP_STATUS_JSON", "/tmp/cup_seek_status.json")
CUP_ACTIVE_FLAG = os.environ.get("CUP_SEEK_ACTIVE_FLAG", "/tmp/cup_seek_active.flag")

REL = QoSProfile(
    reliability=ReliabilityPolicy.RELIABLE,
    history=HistoryPolicy.KEEP_LAST,
    depth=1,
)


class FaceGeminiPipeline(Node):
    def __init__(self) -> None:
        super().__init__("face_gemini_pipeline")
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
        # Prefer dual BPU task affinity when runtime accepts it (cup YOLO style).
        raw_cores = os.environ.get("FACE_BPU_CORES", os.environ.get("CUP_BPU_CORES", "0,1"))
        try:
            cores = [int(x) for x in raw_cores.split(",") if x.strip() != ""]
            if cores:
                self.model.set_scheduling_params(
                    bpu_cores={self.model_name: cores},
                    priority={self.model_name: 0},
                )
                self.get_logger().info(f"YOLO face ROI bpu_cores={cores}")
        except Exception as e:
            self.get_logger().warn(f"bpu_cores set skipped: {e}")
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

        self.pub_jpg = self.create_publisher(CompressedImage, "/image", REL)
        self.pub_raw = self.create_publisher(Image, "/image_raw", REL)
        self.pub_ai = self.create_publisher(
            PerceptionTargets, "/hobot_mono2d_body_detection", REL
        )
        self.create_subscription(Image, COLOR_TOPIC, self._on_img, REL)
        self.create_subscription(PerceptionTargets, KPS_TOPIC, self._on_kps, REL)

        self._lock = threading.Lock()
        self._latest_bgr: Optional[np.ndarray] = None
        self._frame_id = "camera_color_optical_frame"
        self._face_xyxy: Optional[list[float]] = None
        self._face_score = 0.0
        self._miss = 0
        self._kps_xy: Optional[list[tuple[float, float]]] = None
        self._kps_t = 0.0
        self._stop = False
        self._cam_n = 0
        self._pub_n = 0
        self._cam_t0 = time.monotonic()
        self._last_log = 0.0
        self._pub_ms = 0.0

        threading.Thread(target=self._yolo_loop, daemon=True).start()
        threading.Thread(target=self._pub_loop, daemon=True).start()
        self.get_logger().info(
            f"face_gemini_pipeline ready out={OUT_W}x{OUT_H} "
            f"fps={TARGET_FPS} yolo={YOLO_HZ}Hz "
            f"(burn kps into JPEG, websocket image-only)"
        )

    def destroy_node(self) -> bool:
        self._stop = True
        return super().destroy_node()

    def _cup_owns_bpu(self) -> bool:
        if os.path.isfile(CUP_ACTIVE_FLAG):
            return True
        try:
            with open(CUP_STATUS, "r", encoding="utf-8") as f:
                phase = str(json.load(f).get("phase", "idle")).lower()
            return phase not in ("idle", "error", "")
        except Exception:
            return False

    def _to_bgr(self, msg: Image) -> Optional[np.ndarray]:
        import cv2

        h, w = msg.height, msg.width
        enc = (msg.encoding or "").lower()
        data = np.frombuffer(msg.data, dtype=np.uint8)
        try:
            if enc == "bgr8":
                return data.reshape((h, w, 3)).copy()
            if enc == "rgb8":
                return data.reshape((h, w, 3))[:, :, ::-1].copy()
            if enc in ("nv12", "yuv420sp", "yuv420"):
                return cv2.cvtColor(
                    data.reshape((h * 3 // 2, w)), cv2.COLOR_YUV2BGR_NV12
                )
        except Exception:
            return None
        return None

    def _bgr_to_nv12_bytes(self, bgr: np.ndarray) -> bytes:
        import cv2

        h, w = bgr.shape[:2]
        yuv = cv2.cvtColor(bgr, cv2.COLOR_BGR2YUV_I420).reshape(-1)
        ys = h * w
        u = yuv[ys : ys + ys // 4]
        v = yuv[ys + ys // 4 :]
        nv = np.empty(ys + ys // 2, dtype=np.uint8)
        nv[:ys] = yuv[:ys]
        nv[ys::2] = u
        nv[ys + 1 :: 2] = v
        return nv.tobytes()

    def _detect_best_person(self, bgr: np.ndarray) -> Optional[list[float]]:
        img_h, img_w = bgr.shape[:2]
        resize_img = self._pre.resized_image(
            bgr, self.input_W, self.input_H, self.resize_type
        )
        y, uv = self._pre.bgr_to_nv12_planes(resize_img)
        nv12 = np.concatenate(
            (y.astype(np.uint8).reshape(-1), uv.astype(np.uint8).reshape(-1)), axis=0
        ).reshape((1, self.input_H * 3 // 2, self.input_W, 1))
        inp = {self.model_name: {self.input_names[0]: nv12}}
        outputs = self.model.run(inp)[self.model_name]
        fp32 = self._post.dequantize_outputs(outputs, self.output_quants)
        pred = self._post.decode_outputs(
            self.output_names, fp32, self.strides, self.anchors, 80
        )
        xyxy_boxes, score, cls = self._post.filter_predictions(pred, SCORE)
        if len(score) == 0:
            return None
        keep = self._post.NMS(xyxy_boxes, score, cls, 0.45)
        xyxy = self._post.scale_coords_back(
            xyxy_boxes[keep],
            img_w, img_h, self.input_W, self.input_H, self.resize_type,
        )
        best = None
        best_key = -1.0
        for box, c, s in zip(xyxy, cls[keep], score[keep]):
            if int(c) != COCO_PERSON:
                continue
            x0, y0, x1, y1 = map(float, box)
            key = (x1 - x0) * (y1 - y0) * float(s)
            if key > best_key:
                best_key = key
                best = [x0, y0, x1, y1, float(s)]
        return best

    def _person_to_face(self, person: list[float], w: int, h: int) -> list[float]:
        x0, y0, x1, y1, _ = person
        bw, bh = max(1.0, x1 - x0), max(1.0, y1 - y0)
        fx0 = x0 + 0.18 * bw
        fx1 = x1 - 0.18 * bw
        fy0 = y0 + 0.02 * bh
        fy1 = y0 + 0.28 * bh
        side = float(np.clip(max(fx1 - fx0, fy1 - fy0), ROI_MIN, ROI_MAX))
        cx = 0.5 * (fx0 + fx1)
        cy = fy0 + 0.45 * (fy1 - fy0)
        fx0, fy0 = cx - side / 2, cy - side / 2
        fx1, fy1 = cx + side / 2, cy + side / 2
        return [
            float(np.clip(fx0, 2, w - 4)),
            float(np.clip(fy0, 2, h - 4)),
            float(np.clip(fx1, fx0 + ROI_MIN, w - 2)),
            float(np.clip(fy1, fy0 + ROI_MIN, h - 2)),
        ]

    def _kps_quality_ok(self, xy: list[tuple[float, float]]) -> bool:
        if len(xy) < 106:
            return False
        xs = [p[0] for p in xy]
        ys = [p[1] for p in xy]
        if max(xs) - min(xs) < 24 or max(ys) - min(ys) < 28:
            return False
        # Mouth width (84-90)
        mw = abs(xy[90][0] - xy[84][0])
        if mw < 10 or mw > 280:
            return False
        return True

    def _on_kps(self, msg: PerceptionTargets) -> None:
        """Cache landmarks for JPEG burn-in + tighten face ROI from kps."""
        best = None
        for t in msg.targets:
            for p in t.points:
                if p.type in ("face_kps", "face_landmarks", "landmarks") or len(
                    p.point
                ) >= 106:
                    if best is None or len(p.point) > len(best):
                        best = p.point
        if best is None or len(best) < 106:
            return
        xy = [(float(p.x), float(p.y)) for p in best]
        if not self._kps_quality_ok(xy):
            with self._lock:
                self._kps_xy = None
            return
        xs = [p[0] for p in xy]
        ys = [p[1] for p in xy]
        pad = 18.0
        box = [
            float(np.clip(min(xs) - pad, 2, OUT_W - 4)),
            float(np.clip(min(ys) - pad, 2, OUT_H - 4)),
            float(np.clip(max(xs) + pad, ROI_MIN, OUT_W - 2)),
            float(np.clip(max(ys) + pad, ROI_MIN, OUT_H - 2)),
        ]
        # Keep square-ish and within ROI_MAX.
        side = float(
            np.clip(max(box[2] - box[0], box[3] - box[1]), ROI_MIN, ROI_MAX)
        )
        cx = 0.5 * (box[0] + box[2])
        cy = 0.5 * (box[1] + box[3])
        box = [
            float(np.clip(cx - side / 2, 2, OUT_W - 4)),
            float(np.clip(cy - side / 2, 2, OUT_H - 4)),
            float(np.clip(cx + side / 2, ROI_MIN, OUT_W - 2)),
            float(np.clip(cy + side / 2, ROI_MIN, OUT_H - 2)),
        ]
        with self._lock:
            self._kps_xy = xy
            self._kps_t = time.monotonic()
            # Snap ROI to landmarks (kills person→face heuristic drift).
            if self._face_xyxy is None:
                self._face_xyxy = box
            else:
                a = 0.65
                self._face_xyxy = [
                    a * box[i] + (1.0 - a) * self._face_xyxy[i] for i in range(4)
                ]
            self._miss = 0

    def _draw_overlay(
        self,
        bgr: np.ndarray,
        face: Optional[list[float]],
        kps: Optional[list[tuple[float, float]]],
    ) -> np.ndarray:
        import cv2

        out = bgr
        if face is not None:
            x0, y0, x1, y1 = map(int, face)
            cv2.rectangle(out, (x0, y0), (x1, y1), (0, 220, 255), 2)
        if kps is not None:
            for x, y in kps:
                cv2.circle(out, (int(x), int(y)), 1, (0, 255, 80), -1)
            # Mouth highlight
            for i in (84, 90, 87, 93, 98, 102):
                if i < len(kps):
                    cv2.circle(
                        out, (int(kps[i][0]), int(kps[i][1])), 2, (0, 80, 255), -1
                    )
        # Debug resolution tag (confirms display space).
        cv2.putText(
            out,
            f"{OUT_W}x{OUT_H}",
            (12, 28),
            cv2.FONT_HERSHEY_SIMPLEX,
            0.7,
            (255, 255, 255),
            2,
            cv2.LINE_AA,
        )
        return out

    def _on_img(self, msg: Image) -> None:
        import cv2

        bgr = self._to_bgr(msg)
        if bgr is None:
            return
        if bgr.shape[1] != OUT_W or bgr.shape[0] != OUT_H:
            bgr = cv2.resize(bgr, (OUT_W, OUT_H), interpolation=cv2.INTER_AREA)
        with self._lock:
            self._latest_bgr = bgr
            self._frame_id = msg.header.frame_id or "camera_color_optical_frame"
            self._cam_n += 1

    def _yolo_loop(self) -> None:
        period = 1.0 / max(0.5, YOLO_HZ)
        while not self._stop:
            t0 = time.monotonic()
            if self._cup_owns_bpu():
                time.sleep(0.2)
                continue
            # If fresh landmarks exist, skip YOLO (ROI already refined).
            with self._lock:
                kps_age = time.monotonic() - self._kps_t if self._kps_xy else 1e9
                bgr = None if self._latest_bgr is None else self._latest_bgr.copy()
            if kps_age < 0.8:
                time.sleep(0.05)
                continue
            if bgr is not None:
                try:
                    person = self._detect_best_person(bgr)
                except Exception as e:
                    self.get_logger().warn(f"yolo: {e}")
                    person = None
                with self._lock:
                    if person is not None:
                        h, w = bgr.shape[:2]
                        det = self._person_to_face(person, w, h)
                        if self._face_xyxy is None:
                            self._face_xyxy = det
                        else:
                            jump = abs(det[0] - self._face_xyxy[0]) + abs(
                                det[1] - self._face_xyxy[1]
                            )
                            a = 1.0 if jump > 40 else 0.7
                            self._face_xyxy = [
                                a * det[i] + (1.0 - a) * self._face_xyxy[i]
                                for i in range(4)
                            ]
                        self._face_score = person[4]
                        self._miss = 0
                    else:
                        self._miss += 1
                        if self._miss >= 8:
                            self._face_xyxy = None
                            self._kps_xy = None
            time.sleep(max(0.0, period - (time.monotonic() - t0)))

    def _pub_loop(self) -> None:
        import cv2

        period = 1.0 / max(1.0, TARGET_FPS)
        while not self._stop:
            t0 = time.monotonic()
            cup_busy = self._cup_owns_bpu()
            with self._lock:
                bgr = None if self._latest_bgr is None else self._latest_bgr.copy()
                frame_id = self._frame_id
                face = None if self._face_xyxy is None else list(self._face_xyxy)
                score = self._face_score
                kps = None if self._kps_xy is None else list(self._kps_xy)
                kps_age = time.monotonic() - self._kps_t if self._kps_xy else 1e9

            if bgr is None:
                time.sleep(0.02)
                continue
            if kps_age > 1.0:
                kps = None

            header = Header()
            header.stamp = self.get_clock().now().to_msg()
            header.frame_id = frame_id

            if cup_busy or face is None:
                vis = self._draw_overlay(bgr, None, None)
                ok, buf = cv2.imencode(
                    ".jpg", vis, [int(cv2.IMWRITE_JPEG_QUALITY), JPEG_Q]
                )
                if ok:
                    jpg = CompressedImage()
                    jpg.header = header
                    jpg.format = "jpeg"
                    jpg.data = buf.tobytes()
                    self.pub_jpg.publish(jpg)
                    self._pub_n += 1
            else:
                x0, y0, x1, y1 = face
                x0i = max(0, int(x0))
                y0i = max(0, int(y0))
                wi = max(1, int(x1 - x0))
                hi = max(1, int(y1 - y0))
                if x0i + wi > OUT_W:
                    wi = OUT_W - x0i
                if y0i + hi > OUT_H:
                    hi = OUT_H - y0i

                ai = PerceptionTargets()
                ai.header = header
                ai.fps = int(TARGET_FPS)
                t = Target()
                t.type = "person"
                t.track_id = 1
                roi = Roi()
                roi.type = "face"
                roi.rect.x_offset = x0i
                roi.rect.y_offset = y0i
                roi.rect.width = wi
                roi.rect.height = hi
                roi.confidence = float(score)
                t.rois.append(roi)
                ai.targets.append(t)
                self.pub_ai.publish(ai)

                # Clean NV12 for landmarks (no drawings).
                raw = Image()
                raw.header = header
                raw.height = OUT_H
                raw.width = OUT_W
                raw.encoding = "nv12"
                raw.is_bigendian = 0
                raw.step = OUT_W
                raw.data = self._bgr_to_nv12_bytes(bgr)
                self.pub_raw.publish(raw)

                # JPEG with burned-in overlay = pixel-perfect vs processed frame.
                vis = self._draw_overlay(bgr, face, kps)
                ok, buf = cv2.imencode(
                    ".jpg", vis, [int(cv2.IMWRITE_JPEG_QUALITY), JPEG_Q]
                )
                if ok:
                    jpg = CompressedImage()
                    jpg.header = header
                    jpg.format = "jpeg"
                    jpg.data = buf.tobytes()
                    self.pub_jpg.publish(jpg)

                self._pub_ms += (time.monotonic() - t0) * 1000.0
                self._pub_n += 1

            now = time.monotonic()
            if now - self._last_log > 3.0:
                with self._lock:
                    cam_n = self._cam_n
                    cam_t0 = self._cam_t0
                    has = self._face_xyxy is not None
                    has_k = self._kps_xy is not None
                    self._cam_n = 0
                    self._cam_t0 = now
                dt = max(0.001, now - cam_t0)
                pn = max(1, self._pub_n)
                self.get_logger().info(
                    f"cam={cam_n/dt:.1f}Hz pub={self._pub_n/dt:.1f}Hz "
                    f"pub_ms={self._pub_ms/pn:.0f} face={'Y' if has else 'N'} "
                    f"kps={'Y' if has_k else 'N'} cup={'Y' if cup_busy else 'N'} "
                    f"out={OUT_W}x{OUT_H}"
                )
                self._pub_n = 0
                self._pub_ms = 0.0
                self._last_log = now

            time.sleep(max(0.0, period - (time.monotonic() - t0)))


def main() -> None:
    rclpy.init()
    node = FaceGeminiPipeline()
    try:
        rclpy.spin(node)
    except KeyboardInterrupt:
        pass
    finally:
        node._stop = True
        node.destroy_node()
        rclpy.shutdown()


if __name__ == "__main__":
    main()
