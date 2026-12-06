#!/bin/bash
set +e
echo "==== LIVE $(date -Iseconds) ===="
echo "=== cpu ==="
ps -eo pid,pcpu,comm,args --sort=-pcpu | head -12
echo "=== procs face ==="
pgrep -af "gemini_bridge_960|mono2d_body_detection|face_landmarks_detection|hobot_codec_republish|mouth_open|cup_stereo" | grep -v pgrep
echo "=== bridge ==="
tail -5 /tmp/gemini_bridge_960.log
echo "=== mono delay/fps ==="
tail -8 /tmp/mono2d_body.log
echo "=== landmarks recent ==="
tail -15 /tmp/face_landmarks_gemini.log | grep -E 'find ai|input fps|infer'
echo "=== mouth ==="
curl -sS --max-time 2 http://127.0.0.1:8011/status; echo
tail -8 /tmp/mouth_open_alert.log
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
set -u
export RMW_IMPLEMENTATION=rmw_fastrtps_cpp
export FASTRTPS_DEFAULT_PROFILES_FILE=/tmp/fastdds_udp_orbbec.xml
export RMW_FASTRTPS_USE_QOS_FROM_XML=1
echo "=== sample 6 mono msgs ==="
timeout 15 python3 - <<'PY'
import rclpy, time
from collections import Counter
from ai_msgs.msg import PerceptionTargets
rclpy.init()
node = rclpy.create_node("live_rois")
ctr = Counter(); n=0; faces=0
def cb(msg):
    global n, faces
    n += 1
    types=[]
    for t in msg.targets:
        for r in t.rois:
            ctr[r.type]+=1
            types.append(f"{r.type}({int(r.rect.width)}x{int(r.rect.height)}@{int(r.rect.x_offset)},{int(r.rect.y_offset)})")
            if r.type=="face": faces+=1
    print(f"mono#{n} targets={len(msg.targets)} rois={types}")
    if n>=6: raise SystemExit
node.create_subscription(PerceptionTargets, "/hobot_mono2d_body_detection", cb, 10)
t0=time.time()
while time.time()-t0 < 12 and n<6:
    rclpy.spin_once(node, timeout_sec=0.4)
print("SUMMARY", dict(ctr), "msgs", n, "face_msgs_hits", faces)
node.destroy_node(); rclpy.shutdown()
PY
echo "=== sample landmarks ==="
timeout 12 python3 - <<'PY'
import rclpy, time
from ai_msgs.msg import PerceptionTargets
rclpy.init()
node=rclpy.create_node("live_lm")
n=0; good=0
def cb(msg):
    global n,good
    n+=1
    kps=0
    for t in msg.targets:
        for p in t.points:
            if len(p.point)>=100 or p.type in ("face_kps","face_landmarks","landmarks"):
                kps=len(p.point); good+=1
    print(f"lm#{n} targets={len(msg.targets)} kps={kps}")
    if n>=6: raise SystemExit
node.create_subscription(PerceptionTargets, "/hobot_face_landmarks_detection", cb, 10)
t0=time.time()
while time.time()-t0<10 and n<6:
    rclpy.spin_once(node, timeout_sec=0.4)
print("LM_SUMMARY msgs",n,"good",good)
node.destroy_node(); rclpy.shutdown()
PY
echo DONE