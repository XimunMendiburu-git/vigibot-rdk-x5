#!/usr/bin/env python3
"""Confirm the running manual UI loads the slow-home driver path."""
from __future__ import annotations

import importlib
import inspect
import os
import sys

# Same path order as airbot_manual_ui.py when launched from vigibot-airbot/scripts.
_HERE = "/home/sunrise/vigibot-airbot/scripts"
_ROOT = "/home/sunrise/vigibot-airbot"
for p in (
    _HERE,
    os.path.join(_ROOT, "scripts"),
    "/home/sunrise/vigibot-airbot/scripts",
    "/home/sunrise",
):
    if p and os.path.isdir(p) and p not in sys.path:
        sys.path.insert(0, p)
_TP = os.path.join(_ROOT, "third_party")
if os.path.isdir(_TP) and _TP not in sys.path:
    sys.path.insert(0, _TP)

os.environ.setdefault("AIRBOT_HOME_MAX_VEL", "0.05")
os.environ.setdefault("AIRBOT_HOME_ACCEL", "0.08")
os.environ.setdefault("AIRBOT_HOME_VEL_SCALE", "0.12")

import airbot.driver as d

print("driver_file", d.__file__)
print("has_named_pose_speed_limits", hasattr(d, "named_pose_speed_limits"))
if hasattr(d, "named_pose_speed_limits"):
    print("limits", d.named_pose_speed_limits())
src = inspect.getsource(d.AirbotArm.apply_named_pose)
print("apply_named_pose_has_planning", "planning_control" in src)
print("apply_named_pose_has_accel", "AIRBOT_HOME_ACCEL" in src or "accel_scale" in src)
print("OK")
