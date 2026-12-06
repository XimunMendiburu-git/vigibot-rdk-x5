from pathlib import Path
Path("/tmp/diag2.sh").write_text("""#!/bin/bash
LATEST=/home/sunrise/.ros/log/2026-12-06-22-01-14-620196-ubuntu-437245
ls -la $LATEST | head -30
echo === CONTAINER ===
grep -E 'error|Error|WARN|color|depth|Device|started|fail' $LATEST/camera_container* 2>/dev/null | tail -50
echo === ANY ===
find $LATEST -type f -name '*.log' | head -20
for f in $(find $LATEST -type f -name '*.log' | head -10); do echo -- $f; tail -15 $f; done
echo === TOPIC ===
source /opt/ros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash 2>/dev/null || true
timeout 3 ros2 topic list 2>/dev/null | grep camera | head -30 || echo no_topics
timeout 5 ros2 topic hz /camera/color/image_raw 2>&1 | head -8 || echo no_hz
timeout 5 ros2 topic hz /camera/depth/image_raw 2>&1 | head -8 || echo no_depth_hz
""")
print("ok")