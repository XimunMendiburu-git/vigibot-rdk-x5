#!/usr/bin/env python3
import sys
import time
import numpy as np

sys.path.insert(0, "/app/pydev_demo")
from hobot_dnn import pyeasy_dnn as dnn

LANDMARK = "/opt/tros/humble/share/face_landmarks_detection/config/faceLandmark106pts.hbm"


def bgr_to_nv12(bgr):
    import cv2

    h, w = bgr.shape[:2]
    h2, w2 = h - (h % 2), w - (w % 2)
    bgr = bgr[:h2, :w2]
    yuv = cv2.cvtColor(bgr, cv2.COLOR_BGR2YUV_I420)
    y = yuv[:h2, :]
    u = yuv[h2 : h2 + h2 // 4].reshape(h2 // 2, w2 // 2)
    v = yuv[h2 + h2 // 4 :].reshape(h2 // 2, w2 // 2)
    uv = np.empty((h2 // 2, w2), dtype=np.uint8)
    uv[:, 0::2] = u
    uv[:, 1::2] = v
    return np.vstack([y, uv]), y, uv


def grab():
    import rclpy
    from rclpy.node import Node
    from sensor_msgs.msg import Image

    rclpy.init()
    node = Node("g")
    box = {"img": None}

    def cb(msg):
        import cv2

        h, w = msg.height, msg.width
        data = np.frombuffer(msg.data, dtype=np.uint8)
        enc = (msg.encoding or "").lower()
        if enc == "rgb8":
            box["img"] = data.reshape((h, w, 3))[:, :, ::-1].copy()
        elif enc == "bgr8":
            box["img"] = data.reshape((h, w, 3)).copy()
        elif "nv12" in enc:
            box["img"] = cv2.cvtColor(data.reshape((h * 3 // 2, w)), cv2.COLOR_YUV2BGR_NV12)

    node.create_subscription(Image, "/camera/color/image_raw", cb, 10)
    t0 = time.time()
    while box["img"] is None and time.time() - t0 < 6:
        rclpy.spin_once(node, timeout_sec=0.2)
    rclpy.shutdown()
    return box["img"]


bgr = grab()
print("frame", None if bgr is None else bgr.shape)
nv12, y, uv = bgr_to_nv12(bgr)
h, w = y.shape
roi = [w // 2 - 120, h // 2 - 120, w // 2 + 120, h // 2 + 120]
print("roi", roi, "y", y.shape, "uv", uv.shape, "nv12", nv12.shape)

m = dnn.load(LANDMARK)[0]

# Exhaustive-ish trials; print stderr from DNN by catching SystemError
forms = []
forms.append(("A", [[nv12, roi]]))
forms.append(("B", [[y, uv, roi]]))
forms.append(("C", [[[y, uv], roi]]))
forms.append(("D", [nv12, roi]))
forms.append(("E", [y, uv, roi]))
forms.append(("F", [[[nv12], roi]]))
forms.append(("G", [[nv12, tuple(roi)]]))
forms.append(("H", [[nv12, np.array(roi, dtype=np.int32)]]))
# software resized crop as if non-resizer (will likely fail)
import cv2

crop = bgr[roi[1] : roi[3], roi[0] : roi[2]]
crop = cv2.resize(crop, (128, 128))
c_nv12, cy, cuv = bgr_to_nv12(crop)
forms.append(("I_crop_nv12", c_nv12))
forms.append(("J_crop_y_uv", [cy, cuv]))
forms.append(("K_crop_list", [[c_nv12, [0, 0, 128, 128]]]))

for name, arg in forms:
    try:
        if isinstance(arg, list) and name.startswith(("A", "B", "C", "F", "G", "H", "K")):
            outs = m.forward(arg)
        elif name in ("D", "E"):
            outs = m.forward(*arg) if name == "E" else m.forward(arg[0], arg[1])
        elif name == "I_crop_nv12":
            outs = m.forward(arg)
        elif name == "J_crop_y_uv":
            outs = m.forward(arg)
        else:
            outs = m.forward(arg)
        print("OK", name)
        def show(o, indent=0):
            if isinstance(o, (list, tuple)):
                print(" " * indent + f"seq[{len(o)}]")
                for i, x in enumerate(o):
                    print(" " * indent + f"[{i}]")
                    show(x, indent + 2)
            else:
                arr = np.array(getattr(o, "buffer", o))
                print(" " * indent + f"arr {arr.shape} {arr.dtype}")
        show(outs)
        break
    except Exception as e:
        print("FAIL", name, e)
