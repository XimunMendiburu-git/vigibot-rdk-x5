#!/bin/bash
# Measure MJPEG snapshot cadence during YOLO seek then stereo (person as cup for test).
set -e
echo "=== restart cup with person class (stereo stress test) ==="
sed -i 's/\r$//' /home/sunrise/cup_stereo_distance.py
rm -f /tmp/mouth_open_alert.flag /tmp/cup_seek_active.flag /tmp/face_bpu_pause.flag
for pid in $(pgrep -f '/home/sunrise/[c]up_stereo_distance.py' || true); do
  kill "$pid" 2>/dev/null || true
done
fuser -k 8012/tcp 2>/dev/null || true
sleep 2
set +u
source /opt/ros/humble/setup.bash
source /opt/tros/humble/setup.bash
set -u
# person → enter stereo quickly to stress YOLO+depth together
export CUP_CLASS_NAMES="person,cup,bottle,wine glass,bowl"
export CUP_SCORE_TH=0.25
export CUP_CONFIRM_N=1
export CUP_SEEK_TIMEOUT_S=60
export CUP_FOUND_HOLD_S=20
export CUP_MJPEG_MAX_FPS=12
export CUP_LEFT_MAX_HZ=10
nohup python3 /home/sunrise/cup_stereo_distance.py >/tmp/cup_stereo_distance.log 2>&1 &
echo "cup=$!"
sleep 1
pgrep -af '/home/sunrise/[c]up_stereo_distance.py' || true
sleep 4

rm -f /tmp/mouth_open_alert.flag
sleep 0.2
touch /tmp/mouth_open_alert.flag

phase=""
for i in $(seq 1 40); do
  phase=$(python3 -c 'import json;print(json.load(open("/tmp/cup_seek_status.json")).get("phase"))')
  msg=$(python3 -c 'import json;print(json.load(open("/tmp/cup_seek_status.json")).get("message","")[:70])')
  echo "t=$i phase=$phase msg=$msg"
  if [ "$phase" = "stereo_ranging" ] || [ "$phase" = "found" ]; then
    break
  fi
  sleep 1
done

echo "=== fps sample 12 x 0.25s (phase=$phase) ==="
prev=""
gaps=""
changed=0
declare -a ts_list
for i in $(seq 1 12); do
  t0=$(date +%s%N)
  curl -s -o /tmp/_fps$i.jpg "http://127.0.0.1:8012/snapshot.jpg?ts=$t0"
  md5=$(md5sum /tmp/_fps$i.jpg | awk '{print $1}')
  ctrl=$(curl -s http://127.0.0.1:8012/api/control)
  seq=$(python3 -c "import json,sys;print(json.load(sys.stdin)['seq'])" <<<"$ctrl")
  echo "i=$i seq=$seq md5=$md5"
  if [ -n "$prev" ] && [ "$md5" != "$prev" ]; then changed=$((changed+1)); fi
  prev=$md5
  ts_list+=("$t0")
  sleep 0.25
done
echo "md5_changes=$changed / 11"
python3 - <<'PY'
import json,time
st=json.load(open("/tmp/cup_seek_status.json"))
print("final_phase", st.get("phase"), "dist_cm", st.get("distance_cm"), "msg", (st.get("message") or "")[:80])
PY
curl -s http://127.0.0.1:8012/api/control; echo
tail -n 15 /tmp/cup_stereo_distance.log
