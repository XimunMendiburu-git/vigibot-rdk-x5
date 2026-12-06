#!/bin/bash
# Install arm_p7_sdk + deps on RDK X5 (Python 3.10 aarch64).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VENDOR="${ROOT}/third_party"
SDK_SRC="${VENDOR}/arm_p7_sdk"
SITE="$(python3 -c 'import site; print(site.getsitepackages()[0])')"

echo "[airbot-sdk] site=$SITE"
python3 -m pip install --user -U 'pip' >/dev/null 2>&1 || true
python3 -m pip install --user 'grpcio>=1.60,<2' 'protobuf>=5,<7' 'typer>=0.9' 'loguru>=0.7' || \
  python3 -m pip install --user 'grpcio' 'protobuf' 'typer' 'loguru'

if [[ ! -d "$SDK_SRC" ]]; then
  echo "missing $SDK_SRC — copy third_party/arm_p7_sdk from the repo" >&2
  exit 1
fi

# Editable-ish install: drop package on PYTHONPATH via site .pth
PTH="${SITE}/vigibot_arm_p7_sdk.pth"
echo "$VENDOR" >"$PTH"
echo "[airbot-sdk] wrote $PTH -> $VENDOR"

python3 - <<'PY'
import arm_p7_sdk
print("arm_p7_sdk OK", getattr(arm_p7_sdk, "__version__", "?"), arm_p7_sdk.__file__)
PY

echo "[airbot-sdk] done. Test: AIRBOT_DRY_RUN=1 python3 scripts/test_airbot_readonly.py"
