#!/bin/bash
set +e
export HOME=/home/sunrise
LOG=/tmp/face_fix_raw5.log
exec >"$LOG" 2>&1
echo "==== $(date -Iseconds) face RAW/5fps/sync1 BEGIN ===="
sed -i 's/\r$//' /home/sunrise/start_face_landmarks_gemini.sh \
  /home/sunrise/resume_face_bpu.sh \
  /home/sunrise/_restart_face_udp.sh \
  /home/sunrise/gemini_bridge_960.py
chmod +x /home/sunrise/start_face_landmarks_gemini.sh /home/sunrise/resume_face_bpu.sh
rm -f /tmp/face_bpu_pause.flag /tmp/mouth_open_alert.flag /tmp/cup_seek_active.flag

export FACE_IS_SYNC_MODE=1
export FACE_COLOR_COMPRESSED=0
export FACE_BRIDGE_FPS=5
export FACE_JPEG_QUALITY=45
export FACE_CODEC_FPS=30
bash /home/sunrise/start_face_landmarks_gemini.sh

echo "==== post-verify $(date -Iseconds) ===="
echo "=== bridge mode ==="
grep -E 'sub raw|sub compressed|STAGE bridge|qos=' /tmp/gemini_bridge_960.log | tail -8
echo "=== find-ai fail rate (last 30s window via log) ==="
grep -c 'find ai ts' /tmp/face_landmarks_gemini.log 2>/dev/null || true
grep -E 'input fps|infer time' /tmp/face_landmarks_gemini.log | tail -10
echo "=== mono rois 8s ==="
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
set -u
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
export RMW_FASTRTPS_USE_QOS_FROM_XML=1
timeout 12 python3 - <<'PY'
import rclpy, time
from ai_msgs.msg import PerceptionTargets
rclpy.init()
n = rclpy.create_node("probe_rois")
stats = {"msgs":0, "with_face":0, "with_body":0, "types":{}}
def cb(msg):
    stats["msgs"] += 1
    for t in msg.targets:
        for r in t.rois:
            stats["types"][r.type] = stats["types"].get(r.type, 0) + 1
            if r.type == "face":
                stats["with_face"] += 1
            if r.type == "body":
                stats["with_body"] += 1
    if stats["msgs"] >= 8:
        raise SystemExit
n.create_subscription(PerceptionTargets, "/hobot_mono2d_body_detection", cb, 10)
t0 = time.time()
while time.time() - t0 < 10:
    rclpy.spin_once(n, timeout_sec=0.5)
    if stats["msgs"] >= 8:
        break
print("ROI_STATS", stats)
n.destroy_node(); rclpy.shutdown()
PY

echo "=== landmarks kps 10s ==="
timeout 12 python3 - <<'PY'
import rclpy, time
from ai_msgs.msg import PerceptionTargets
rclpy.init()
n = rclpy.create_node("probe_lm")
stats = {"msgs":0, "with_kps":0, "kps_n":0}
def cb(msg):
    stats["msgs"] += 1
    for t in msg.targets:
        for p in t.points:
            if p.type in ("face_kps","face_landmarks","landmarks") or len(p.point)==106:
                stats["with_kps"] += 1
                stats["kps_n"] = len(p.point)
                print(f"KPS_OK msg#{stats['msgs']} targets={len(msg.targets)} n={len(p.point)} type={p.type}")
                if stats["with_kps"] >= 2:
                    raise SystemExit
n.create_subscription(PerceptionTargets, "/hobot_face_landmarks_detection", cb, 10)
t0 = time.time()
while time.time() - t0 < 10:
    rclpy.spin_once(n, timeout_sec=0.5)
    if stats["with_kps"] >= 2:
        break
print("LM_STATS", stats)
n.destroy_node(); rclpy.shutdown()
PY

echo "=== mouth ==="
sleep 3
curl -sS --max-time 2 http://127.0.0.1:8011/status; echo
tail -15 /tmp/mouth_open_alert.log
echo "==== $(date -Iseconds) END ===="