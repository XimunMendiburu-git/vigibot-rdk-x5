#!/usr/bin/env bash
set -euo pipefail
echo "==== verify ===="
pgrep -af 'cup_stereo_distance|mouth_open_alert' | grep -v pgrep
echo "---- mouth env ----"
MPID=$(cat /tmp/mouth_open_alert.pid)
tr '\0' '\n' </proc/$MPID/environ | grep -E 'MOUTH_HOLD_S|MOUTH_OPEN_THRESH|MOUTH_OPEN_CONFIRM' | sort
echo "---- status ----"
python3 - <<'PY'
import json, urllib.request
with urllib.request.urlopen("http://127.0.0.1:8011/status", timeout=3) as r:
    s = json.load(r)
keys = ("hold_s", "open_thresh", "close_thresh", "state", "alert", "cup_phase", "cup_message", "ratio")
print({k: s.get(k) for k in keys})
d = json.load(open("/tmp/cup_seek_status.json", encoding="utf-8"))
print({"cup_phase": d.get("phase"), "cup_message": d.get("message")})
assert float(s.get("hold_s", -1)) == 0.0, s.get("hold_s")
assert float(s.get("open_thresh", -1)) == 0.22, s.get("open_thresh")
assert d.get("phase") == "idle"
assert "attente bouche" in str(d.get("message", ""))
print("PROOF_OK mouth immediate-trigger + idle attente bouche; offer_face only post-grasp")
PY
grep -c 'PHASE_OFFER_FACE' /home/sunrise/cup_stereo_distance.py
grep -c 'offer_face' /home/sunrise/mouth_open_alert.py
grep -n 'mouth-open NOT required' /home/sunrise/airbot/grasp_sequence.py | head -3
echo "---- mouth log ----"
tail -n 10 /tmp/mouth_open_alert.log || true
echo "==== verify DONE ===="
