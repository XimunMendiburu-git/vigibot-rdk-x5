#!/usr/bin/env bash
# Stop stale seekers, home AIRBOT to accueil, restart single live cup follow.
set -euo pipefail
export HOME=/home/sunrise
cd /home/sunrise

echo "=== 1) Probe AIRBOT gRPC ==="
python3 - <<'PY'
import socket, time
host, port = "192.168.25.201", 50071
ok = False
for i in range(1, 31):
    s = socket.socket()
    s.settimeout(1.5)
    try:
        s.connect((host, port))
        s.close()
        print(f"GRPC_OK attempt={i}")
        ok = True
        break
    except Exception as e:
        print(f"GRPC_WAIT attempt={i} err={type(e).__name__}:{e}")
        time.sleep(2)
if not ok:
    raise SystemExit("GRPC_FAIL after retries")
PY

echo "=== 2) Stop stale cup/mouth_tube/teleop (keep mouth_open_alert if possible) ==="
pkill -f ee_teleop_bridge.py 2>/dev/null || true
pkill -9 -f mouth_tube 2>/dev/null || true
pkill -9 -f '/home/sunrise/[c]up_stereo_distance.py' 2>/dev/null || true
# Also kill any alternate path copies
pkill -9 -f 'cup_stereo_distance.py' 2>/dev/null || true
fuser -k 8012/tcp 2>/dev/null || true
rm -f /tmp/mouth_open_alert.flag /tmp/cup_seek_active.flag /tmp/airbot_estop.flag /tmp/cup_stereo_distance.pid
sleep 2
echo "remaining seekers:"
pgrep -af 'cup_stereo_distance|mouth_tube|ee_teleop' | grep -v bash || echo NONE

echo "=== 3) Home AIRBOT (accueil pose) ==="
set +u
source /opt/ros/humble/setup.bash 2>/dev/null || true
source /opt/tros/humble/setup.bash 2>/dev/null || true
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
set -u
export PYTHONPATH="/home/sunrise:/home/sunrise/vigibot-airbot/third_party:${PYTHONPATH:-}"
export AIRBOT_HOST=192.168.25.201
export AIRBOT_PORT=50071
export AIRBOT_DRY_RUN=0
export AIRBOT_FORCE_LIVE=1
export AIRBOT_CLIENT_NAME="rdk-x5-home-$(date +%s)"

python3 - <<'PY'
import os, sys, time, traceback
sys.path[:0] = ["/home/sunrise", "/home/sunrise/vigibot-airbot/scripts", "/home/sunrise/vigibot-airbot/third_party"]

# Prefer local airbot package
try:
    from airbot.driver import AirbotArm
    from airbot.poses import SAFE_POSES
except Exception:
    from scripts.airbot.driver import AirbotArm  # type: ignore
    from scripts.airbot.poses import SAFE_POSES  # type: ignore

print("SAFE_POSES:", list(SAFE_POSES.keys()))
print("client:", os.environ.get("AIRBOT_CLIENT_NAME"))

arm = AirbotArm(dry_run=False, client_name=os.environ["AIRBOT_CLIENT_NAME"])
# Retry connect a few times after reboot
last = None
for i in range(1, 16):
    try:
        st = arm.connect(timeout_s=8.0)
        print(f"CONNECT_OK attempt={i} msg={st.message} connected={st.connected} dry_run={st.dry_run}")
        print(f"q_before={[round(x,3) for x in st.q]}")
        print(f"tcp_before={[round(x,3) for x in st.tcp]}")
        break
    except Exception as e:
        last = e
        print(f"CONNECT_WAIT attempt={i}: {e}")
        time.sleep(2)
else:
    print("CONNECT_FAIL:", last)
    raise SystemExit(2)

# Inspect SDK for any native home if present
sdk_home = None
if arm._client is not None:
    for name in ("home", "go_home", "move_home", "product_home", "homing", "move_to_home"):
        if hasattr(arm._client, name):
            sdk_home = name
            break
print("sdk_home_method:", sdk_home or "NONE")

