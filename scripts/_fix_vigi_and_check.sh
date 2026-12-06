#!/usr/bin/env bash
set -eu
python3 - <<'PY'
from pathlib import Path
root = Path("/usr/local/vigiclient")
for p in root.rglob("*"):
    if not p.is_file():
        continue
    if p.suffix in {".sh", ".py", ".service", ".js"} or p.name in {
        "vigicron",
        "vigiupdate.sh",
        "install.sh",
    }:
        try:
            b = p.read_bytes()
            if b"\r" in b:
                p.write_bytes(b.replace(b"\r\n", b"\n").replace(b"\r", b"\n"))
                print("fixed", p)
        except Exception as e:
            print("skip", p, e)
PY

# Build encoder if possible
INC=""
for d in /home/sunrise/x5-hobot-spdev/src/include /opt/hobot/include; do
  if [[ -d "$d" ]]; then INC="$d"; break; fi
done
cd /usr/local/vigiclient
if [[ ! -x ./vigi-encode-x264 ]]; then
  echo "building vigi-encode-x264 INC=$INC"
  set +e
  g++ -O2 -std=c++17 vigi-encode-x264.cpp -o vigi-encode-x264 \
    ${INC:+-I"$INC"} -I. -lx264 -lspcdev -lpthread 2>/tmp/encbuild.log
  rc=$?
  set -e
  if [[ $rc -ne 0 ]]; then
    g++ -O2 -std=c++17 vigi-encode-x264.cpp -o vigi-encode-x264 \
      ${INC:+-I"$INC"} -I. -lx264 -lpthread 2>>/tmp/encbuild.log || true
  fi
  [[ -x ./vigi-encode-x264 ]] && echo "encoder OK" || { echo "encoder FAIL"; tail -30 /tmp/encbuild.log; }
fi

systemctl restart vigiclient
sleep 6
echo "STATUS=$(systemctl is-active vigiclient)"
journalctl -u vigiclient -n 50 --no-pager | tail -50
ps aux | grep -E 'clientrobotpi|vigi-encode' | grep -v grep | head
python3 - <<'PY'
import json
from pathlib import Path
d=json.loads(Path("/etc/vigibot/robot.json").read_text())
print("ROBOT", d.get("NAME"), d.get("PASSWORD"))
PY
