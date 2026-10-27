#!/usr/bin/env bash
echo "=== services ==="
systemctl is-active vigi-ap vigi-portal
echo "=== hostapd ==="
grep -E '^ssid=|^wpa_passphrase=' /run/vigi-ap-hostapd.conf
echo "=== ap.env ==="
grep -E '^AP_SSID=|^SYNC_ROBOT=' /usr/local/vigiclient/local-ap/ap.env
echo "=== api ==="
curl -sS http://127.0.0.1/api/status > /tmp/vigi-status.json
python3 - <<'PY'
import json
d = json.load(open("/tmp/vigi-status.json"))
print("ap.ssid=", d.get("ap", {}).get("ssid"))
id_ = d.get("identity") or {}
print("sync=", id_.get("sync"), "robot=", id_.get("robot_name"))
PY
curl -sS -o /dev/null -w "control %{http_code}\n" http://127.0.0.1/control
curl -sS -o /dev/null -w "style %{http_code}\n" http://127.0.0.1/style.css
