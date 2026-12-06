#!/usr/bin/env bash
# Trigger Accueil once and show limit logs (moves the arm slowly).
set -euo pipefail
echo "==== POST /api/pose accueil ===="
curl -sS --max-time 90 -X POST http://127.0.0.1:8014/api/pose \
  -H 'Content-Type: application/json' \
  -d '{"name":"accueil"}' || true
echo
sleep 0.5
echo "==== log lines for pose limits ===="
grep -E 'named_pose\[|pose accueil limits|pose home limits|HOME_' /tmp/airbot_manual_ui.log | tail -20
echo "==== status last_ok ===="
python3 - <<'PY'
import json, urllib.request
raw = urllib.request.urlopen("http://127.0.0.1:8014/api/status", timeout=3).read()
s = json.loads(raw).get("status", {})
print("last_ok", s.get("last_ok"))
print("last_error", s.get("last_error"))
print("message", (s.get("status") or s).get("message") if False else s.get("message"))
print("armed", s.get("armed"), "dry_run", s.get("dry_run"))
PY
pgrep -af cup_stereo_distance.py | head -1 || true
