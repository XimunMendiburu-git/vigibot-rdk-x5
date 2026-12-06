#!/usr/bin/env bash
set -euo pipefail
ROOT="${HOME}/vigibot-airbot"
cd "$ROOT"
export PYTHONPATH="${ROOT}/scripts:${ROOT}/third_party:${PYTHONPATH:-}"
export AIRBOT_HOST="${AIRBOT_HOST:-192.168.25.201}"
export AIRBOT_PORT="${AIRBOT_PORT:-50071}"
export AIRBOT_DRY_RUN=0

echo "[1/3] ensure grpcio"
python3 - <<'PY'
import importlib.util, subprocess, sys
if importlib.util.find_spec("grpc") is None:
    print("installing grpcio + protobuf...")
    subprocess.check_call([
        sys.executable, "-m", "pip", "install", "--user",
        "grpcio>=1.60,<2", "protobuf>=5,<7", "loguru>=0.7",
    ])
else:
    import grpc
    print("grpcio", grpc.__version__)
PY

echo "[2/3] read-only"
AIRBOT_DRY_RUN=0 python3 scripts/test_airbot_readonly.py

echo "[3/3] nudge (+15mm Z then back)"
AIRBOT_ALLOW_MOTION=1 AIRBOT_DRY_RUN=0 python3 scripts/test_airbot_nudge.py
