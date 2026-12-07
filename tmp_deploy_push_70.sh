#!/usr/bin/env bash
# Install push_base 0.70 m (−10 cm from 0.80); restart cup seek only.
set -euo pipefail
export HOME=/home/sunrise
AIR=/home/sunrise/vigibot-airbot

echo "==== $(date -Iseconds) deploy_push_70 BEGIN ===="

install_lf() {
  local src="$1" dst="$2"
  [ -f "$src" ] || { echo "MISSING $src"; return 1; }
  mkdir -p "$(dirname "$dst")"
  tr -d '\r' <"$src" >"${dst}.lf"
  mv "${dst}.lf" "$dst"
  echo "installed $dst"
}

install_lf /tmp/_deploy_grasp_sequence.py /home/sunrise/airbot/grasp_sequence.py
install_lf /tmp/_deploy_grasp_sequence.py "$AIR/scripts/airbot/grasp_sequence.py" || true
install_lf /tmp/_deploy_start_cup_seek.sh /home/sunrise/start_cup_seek.sh
chmod +x /home/sunrise/start_cup_seek.sh

python3 -m py_compile /home/sunrise/airbot/grasp_sequence.py && echo GS_OK

grep -q 'AIRBOT_GRASP_PUSH_M=.*0\.70' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_GRASP_RETREAT_M=.*0\.70' /home/sunrise/start_cup_seek.sh
grep -q 'AIRBOT_GRASP_PUSH_MAX_M=.*0\.95' /home/sunrise/start_cup_seek.sh
grep -q '0\.70' /home/sunrise/airbot/grasp_sequence.py
grep -q '0\.95' /home/sunrise/airbot/grasp_sequence.py
echo "LOCAL_MARKERS_OK"

python3 - <<'PY'
from airbot.grasp_sequence import GraspSequence
class _A: pass
gs = GraspSequence.__new__(GraspSequence)
import os
for k in ("AIRBOT_GRASP_PUSH_M","AIRBOT_GRASP_RETREAT_M","AIRBOT_GRASP_PUSH_MAX_M","AIRBOT_GRASP_Z_M"):
    os.environ.pop(k, None)
GraspSequence.__init__(gs, _A())
assert abs(gs.push_m - 0.70) < 1e-9, gs.push_m
assert abs(gs.retreat_m - 0.70) < 1e-9, gs.retreat_m
assert abs(gs.push_max_m - 0.95) < 1e-9, gs.push_max_m
assert gs.push_max_m >= 0.95
p25 = gs.adaptive_push_m(0.25)
p30 = gs.adaptive_push_m(0.30)
assert abs(p25 - 0.70) < 1e-6, p25
assert abs(p30 - 0.75) < 1e-6, p30
assert p25 < gs.push_max_m - 0.01, "base must not sit on MAX clamp"
print("ADAPTIVE_OK push@0.25=", p25, "push@0.30=", p30, "max=", gs.push_max_m)
print("NO_CLAMP_AT_BASE ok")
PY

# Stop cup seek — keep :8014
if [ -f /tmp/cup_stereo_distance.pid ]; then
  kill "$(cat /tmp/cup_stereo_distance.pid)" 2>/dev/null || true
fi
sleep 1
pkill -f '/home/sunrise/cup_stereo_distance.py' 2>/dev/null || true
sleep 1
rm -f /tmp/cup_stereo_distance.pid /tmp/cup_seek_active.flag /tmp/airbot_estop.flag
: >/tmp/cup_stereo_distance.log

# Clear sticky shell overrides so defaults from start script win.
unset AIRBOT_GRASP_PUSH_M AIRBOT_GRASP_RETREAT_M AIRBOT_GRASP_PUSH_MAX_M || true
export AIRBOT_FOLLOW_ONLY=0
export AIRBOT_ENABLE=1
export AIRBOT_GRASP_PUSH_M=0.70
export AIRBOT_GRASP_RETREAT_M=0.70
export AIRBOT_GRASP_PUSH_MAX_M=0.95
bash /home/sunrise/start_cup_seek.sh
sleep 4
PID=$(cat /tmp/cup_stereo_distance.pid)
echo "cup_pid=$PID"
tr '\0' '\n' < /proc/$PID/environ | grep -E 'AIRBOT_GRASP_PUSH_M|AIRBOT_GRASP_RETREAT_M|AIRBOT_GRASP_PUSH_MAX_M|AIRBOT_GRASP_Z_M' | sort

python3 - <<'PY'
import os
d={}
pid=open("/tmp/cup_stereo_distance.pid").read().strip()
raw=open(f"/proc/{pid}/environ","rb").read().split(b"\0")
for x in raw:
  if b"=" in x:
    k,v=x.split(b"=",1); d[k.decode()]=v.decode()
push=float(d["AIRBOT_GRASP_PUSH_M"])
retreat=float(d["AIRBOT_GRASP_RETREAT_M"])
mx=float(d["AIRBOT_GRASP_PUSH_MAX_M"])
assert abs(push-0.70)<1e-6 and abs(retreat-0.70)<1e-6, (push,retreat)
assert abs(mx-0.95)<1e-6, mx
assert push < mx - 0.05, "PUSH would clamp against MAX"
print(f"PROOF_ENV PUSH={push} RETREAT={retreat} MAX={mx} headroom={mx-push:.2f}m OK")
print(f"PID={pid}")
PY

pgrep -af 'cup_stereo_distance' || true
echo "==== $(date -Iseconds) deploy_push_70 DONE ===="