try:
    arm.arm()
    print("ARMED ok")
    if sdk_home:
        fn = getattr(arm._client, sdk_home)
        print(f"calling SDK {sdk_home}() ...")
        try:
            r = fn()
            print(f"SDK {sdk_home} result={r!r}")
            time.sleep(2.0)
        except TypeError:
            # maybe needs args — fall through to named pose
            print(f"SDK {sdk_home} signature mismatch — using apply_named_pose(accueil)")
            ok = arm.apply_named_pose("accueil", blocking=True)
            print(f"accueil move ok={ok}")
        except Exception as e:
            print(f"SDK home failed ({e}) — fallback accueil")
            ok = arm.apply_named_pose("accueil", blocking=True)
            print(f"accueil move ok={ok}")
    else:
        ok = arm.apply_named_pose("accueil", blocking=True)
        print(f"accueil move ok={ok}")
    time.sleep(0.5)
    st = arm.read_state()
    print(f"q_after={[round(x,3) for x in st.q]}")
    print(f"tcp_after={[round(x,3) for x in st.tcp]}")
    # Compare to accueil target
    target = SAFE_POSES["accueil"]["q"]
    err = sum(abs(a - b) for a, b in zip(st.q, target))
    print(f"HOME_ERR_SUM={err:.4f}")
    if err < 0.35:
        print("HOME_SUCCESS")
    else:
        print("HOME_PARTIAL (pose may still be settling)")
finally:
    try:
        arm.disarm()
        print("DISARMED")
    except Exception as e:
        print("disarm warn:", e)
    try:
        arm.close()
    except Exception:
        pass
PY

echo "=== 4) Restart Gemini if needed + single cup seeker (live) ==="
# Ensure Gemini pipeline script exists / camera bridge if needed
if ! pgrep -af 'gemini_bridge|orbbec_camera|component_container' | grep -v bash >/dev/null; then
  echo "Gemini/orbbec not running — will let cup node start stereo script"
fi

# Slightly tighter detection to reduce multi-FP
export CUP_REQUIRE_MOUTH=0
export CUP_START_GEMINI_AT_BOOT=1
export CUP_AUTO_START_STEREO=1
export CUP_FREEZE_FACE=1
export CUP_CLASS_NAMES="cup,bottle"
export CUP_SCORE_TH=0.30
export CUP_CONFIRM_N=2
export CUP_SEEK_TIMEOUT_S=180
export CUP_FOUND_HOLD_S=90
export CUP_FOUND_MAX_S=0
export CUP_MJPEG_MAX_FPS=10
export CUP_LEFT_MAX_HZ=8
export CUP_STEREO_SCRIPT=/home/sunrise/start_gemini_cup_pipeline.sh
export AIRBOT_ENABLE=1
export AIRBOT_AUTO_APPROACH=1
export AIRBOT_FOLLOW_2D=1
export AIRBOT_FOLLOW_ONLY=0
export AIRBOT_DRY_RUN=0
export AIRBOT_FORCE_LIVE=1
export AIRBOT_HOST=192.168.25.201
export AIRBOT_PORT=50071
export AIRBOT_CLIENT_NAME="rdk-x5-cup-follow-$(date +%s)"
export AIRBOT_FOLLOW_GAIN=0.55
export AIRBOT_FOLLOW_DEADZONE=0.06
export AIRBOT_FOLLOW_MAX_STEP_M=0.010
export PYTHONPATH="/home/sunrise:/home/sunrise/vigibot-airbot/third_party:${PYTHONPATH:-}"

# Make sure only one will start
pkill -9 -f 'cup_stereo_distance.py' 2>/dev/null || true
fuser -k 8012/tcp 2>/dev/null || true
sleep 1

nohup python3 /home/sunrise/cup_stereo_distance.py >/tmp/cup_stereo_distance.log 2>&1 &
echo $! >/tmp/cup_stereo_distance.pid
echo "cup_pid=$(cat /tmp/cup_stereo_distance.pid) client=$AIRBOT_CLIENT_NAME"

# Trigger seek without requiring mouth if flag-based
sleep 2
echo "{\"src\":\"live_follow_resume\",\"ts\":$(date +%s)}" >/tmp/mouth_open_alert.flag

echo "=== 5) Wait and verify ==="
sleep 12
echo "--- PIDs ---"
pgrep -af 'cup_stereo_distance.py' | grep -v bash || echo NO_CUP
CUP_COUNT=$(pgrep -c -f '/home/sunrise/cup_stereo_distance.py' || true)
echo "cup_count=${CUP_COUNT:-0}"
echo "--- ports ---"
ss -ltn | grep -E ':8012|:8011|:8000' || true
echo "--- api/control ---"
curl -s --max-time 3 http://127.0.0.1:8012/api/control || echo NO_8012
echo
echo "--- status json ---"
cat /tmp/cup_seek_status.json 2>/dev/null || echo NO_STATUS_JSON
echo
echo "--- log ---"
grep -E 'AIRBOT|dry_run|FOLLOW|approach|YOLO|seek|ready|connect failed|HOME|enter approach|phase' /tmp/cup_stereo_distance.log | tail -40 || true
echo "--- usb0 ---"
ip -4 addr show usb0 | grep inet || true
echo DONE
