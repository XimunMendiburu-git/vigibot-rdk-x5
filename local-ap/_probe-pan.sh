#!/usr/bin/env bash
set -euo pipefail
python3 <<'PY'
import json, socket, time, urllib.request

def api(**kw):
    body = json.dumps({
        "drive": 0, "turn": 0, "pan": 0, "tilt": 0,
        "claw": 0, "grip": 0, "buzzer": False, **kw,
    }).encode()
    urllib.request.urlopen(
        urllib.request.Request(
            "http://127.0.0.1/api/drive",
            data=body,
            headers={"Content-Type": "application/json"},
        ),
        timeout=2,
    )
    print("api", kw)

print("=== API pan sweep ===")
for p in [0, 50, 100, 50, 0, -50, -100, -50, 0]:
    api(pan=p)
    time.sleep(0.55)

print("=== raw sock pan sweep ===")
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect("/run/vigi-gpio.sock")
for us in [1500, 1900, 2300, 1500, 1100, 700, 1500]:
    s.sendall(f"servo 5 {us}\n".encode())
    print("sock", us)
    time.sleep(0.55)
s.close()
print("done")
PY
