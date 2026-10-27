#!/usr/bin/env bash
set -euo pipefail
DST=/usr/local/vigiclient/local-ap
sed -i 's/\r$//' /tmp/vigi-portal.py /tmp/index.html /tmp/control.html \
  /tmp/style.css /tmp/portal.js /tmp/control.js /tmp/theme.js \
  /tmp/manifest.webmanifest /tmp/run-ap.sh \
  /tmp/vigi-ap.service /tmp/vigi-portal.service /tmp/ap.env.example 2>/dev/null || true

cp /tmp/vigi-portal.py "$DST/vigi-portal.py"
cp /tmp/index.html /tmp/control.html /tmp/style.css /tmp/portal.js \
  /tmp/control.js /tmp/theme.js /tmp/manifest.webmanifest "$DST/static/"
cp /tmp/run-ap.sh "$DST/run-ap.sh"
chmod +x "$DST/run-ap.sh"

if [[ ! -f "$DST/ap.env" ]]; then
  python3 - <<'PY'
import json
from pathlib import Path
ssid, password = "Robot-X5", "robotx5ap"
p = Path("/etc/vigibot/robot.json")
if p.is_file():
    try:
        d = json.loads(p.read_text(encoding="utf-8"))
        n = str(d.get("NAME") or "").strip()
        pw = str(d.get("PASSWORD") or "").strip()
        if n:
            ssid = n[:32]
        if len(pw) >= 8:
            password = pw[:63]
    except Exception:
        pass
out = Path("/usr/local/vigiclient/local-ap/ap.env")
out.write_text(
    f"AP_SSID={ssid}\nAP_PASS={password}\nAP_ADDR=10.42.0.1\nSYNC_ROBOT=1\n",
    encoding="utf-8",
)
out.chmod(0o600)
print(f"seeded ap.env ssid={ssid}")
PY
fi

if [[ -f /tmp/vigi-ap.service ]]; then
  cp /tmp/vigi-ap.service /etc/systemd/system/vigi-ap.service
fi
if [[ -f /tmp/vigi-portal.service ]]; then
  cp /tmp/vigi-portal.service /etc/systemd/system/vigi-portal.service
fi
systemctl daemon-reload
systemctl restart vigi-portal
sleep 1
systemctl is-active vigi-portal
curl -sS -o /dev/null -w "index %{http_code}\n" http://127.0.0.1/
curl -sS -o /dev/null -w "control %{http_code}\n" http://127.0.0.1/control
curl -sS -o /dev/null -w "manifest %{http_code}\n" http://127.0.0.1/manifest.webmanifest
