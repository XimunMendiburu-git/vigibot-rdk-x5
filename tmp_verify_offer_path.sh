#!/usr/bin/env bash
set -euo pipefail
echo "=== cup api/status ==="
curl -sS http://127.0.0.1:8012/api/status | head -c 900 || true
echo
echo "=== pause ==="
ls -l /tmp/face_bpu_pause.flag 2>&1 || echo no_pause
echo "=== markers ==="
python3 <<'PY'
src = open("/home/sunrise/cup_stereo_distance.py", encoding="utf-8").read()
gs = open("/home/sunrise/airbot/grasp_sequence.py", encoding="utf-8").read()
assert "NEVER reload YOLO" in src
assert 'step("FACE_DETECT")' in gs
assert 'step("OFFER_TO_FACE")' in gs
assert "stereo_z=" in gs
assert "YOLO unloaded + gc" in src
i_offer = src.find("phase == PHASE_GRASP and self._face_offer_active")
i_yolo = src.find("if not self._ensure_yolo()")
assert i_offer > 0 and i_yolo > i_offer, (i_offer, i_yolo)
print("OFFER_PATH_OK", "offer_gate", i_offer, "ensure_yolo", i_yolo)
print("UI_DETECT", "detection visage" in src.replace("é", "e") or "détection visage" in src)
print("UI_OFFER", "offre {" in src or 'f"offre ' in src)
PY
echo "=== env ==="
PID=$(cat /tmp/cup_stereo_distance.pid)
tr '\0' '\n' < /proc/$PID/environ | grep -E 'AIRBOT_GRASP_PUSH_M|AIRBOT_FACE_OFFER_DIST_M|AIRBOT_FACE_OFFER=' | sort
MP=$(pgrep -f '/home/sunrise/mouth_open_alert.py' | head -1 || true)
echo "mouth_pid=${MP:-none}"
if [[ -n "${MP:-}" ]]; then
  tr '\0' '\n' < /proc/$MP/environ | grep MOUTH_HOLD_S || true
fi
echo "=== procs ==="
pgrep -af 'cup_stereo_distance|mono2d_body_detection|face_landmarks_detection' | head -10
echo "=== log tail ==="
tail -15 /tmp/cup_stereo_distance.log
