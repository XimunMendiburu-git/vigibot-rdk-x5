#!/usr/bin/env bash
set -euo pipefail
for f in vigi-encode-stereo.cpp vigi-encode-stereo.sh vigi_camera.h vigi_tap.h; do
  sed -i 's/\r$//' "/tmp/$f"
done
cp /tmp/vigi-encode-stereo.cpp /usr/local/vigiclient/vigi-encode-stereo.cpp
cp /tmp/vigi-encode-stereo.sh /usr/local/vigiclient/vigi-encode-stereo.sh
cp /tmp/vigi_camera.h /usr/local/vigiclient/vigi_camera.h
chmod +x /usr/local/vigiclient/vigi-encode-stereo.sh

INC=/home/sunrise/x5-hobot-spdev/src/clang
g++ -O2 -std=c++17 \
  /usr/local/vigiclient/vigi-encode-stereo.cpp \
  -o /usr/local/vigiclient/vigi-encode-stereo \
  -I"$INC" -I/usr/local/vigiclient \
  -lx264 -lspcdev -lopencv_world -lpthread
chmod +x /usr/local/vigiclient/vigi-encode-stereo
ls -l /usr/local/vigiclient/vigi-encode-stereo

python3 - <<'PY'
import json
from pathlib import Path
path = Path("/usr/local/vigiclient/sys.json")
data = json.loads(path.read_text())
stereo = [
    "/usr/local/vigiclient/vigi-encode-stereo.sh ",
    "WIDTH ",
    "HEIGHT ",
    "FPS ",
    "BITRATE",
]
cmds = data.setdefault("CMDDIFFUSION", [])
changed = False
if len(cmds) < 4:
    cmds.append(stereo)
    changed = True
elif cmds[3] != stereo:
    cmds[3] = stereo
    changed = True
if changed:
    path.write_text(json.dumps(data, indent=1) + "\n")
    print("sys.json CMDDIFFUSION source 3 updated")
else:
    print("sys.json already has stereo source 3")
print(data["CMDDIFFUSION"])
PY
