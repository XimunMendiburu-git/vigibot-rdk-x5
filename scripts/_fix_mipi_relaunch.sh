#!/bin/bash
# Kill stacks, reset cam path, relaunch Face → mouth → Gemini cup.
set +e
export PATH=/usr/sbin:/usr/bin:/sbin:/bin:$PATH

log() { echo "[$(date -Iseconds)] $*"; }

log "=== STOP ALL STACKS ==="
for f in /tmp/mouth_open_alert.pid /tmp/cup_stereo_distance.pid /tmp/face_landmarks_launch.pid /tmp/cup_stereo_pipeline.pgid; do
  if [ -f "$f" ]; then kill "$(cat "$f")" 2>/dev/null || true; rm -f "$f"; fi
done
# Broad kill (avoid matching this script)
pgrep -af 'mouth_open_alert\.py|cup_stereo_distance\.py' | awk '{print $1}' | while read -r p; do kill -9 "$p" 2>/dev/null || true; done
pgrep -af 'orbbec_camera|gemini_330|start_gemini_cup' | awk '{print $1}' | while read -r p; do kill -9 "$p" 2>/dev/null || true; done
pgrep -af 'stereonet_model|mipi_cam_dual|start_stereo_cup' | awk '{print $1}' | while read -r p; do kill -9 "$p" 2>/dev/null || true; done
pgrep -af 'face_landmarks_detection|mono2d_body|hobot_codec|ros2 launch face_landmarks' | awk '{print $1}' | while read -r p; do kill -9 "$p" 2>/dev/null || true; done
pgrep -af '/opt/tros/humble/lib/websocket/websocket' | awk '{print $1}' | while read -r p; do kill -9 "$p" 2>/dev/null || true; done
pgrep -af '/opt/tros/humble/lib/mipi_cam/mipi_cam' | awk '{print $1}' | while read -r p; do kill -9 "$p" 2>/dev/null || true; done
pgrep -af 'sbin/nginx -p' | awk '{print $1}' | while read -r p; do kill "$p" 2>/dev/null || true; done
pgrep -af 'ros2 topic hz /hbmem' | awk '{print $1}' | while read -r p; do kill -9 "$p" 2>/dev/null || true; done
rm -f /tmp/cup_seek_active.flag /tmp/cup_stereo_pipeline.lock /tmp/cup_stereo_pipeline.pgid \
  /tmp/cup_seek_status.json /tmp/mouth_open_alert.flag /tmp/face_landmarks_launch.pid
sleep 2

log "=== RESTART cam-service ==="
echo sunrise | sudo -S systemctl restart cam-service.service
sleep 3
systemctl is-active cam-service.service
ps -p "$(systemctl show -p MainPID --value cam-service.service)" -o pid,cmd 2>/dev/null || true

log "=== I2C SCAN (camera buses) ==="
for n in 0 2 3 4 5 6; do
  echo "----- bus $n -----"
  echo sunrise | sudo -S i2cdetect -y "$n" 2>/dev/null | head -9
done

log "=== MIPI HOST STATUS ==="
for h in /sys/class/vps/mipi_host0 /sys/class/vps/mipi_host1 /sys/class/vps/mipi_host2 /sys/class/vps/mipi_host3; do
  echo "----- $h -----"
  if [ -d "$h" ]; then
    ls "$h"
    for f in status info name; do
      [ -f "$h/$f" ] && echo "$f=$(cat "$h/$f" 2>/dev/null)"
    done
  fi
done

log "=== sensor_num=$(cat /sys/module/hobot_sensor/parameters/sensor_num 2>/dev/null) ==="
log "=== settle 5s before face ==="
sleep 5

log "=== START FACE LANDMARKS ==="
bash /home/sunrise/start_face_landmarks.sh
sleep 10

log "=== FACE CHECK ==="
pgrep -af 'mipi_cam|face_landmarks_detection|nginx' | head -20 || true
grep -E 'cap capture|mipinode init|mipi_cam-1|using mipi|process has died' /tmp/face_landmarks_launch.log | tail -20
ss -ltn | grep ':8000' || true

set +u
# shellcheck disable=SC1091
source /opt/tros/humble/setup.bash >/dev/null 2>&1
set -u
timeout 8 ros2 topic info /hbmem_img 2>&1 | head -20
timeout 8 ros2 topic hz /hbmem_img 2>&1 | head -8

MIPI_OK=0
if pgrep -f '/opt/tros/humble/lib/mipi_cam/mipi_cam' >/dev/null; then
  MIPI_OK=1
fi
PUBS=$(timeout 5 ros2 topic info /hbmem_img 2>/dev/null | awk '/Publisher count:/{print $3}')
if [ "${PUBS:-0}" -ge 1 ] 2>/dev/null; then
  MIPI_OK=1
fi

if [ "$MIPI_OK" -ne 1 ]; then
  log "=== MIPI still down — second attempt after cam-service + longer settle ==="
  pgrep -af 'face_landmarks_detection|mono2d_body|hobot_codec|ros2 launch face_landmarks|/opt/tros/humble/lib/mipi_cam/mipi_cam|/opt/tros/humble/lib/websocket/websocket|sbin/nginx -p' \
    | awk '{print $1}' | while read -r p; do kill -9 "$p" 2>/dev/null || true; done
  echo sunrise | sudo -S systemctl restart cam-service.service
  sleep 8
  bash /home/sunrise/start_face_landmarks.sh
  sleep 12
  pgrep -af 'mipi_cam|face_landmarks' | head -15 || true
  grep -E 'cap capture|mipinode init|process has died|using mipi' /tmp/face_landmarks_launch.log | tail -15
  timeout 8 ros2 topic info /hbmem_img 2>&1 | head -15
  timeout 8 ros2 topic hz /hbmem_img 2>&1 | head -8
  if pgrep -f '/opt/tros/humble/lib/mipi_cam/mipi_cam' >/dev/null; then
    MIPI_OK=1
  fi
  PUBS=$(timeout 5 ros2 topic info /hbmem_img 2>/dev/null | awk '/Publisher count:/{print $3}')
  if [ "${PUBS:-0}" -ge 1 ] 2>/dev/null; then
    MIPI_OK=1
  fi
fi

if [ "$MIPI_OK" -ne 1 ]; then
  log "=== MIPI STILL FAIL — soft reboot required next ==="
  echo "MIPI_FAIL=1" >/tmp/mipi_fix_result.env
  exit 2
fi

log "=== START MOUTH + CUP (Gemini) ==="
export CUP_FORCE_DEMO=0
export CUP_ALLOW_DEMO_FALLBACK=0
bash /home/sunrise/start_mouth_open_alert.sh
echo sunrise | sudo -S bash /home/sunrise/inject_mouth_overlay.sh 2>/dev/null || true
bash /home/sunrise/start_cup_seek.sh
sleep 4

log "=== FINAL VERIFY ==="
ss -ltn | grep -E ':8000|:8011|:8012' || true
pgrep -af 'mipi_cam|face_landmarks_detection|mouth_open_alert|cup_stereo|orbbec' | head -20 || true
timeout 6 ros2 topic hz /hbmem_img 2>&1 | head -6
curl -sS --max-time 2 http://127.0.0.1:8011/status; echo
curl -sS --max-time 2 http://127.0.0.1:8012/status 2>/dev/null; echo
tail -n 5 /tmp/cup_stereo_distance.log 2>/dev/null
echo "MIPI_FAIL=0" >/tmp/mipi_fix_result.env
log "DONE OK"
