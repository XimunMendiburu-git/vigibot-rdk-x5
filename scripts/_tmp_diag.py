from pathlib import Path
Path("/tmp/diag_arm_cam.sh").write_text("""#!/bin/bash
echo === PROCS ===
pgrep -af airbot_manual_ui.py || echo no_manual
pgrep -af mouth_approach_ptp.py || echo no_mouth_tube
pgrep -af ee_teleop_bridge.py || echo no_teleop
pgrep -af cup_stereo_distance.py || echo no_cup
pgrep -af orbbec_camera || echo no_orbbec
pgrep -af component_container || echo no_container
pgrep -af gemini_bridge || echo no_bridge
echo === PORTS ===
ss -ltn | grep -E ':8000|:8011|:8012|:8014' || true
echo === USB ===
lsusb | grep -i orbbec || true
ip -br addr show usb0 || true
echo === ENV MAP ===
PID=$(pgrep -n -f /home/sunrise/cup_stereo_distance.py || true)
if [ -n "$PID" ]; then tr '\\0' '\\n' < /proc/$PID/environ | grep -E 'AIRBOT_CAM_|FOLLOW|GRASP|DRY' | sort; fi
echo === ORBBEC LOG ===
ls -t /home/sunrise/.ros/log/*/orbbec* 2>/dev/null | head -3
LATEST=$(ls -td /home/sunrise/.ros/log/*/ 2>/dev/null | head -1)
if [ -n "$LATEST" ]; then echo dir=$LATEST; grep -E 'error|Error|failed|color|depth|Device' $LATEST/*.log 2>/dev/null | tail -40; fi
echo === PIPELINE LOG ===
tail -30 /tmp/cup_stereo_pipeline.log
echo === CUP LOG MAP/ARM ===
grep -E 'AIRBOT|map|FOLLOW|approach|acquire|lease|DEADLINE|Δ=|mode=GRAB' /tmp/cup_stereo_distance.log | tail -40
""")
print("ok")