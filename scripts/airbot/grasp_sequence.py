"""Fixed grasp sequence once eye-in-hand is at ~25 cm and bottle is centered.

State steps (logged):
  GRASP_OPEN → ADVANCE_19 → CLOSE → LIFT_5 → RETREAT_19 → DONE

Advance / retreat use camera +Z / −Z mapped through CamTcpExtrinsic
(R_tcp_cam gemini_wrist_v1, AIRBOT_CAM_MODE=tcp). Lift is +base Z (up).
"""

from __future__ import annotations

import math
import os
import time
from dataclasses import dataclass
from typing import Callable, Optional, Sequence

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
    open → advance along cam+Z → close → lift (base +Z) → retreat cam−Z.
    """

    def __init__(self, arm: AirbotArm) -> None:
        self.arm = arm
        # Default: +19 cm approach, +5 cm lift, −19 cm retreat.
        self.push_m = _env_float("AIRBOT_GRASP_PUSH_M", 0.19)
        self.lift_m = _env_float("AIRBOT_GRASP_LIFT_M", 0.05)
        self.retreat_m = _env_float("AIRBOT_GRASP_RETREAT_M", self.push_m)
        self.open_ratio = _env_float("AIRBOT_GRASP_OPEN", 1.0)
        self.close_ratio = _env_float("AIRBOT_GRASP_CLOSE", 0.05)
        self.settle_s = _env_float("AIRBOT_GRASP_SETTLE_S", 0.6)
        self.step_pause_s = _env_float("AIRBOT_GRASP_STEP_PAUSE_S", 0.15)

    def _cam_delta_base(self, d_cam: Sequence[float]):
        from .cam_tcp import CamTcpExtrinsic

        ext = CamTcpExtrinsic.from_env()
        try:
            _pos, ori = self.arm.get_pose()
        except Exception:
            ori = None
        return ext.cam_to_base(list(d_cam), ori), ext

    def _jog_base_chunked(
        self,
        d_base: Sequence[float],
        abort: Callable[[], bool],
        log: Callable[[str], None],
        label: str,
    ) -> Optional[str]:
        """Jog TCP by d_base in small chunks (respect cart_max_step + ESTOP)."""
        mag = math.sqrt(sum(float(c) * float(c) for c in d_base))
        if mag < 1e-6:
            return None
        old = self.arm.limits.cart_max_step_m
        step_lim = max(0.005, min(old, 0.012))
        self.arm.limits.cart_max_step_m = max(old, mag + 0.005)
        try:
            steps = max(1, int(math.ceil(mag / step_lim)))
            for i in range(steps):
                if abort():
                    return f"aborted during {label}"
                self.arm.jog_tcp(
                    [float(d_base[0]) / steps, float(d_base[1]) / steps, float(d_base[2]) / steps],
                    blocking=True,
                )
                time.sleep(self.step_pause_s)
                if (i + 1) % max(1, steps // 3) == 0 or i + 1 == steps:
                    log(f"grasp: {label} step {i+1}/{steps}")
        finally:
            self.arm.limits.cart_max_step_m = old
        return None

    def run(
        self,
        abort: Optional[Callable[[], bool]] = None,
        log: Optional[Callable[[str], None]] = None,
        on_step: Optional[Callable[[str], None]] = None,
    ) -> GraspResult:
        def _log(msg: str) -> None:
            if log:
                log(msg)

        def _step(name: str) -> None:
            _log(f"grasp_step: {name}")
            if on_step:
                on_step(name)

        def _aborted() -> bool:
            return bool(abort and abort())

        try:
            if not self.arm._armed:
                self.arm.arm()

            # --- GRASP_OPEN ---
            _step("GRASP_OPEN")
            self.arm.set_gripper(self.open_ratio)
            time.sleep(self.settle_s)
            if _aborted():
                return GraspResult(False, "aborted before advance")

            # --- ADVANCE_19 (cam +Z → TCP/base via extrinsic) ---
            _step("ADVANCE_19")
            d_fwd, ext = self._cam_delta_base([0.0, 0.0, self.push_m])
            _log(
                f"grasp: advance {self.push_m*100:.0f} cm cam+Z → "
                f"base Δ=({d_fwd[0]*1000:.0f},{d_fwd[1]*1000:.0f},{d_fwd[2]*1000:.0f})mm "
                f"[{ext.mode}]"
            )
            err = self._jog_base_chunked(d_fwd, _aborted, _log, "ADVANCE_19")
            if err:
                return GraspResult(False, err)
            time.sleep(self.settle_s)
            if _aborted():
                return GraspResult(False, "aborted after advance")

            # --- CLOSE ---
            _step("CLOSE")
            self.arm.set_gripper(self.close_ratio)
            time.sleep(max(0.8, self.settle_s))
            if _aborted():
                return GraspResult(False, "aborted after close")

            # --- LIFT_5 (base +Z = up) ---
            _step("LIFT_5")
            _log(f"grasp: lift {self.lift_m*100:.0f} cm base+Z")
            err = self._jog_base_chunked(
                [0.0, 0.0, self.lift_m], _aborted, _log, "LIFT_5"
            )
            if err:
                return GraspResult(False, err)
            time.sleep(self.settle_s)
            if _aborted():
                return GraspResult(False, "aborted after lift")

            # --- RETREAT_19 (cam −Z = opposite of advance) ---
            _step("RETREAT_19")
            d_back, ext2 = self._cam_delta_base([0.0, 0.0, -abs(self.retreat_m)])
            _log(
                f"grasp: retreat {abs(self.retreat_m)*100:.0f} cm cam−Z → "
                f"base Δ=({d_back[0]*1000:.0f},{d_back[1]*1000:.0f},{d_back[2]*1000:.0f})mm "
                f"[{ext2.mode}]"
            )
            err = self._jog_base_chunked(d_back, _aborted, _log, "RETREAT_19")
            if err:
                return GraspResult(False, err)

            _step("DONE")
            return GraspResult(True, "grasp complete")
        except Exception as exc:
            return GraspResult(False, f"grasp failed: {exc}")
