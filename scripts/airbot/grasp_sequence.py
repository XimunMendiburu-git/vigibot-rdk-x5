"""Fixed grasp sequence once eye-in-hand is at ~20 cm."""

from __future__ import annotations

import os
import time
from dataclasses import dataclass
from typing import Callable, Optional

from .driver import AirbotArm


def _env_float(name: str, default: float) -> float:
    try:
        return float(os.environ.get(name, default))
    except ValueError:
        return default


@dataclass
class GraspResult:
    ok: bool
    message: str


class GraspSequence:
    """
    open → push along tool/camera Z → close → lift → retreat named pose.
    """

    def __init__(self, arm: AirbotArm) -> None:
        self.arm = arm
        self.push_m = _env_float("AIRBOT_GRASP_PUSH_M", 0.06)
        self.lift_m = _env_float("AIRBOT_GRASP_LIFT_M", 0.08)
        self.retreat_pose = os.environ.get("AIRBOT_GRASP_RETREAT_POSE", "accueil")
        self.open_ratio = _env_float("AIRBOT_GRASP_OPEN", 1.0)
        self.close_ratio = _env_float("AIRBOT_GRASP_CLOSE", 0.05)
        self.settle_s = _env_float("AIRBOT_GRASP_SETTLE_S", 0.6)

    def run(
        self,
        abort: Optional[Callable[[], bool]] = None,
        log: Optional[Callable[[str], None]] = None,
    ) -> GraspResult:
        def _log(msg: str) -> None:
            if log:
                log(msg)

        def _aborted() -> bool:
            return bool(abort and abort())

        try:
            if not self.arm._armed:
                self.arm.arm()

            _log("grasp: open gripper")
            self.arm.set_gripper(self.open_ratio)
            time.sleep(self.settle_s)
            if _aborted():
                return GraspResult(False, "aborted before push")

            # Push along camera-forward mapped to base (same map as servo Z).
            map_z = int(_env_float("AIRBOT_CAM_MAP_Z", 0))
            sz = _env_float("AIRBOT_CAM_SZ", 1.0)
            d = [0.0, 0.0, 0.0]
            d[map_z] = self.push_m * sz
            _log(f"grasp: push {self.push_m*100:.0f} cm along axis {map_z}")
            # Allow a larger single step for the push.
            old = self.arm.limits.cart_max_step_m
            self.arm.limits.cart_max_step_m = max(old, abs(self.push_m) + 0.005)
            try:
                # Multi-step push for safety clamp.
                steps = max(1, int(math_ceil(abs(self.push_m) / max(old, 0.005))))
                for _ in range(steps):
                    if _aborted():
                        return GraspResult(False, "aborted during push")
                    self.arm.jog_tcp(
                        [d[0] / steps, d[1] / steps, d[2] / steps],
                        blocking=True,
                    )
                    time.sleep(0.15)
            finally:
                self.arm.limits.cart_max_step_m = old

            time.sleep(self.settle_s)
            _log("grasp: close gripper")
            self.arm.set_gripper(self.close_ratio)
            time.sleep(max(0.8, self.settle_s))
            if _aborted():
                return GraspResult(False, "aborted after close")

            _log(f"grasp: lift {self.lift_m*100:.0f} cm")
            self.arm.jog_tcp([0.0, 0.0, self.lift_m], blocking=True)
            time.sleep(self.settle_s)

            _log(f"grasp: retreat pose {self.retreat_pose}")
            self.arm.apply_named_pose(self.retreat_pose, blocking=True)
            return GraspResult(True, "grasp complete")
        except Exception as exc:
            return GraspResult(False, f"grasp failed: {exc}")


def math_ceil(x: float) -> int:
    import math

    return int(math.ceil(x))
