"""Adaptive grasp sequence once eye-in-hand is near z_target and bottle is centered.

State steps (logged):
  GRASP_OPEN → ADVANCE → CLOSE → LIFT_5 → RETREAT → DONE

Advance distance adapts to measured range:
  push = push_base + (range_m − z_target)
so at 31 cm (z_target 25) we push +6 cm more; at 29 cm +4 cm more.
Retreat matches the adaptive push. Lift is +base Z (up).
push_base raised 0.54→0.69 (+15 cm travel) so ADVANCE/RETREAT go deeper.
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
    push_m: float = 0.0
    range_m: Optional[float] = None


class GraspSequence:
    """
    open → advance along cam+Z → close → lift (base +Z) → retreat cam−Z.
    """

    def __init__(self, arm: AirbotArm) -> None:
        self.arm = arm
        # Nominal push when exactly at z_target (default 25 cm → +69 cm; was +54, +15 cm deeper).
        self.push_m = _env_float("AIRBOT_GRASP_PUSH_M", 0.69)
        self.lift_m = _env_float("AIRBOT_GRASP_LIFT_M", 0.05)
        self.retreat_m = _env_float("AIRBOT_GRASP_RETREAT_M", self.push_m)
        self.z_target = _env_float("AIRBOT_GRASP_Z_M", 0.25)
        self.push_min_m = _env_float("AIRBOT_GRASP_PUSH_MIN_M", 0.08)
        # Max raised with base (+15 cm) so adaptive push is not clipped early.
        self.push_max_m = _env_float("AIRBOT_GRASP_PUSH_MAX_M", 0.90)
        self.open_ratio = _env_float("AIRBOT_GRASP_OPEN", 1.0)
        self.close_ratio = _env_float("AIRBOT_GRASP_CLOSE", 0.05)
        # Settles are pure wall-clock waits between already-blocking motions.
        self.settle_s = _env_float("AIRBOT_GRASP_SETTLE_S", 0.25)
        # Chunked jogs use blocking=True — pause only for ESTOP poll, not motion.
        self.step_pause_s = _env_float("AIRBOT_GRASP_STEP_PAUSE_S", 0.02)

    def adaptive_push_m(self, range_m: Optional[float]) -> float:
        """push_base + (range − z_target), clamped."""
        push = float(self.push_m)
        if range_m is not None and range_m > 0.05:
            push = push + (float(range_m) - float(self.z_target))
        return max(self.push_min_m, min(self.push_max_m, push))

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
                if not bool(getattr(self.arm, "_armed", False)):
                    self.arm.arm()
                try:
                    self.arm.jog_tcp(
                        [
                            float(d_base[0]) / steps,
                            float(d_base[1]) / steps,
                            float(d_base[2]) / steps,
                        ],
                        blocking=True,
                    )
                except Exception as exc:
                    msg = str(exc).lower()
                    if "not armed" in msg or "lease" in msg or "acquire" in msg:
                        self.arm.arm()
                        self.arm.jog_tcp(
                            [
                                float(d_base[0]) / steps,
                                float(d_base[1]) / steps,
                                float(d_base[2]) / steps,
                            ],
                            blocking=True,
                        )
                    else:
                        raise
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
        range_m: Optional[float] = None,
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

        push = self.adaptive_push_m(range_m)
        # Retreat mirrors the adaptive advance so the arm returns similarly.
        retreat = push if abs(self.retreat_m - self.push_m) < 1e-6 else float(self.retreat_m)
        if range_m is not None and abs(self.retreat_m - self.push_m) < 1e-6:
            retreat = push

        try:
            # Re-arm if lease was dropped during approach/centering.
            if not self.arm._armed:
                self.arm.arm()

            delta_cm = None
            if range_m is not None:
                delta_cm = (float(range_m) - float(self.z_target)) * 100.0
            _log(
                f"grasp: adaptive push={push*100:.1f}cm "
                f"(base={self.push_m*100:.0f}cm"
                + (
                    f", range={float(range_m)*100:.1f}cm, "
                    f"Δvs target={delta_cm:+.1f}cm"
                    if range_m is not None
                    else ""
                )
                + ")"
            )

            # --- GRASP_OPEN ---
            _step("GRASP_OPEN")
            self.arm.set_gripper(self.open_ratio)
            time.sleep(self.settle_s)
            if _aborted():
                return GraspResult(False, "aborted before advance", push_m=push, range_m=range_m)

            # --- ADVANCE (cam +Z → TCP/base via extrinsic) ---
            _step("ADVANCE")
            d_fwd, ext = self._cam_delta_base([0.0, 0.0, push])
            _log(
                f"grasp: advance {push*100:.1f} cm cam+Z → "
                f"base Δ=({d_fwd[0]*1000:.0f},{d_fwd[1]*1000:.0f},{d_fwd[2]*1000:.0f})mm "
                f"[{ext.mode}]"
            )
            err = self._jog_base_chunked(d_fwd, _aborted, _log, "ADVANCE")
            if err:
                return GraspResult(False, err, push_m=push, range_m=range_m)
            time.sleep(self.settle_s)
            if _aborted():
                return GraspResult(False, "aborted after advance", push_m=push, range_m=range_m)

            # --- CLOSE ---
            _step("CLOSE")
            self.arm.set_gripper(self.close_ratio)
            # Gripper close needs a short settle; 0.8s was pure dead time.
            time.sleep(max(0.35, self.settle_s))
            if _aborted():
                return GraspResult(False, "aborted after close", push_m=push, range_m=range_m)

            # --- LIFT_5 (base +Z = up) ---
            _step("LIFT_5")
            _log(f"grasp: lift {self.lift_m*100:.0f} cm base+Z")
            err = self._jog_base_chunked(
                [0.0, 0.0, self.lift_m], _aborted, _log, "LIFT_5"
            )
            if err:
                return GraspResult(False, err, push_m=push, range_m=range_m)
            time.sleep(self.settle_s)
            if _aborted():
                return GraspResult(False, "aborted after lift", push_m=push, range_m=range_m)

            # --- RETREAT (cam −Z = opposite of advance) ---
            _step("RETREAT")
            d_back, ext2 = self._cam_delta_base([0.0, 0.0, -abs(retreat)])
            _log(
                f"grasp: retreat {abs(retreat)*100:.1f} cm cam−Z → "
                f"base Δ=({d_back[0]*1000:.0f},{d_back[1]*1000:.0f},{d_back[2]*1000:.0f})mm "
                f"[{ext2.mode}]"
            )
            err = self._jog_base_chunked(d_back, _aborted, _log, "RETREAT")
            if err:
                return GraspResult(False, err, push_m=push, range_m=range_m)

            _step("DONE")
            return GraspResult(
                True,
                f"grasp complete (push={push*100:.1f}cm)",
                push_m=push,
                range_m=range_m,
            )
        except Exception as exc:
            return GraspResult(False, f"grasp failed: {exc}", push_m=push, range_m=range_m)
