from pathlib import Path
Path("/tmp/hz.sh").write_text("""#!/bin/bash
source /opt/ros/humble/setup.bash
source /home/sunrise/ros2_ws/install/setup.bash
timeout 5 ros2 topic hz /camera/color/image_raw 2>&1 | head -8
pgrep -af orbbec | head -3
pgrep -af gemini_bridge | head -2
""")
print("ok")