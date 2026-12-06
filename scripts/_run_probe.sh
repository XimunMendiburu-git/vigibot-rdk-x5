#!/usr/bin/env bash
set -eu
ROOT="$HOME/vigibot-airbot"
# Prefer real pip loguru over broken shim
if [ -d "$ROOT/third_party/loguru" ]; then
  mv "$ROOT/third_party/loguru" "$ROOT/third_party/loguru_shim_bak" || true
fi
export PYTHONPATH="$HOME/.local/lib/python3.10/site-packages:$ROOT/scripts:$ROOT/third_party"
python3 - <<'PY'
import loguru
print("loguru", loguru.__file__)
PY
sed -i 's/\r$//' "$ROOT/scripts/_probe_arm_fsm.py"
python3 "$ROOT/scripts/_probe_arm_fsm.py"
