#!/usr/bin/env bash
set +e
echo '=== video devices ==='
ls -la /dev/video* /dev/media* 2>/dev/null || echo none
v4l2-ctl --list-devices 2>/dev/null || true
echo '=== hobot_dnn pkg ==='
ls -la /usr/local/lib/python3.10/dist-packages/hobot_dnn/
python3 - <<'PY'
import hobot_dnn, pkgutil, glob, os
print("modules", [m.name for m in pkgutil.iter_modules(hobot_dnn.__path__)])
for p in glob.glob("/usr/local/lib/python3.10/dist-packages/hobot_dnn/*"):
    print(p, os.path.getsize(p) if os.path.isfile(p) else "dir")
PY
echo '=== strings roi ==='
strings /usr/local/lib/python3.10/dist-packages/hobot_dnn/*.so 2>/dev/null | grep -iE 'roi|RoiInfer|hbDNN' | sort -u | head -40
echo '=== dnn_node headers ==='
ls /opt/tros/humble/include/dnn_node 2>/dev/null | head
grep -RIn 'RoiInfer\|roi_infer\|Resizer' /opt/tros/humble/include/dnn_node 2>/dev/null | head -30
echo '=== usb cam launch ==='
ls /opt/tros/humble/share/hobot_usb_cam/launch 2>/dev/null
grep -n 'CAM_TYPE\|usb\|mipi' /opt/tros/humble/share/face_landmarks_detection/launch/body_det_face_landmarks_det.launch.py | head -40
