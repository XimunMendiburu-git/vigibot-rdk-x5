#!/usr/bin/env python3
"""Arm + named pose + gripper smoke (requires explicit AIRBOT_ALLOW_MOTION=1)."""

from __future__ import annotations

import os
import sys
import time

_SCRIPTS = os.path.dirname(os.path.abspath(__file__))
if _SCRIPTS not in sys.path:
    sys.path.insert(0, _SCRIPTS)


def main() -> int:
    if os.environ.get("AIRBOT_ALLOW_MOTION", "").strip() not in ("1", "true", "yes"):
        print("Refusing motion — set AIRBOT_ALLOW_MOTION=1")
        return 1
    from airbot.driver import AirbotArm

    arm = AirbotArm()
    arm.connect(timeout_s=5.0)
    print("connected dry_run=", arm.dry_run)
    try:
        arm.arm()
        print("armed")
        pose = os.environ.get("AIRBOT_TEST_POSE", "observation")
        print("pose", pose)
        arm.apply_named_pose(pose, blocking=True)
        time.sleep(0.5)
        print("open gripper")
        arm.set_gripper(1.0)
        time.sleep(0.8)
        print("close gripper")
        arm.set_gripper(0.2)
        time.sleep(0.8)
        arm.set_gripper(1.0)
        print("tcp", arm.read_state().tcp)
    finally:
        try:
            arm.disarm()
        except Exception as exc:
            print("disarm:", exc)
        arm.close()
    print("OK motion smoke")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
