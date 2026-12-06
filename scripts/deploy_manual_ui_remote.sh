#!/usr/bin/env bash
# Run ON the board after pscp of airbot_manual_ui.py + inject/start scripts.
set -eo pipefail
AIR="${AIRBOT_ROOT:-/home/sunrise/vigibot-airbot}"
mkdir -p "$AIR/scripts/airbot"

# Prefer package path; also keep a home copy for quick restart.
if [[ -f /home/sunrise/airbot_manual_ui.py ]]; then
  cp -a /home/sunrise/airbot_manual_ui.py "$AIR/scripts/airbot_manual_ui.py"
fi
if [[ -f /tmp/airbot_manual_ui.py ]]; then
  cp -a /tmp/airbot_manual_ui.py "$AIR/scripts/airbot_manual_ui.py"
  cp -a /tmp/airbot_manual_ui.py /home/sunrise/airbot_manual_ui.py
fi
for f in inject_manual_control_overlay.sh start_airbot_manual_ui.sh; do
  if [[ -f /tmp/$f ]]; then
    cp -a "/tmp/$f" "/home/sunrise/$f"
    cp -a "/tmp/$f" "$AIR/scripts/$f"
  fi
  if [[ -f /home/sunrise/$f ]]; then
    cp -a "/home/sunrise/$f" "$AIR/scripts/$f" 2>/dev/null || true
  fi
done

chmod +x \
  /home/sunrise/airbot_manual_ui.py \
  /home/sunrise/start_airbot_manual_ui.sh \
  /home/sunrise/inject_manual_control_overlay.sh \
  "$AIR/scripts/airbot_manual_ui.py" \
  "$AIR/scripts/start_airbot_manual_ui.sh" \
  "$AIR/scripts/inject_manual_control_overlay.sh" 2>/dev/null || true

# Strip CRLF if copied from Windows
for f in /home/sunrise/airbot_manual_ui.py /home/sunrise/start_airbot_manual_ui.sh \
         /home/sunrise/inject_manual_control_overlay.sh \
         "$AIR/scripts/airbot_manual_ui.py" "$AIR/scripts/start_airbot_manual_ui.sh" \
         "$AIR/scripts/inject_manual_control_overlay.sh"; do
  [[ -f "$f" ]] || continue
  tr -d '\r' <"$f" >"${f}.lf" && mv "${f}.lf" "$f"
done
chmod +x /home/sunrise/start_airbot_manual_ui.sh /home/sunrise/inject_manual_control_overlay.sh \
  "$AIR/scripts/start_airbot_manual_ui.sh" "$AIR/scripts/inject_manual_control_overlay.sh"

bash /home/sunrise/start_airbot_manual_ui.sh
sleep 1
echo sunrise | sudo -S bash /home/sunrise/inject_manual_control_overlay.sh

echo "==== status ===="
curl -sS --max-time 3 http://127.0.0.1:8014/api/status || echo "status fail"
echo
echo "==== overlay.js ===="
curl -sS --max-time 2 -o /dev/null -w "overlay HTTP %{http_code}\n" http://127.0.0.1:8014/overlay.js
echo "==== inject marker ===="
grep -n airbot-manual-ui /opt/tros/humble/lib/websocket/webservice/html/TogetheROS/index.html | head -8 || true
echo "==== ports (usb0 untouched) ===="
ss -ltn | grep -E ':8000|:8011|:8012|:8013|:8014|:8015' || true
ip -4 addr show usb0 | head -3 || true
