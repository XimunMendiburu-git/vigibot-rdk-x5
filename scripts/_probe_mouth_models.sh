#!/usr/bin/env bash
set +e
echo '=== models face/landmark ==='
find /opt/hobot /opt/tros /app /home/sunrise -iname '*face*landmark*' 2>/dev/null
find /opt/hobot /opt/tros /app /home/sunrise -iname '*Landmark*' 2>/dev/null
find /opt/hobot /opt/tros /app -iname '*106*' 2>/dev/null
find /opt/hobot /opt/tros /app -iname '*fcos*' 2>/dev/null | head
echo '=== pydev models ==='
ls -la /app/pydev_demo/models 2>/dev/null
echo '=== python runtimes ==='
python3 - <<'PY'
import sys
sys.path.insert(0, "/app/pydev_demo")
for m in ("hbm_runtime",):
    try:
        mod = __import__(m)
        print(m, "OK", getattr(mod, "__file__", mod))
    except Exception as e:
        print(m, "FAIL", e)
try:
    from hobot_dnn import pyeasy_dnn as dnn
    print("pyeasy_dnn OK")
except Exception as e:
    print("pyeasy_dnn FAIL", e)
# Try load faceLandmark106pts.hbm
paths = [
    "/opt/tros/humble/share/face_landmarks_detection/config/faceLandmark106pts.hbm",
    "/home/sunrise/face_landmarks_run/config/faceLandmark106pts.hbm",
    "/opt/tros/humble/lib/mono2d_body_detection/config/multitask_body_head_face_hand_kps_960x544.hbm",
]
for p in paths:
    print("try", p, "exists", __import__("os").path.isfile(p))
    try:
        from hobot_dnn import pyeasy_dnn as dnn
        models = dnn.load(p)
        print("  pyeasy load OK", models)
    except Exception as e:
        print("  pyeasy load FAIL", e)
    try:
        import hbm_runtime
        m = hbm_runtime.HB_HBMRuntime(p)
        print("  hbm_runtime OK", m.model_names)
    except Exception as e:
        print("  hbm_runtime FAIL", type(e).__name__, e)
PY
echo '=== YoloRunner in cup ==='
sed -n '50,220p' /home/sunrise/cup_stereo_distance.py
echo '=== start_face script CAM ==='
grep -n 'CAM_TYPE\|mipi\|usb\|model' /home/sunrise/start_face_landmarks.sh | head -40
