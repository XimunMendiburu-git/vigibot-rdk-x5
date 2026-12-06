"""Eye-in-hand P-servo: center bottle (X,Y) and bring Z → target distance."""

from __future__ import annotations

import math
import os
import time
from dataclasses import dataclass
from typing import Optional, Tuple

from .driver import AirbotArm


def _env_float(name: str, default: float) -> float:
    try:
        return float(os.environ.get(name, default))
    except ValueError:
        return default


@dataclass
class ServoTarget:
    """Bottle pose in camera frame (m): X right, Y down, Z forward."""

    x_m: float
    y_m: float
    z_m: float


@dataclass
class ServoStatus:
    ready: bool
    approaching: bool
    err_xy_m: float
    err_z_m: float
    message: str


class EyeInHandServo:
    """
    Map camera-frame errors to base-frame TCP jogs.

    Extrinsics (approx, env-tunable):
      cam X → base Y (sign AIRBOT_CAM_SX)
      cam Y → base Z (sign AIRBOT_CAM_SY)  [image down → tool down]
      cam Z → base X (sign AIRBOT_CAM_SZ)  [forward]
    """

    def __init__(self, arm: AirbotArm) -> None:
        self.arm = arm
        self.z_target = _env_float("AIRBOT_GRASP_Z_M", 0.20)
        self.z_tol = _env_float("AIRBOT_GRASP_Z_TOL_M", 0.025)
        self.xy_tol = _env_float("AIRBOT_GRASP_XY_TOL_M", 0.025)
        self.gain_xy = _env_float("AIRBOT_SERVO_GAIN_XY", 0.45)
        self.gain_z = _env_float("AIRBOT_SERVO_GAIN_Z", 0.35)
        self.max_step = _env_float("AIRBOT_SERVO_MAX_STEP_M", 0.010)
        self.sx = _env_float("AIRBOT_CAM_SX", 1.0)   # cam X → base Δ
        self.sy = _env_float("AIRBOT_CAM_SY", -1.0)
        self.sz = _env_float("AIRBOT_CAM_SZ", 1.0)
        # Axis mapping indices into (dx,dy,dz) base: 0=X,1=Y,2=Z
        # Default: cam(X,Y,Z) → base(Y, Z, X)
        self.map_x = int(_env_float("AIRBOT_CAM_MAP_X", 1))
        self.map_y = int(_env_float("AIRBOT_CAM_MAP_Y", 2))
        self.map_z = int(_env_float("AIRBOT_CAM_MAP_Z", 0))
        self._ready_hits = 0
        self.ready_confirm_n = max(1, int(_env_float("AIRBOT_GRASP_CONFIRM_N", 4)))
        # Follow-only: center in image / keep XYZ but never fire grasp.
        self.follow_only = os.environ.get("AIRBOT_FOLLOW_ONLY", "0").strip().lower() in (
            "1",
            "true",
            "yes",
            "on",
        )

    def reset(self) -> None:
        self._ready_hits = 0

    def _clamp_step(self, v: float) -> float:
        return max(-self.max_step, min(self.max_step, v))

    def step_image(
        self,
        u: float,
        v: float,
        iw: float,
        ih: float,
    ) -> ServoStatus:
        """
        2D visual follow (no depth): center cup bbox (u,v) in the image.

        Uses normalized pixel error → camera-frame jog → same base-axis map as 3D.
        Never reports ready (follow-only; no grasp trigger).
        """
        gain = _env_float("AIRBOT_FOLLOW_GAIN", 0.55)
        dead = _env_float("AIRBOT_FOLLOW_DEADZONE", 0.06)
        max_step = _env_float("AIRBOT_FOLLOW_MAX_STEP_M", self.max_step)
        cx = max(1.0, float(iw) * 0.5)
        cy = max(1.0, float(ih) * 0.5)
        err_u = (float(u) - cx) / cx  # +right
        err_v = (float(v) - cy) / cy  # +down
        err_xy = math.hypot(err_u, err_v)
        if err_xy <= dead:
            return ServoStatus(
                ready=False,
                approaching=True,
                err_xy_m=err_xy,
                err_z_m=0.0,
                message=f"FOLLOW_2D centered err={err_xy:.3f}",
            )

        cam_dx = max(-max_step, min(max_step, gain * err_u * max_step))
        cam_dy = max(-max_step, min(max_step, gain * err_v * max_step))
        cam_dx *= self.sx
        cam_dy *= self.sy

        d_base = [0.0, 0.0, 0.0]
        d_base[self.map_x] += cam_dx
        d_base[self.map_y] += cam_dy

        try:
            self.arm.jog_tcp(d_base, blocking=False)
            msg = (
                f"FOLLOW_2D Δ=({d_base[0]*1000:.0f},{d_base[1]*1000:.0f},"
                f"{d_base[2]*1000:.0f})mm err_uv=({err_u:+.2f},{err_v:+.2f})"
            )
        except Exception as exc:
            return ServoStatus(
                ready=False,
                approaching=True,
                err_xy_m=err_xy,
                err_z_m=0.0,
                message=f"follow_2d error: {exc}",
            )
        return ServoStatus(
            ready=False,
            approaching=True,
            err_xy_m=err_xy,
            err_z_m=0.0,
            message=msg,
        )

    def step(self, target: ServoTarget) -> ServoStatus:
        """One servo iteration from latest camera XYZ. Returns readiness."""
        err_x = float(target.x_m)
        err_y = float(target.y_m)
        err_z = float(target.z_m) - self.z_target
        err_xy = math.hypot(err_x, err_y)

        ready_now = (
            abs(err_z) <= self.z_tol
            and err_xy <= self.xy_tol
            and target.z_m > 0.05
        )
        if ready_now:
            self._ready_hits += 1
        else:
            self._ready_hits = 0
        if self._ready_hits >= self.ready_confirm_n and not self.follow_only:
            return ServoStatus(
                ready=True,
                approaching=False,
                err_xy_m=err_xy,
                err_z_m=err_z,
                message=(
                    f"GRASP_READY Z={target.z_m*100:.0f}cm "
                    f"xy={err_xy*100:.1f}cm"
                ),
            )
        if self.follow_only and ready_now:
            # Hold position while centered; keep tracking without grasp.
            return ServoStatus(
                ready=False,
                approaching=True,
                err_xy_m=err_xy,
                err_z_m=err_z,
                message=(
                    f"FOLLOW_HOLD Z={target.z_m*100:.0f}cm "
                    f"xy={err_xy*100:.1f}cm"
                ),
            )

        # P control in camera frame → mapped base jog.
        cam_dx = self._clamp_step(self.gain_xy * err_x * self.sx)
        cam_dy = self._clamp_step(self.gain_xy * err_y * self.sy)
        cam_dz = self._clamp_step(self.gain_z * err_z * self.sz)

        d_base = [0.0, 0.0, 0.0]
        d_base[self.map_x] += cam_dx
        d_base[self.map_y] += cam_dy
        d_base[self.map_z] += cam_dz

        try:
            self.arm.jog_tcp(d_base, blocking=False)
            msg = (
                f"approach Δ=({d_base[0]*1000:.0f},{d_base[1]*1000:.0f},"
                f"{d_base[2]*1000:.0f})mm Z={target.z_m*100:.0f}cm "
                f"xy_err={err_xy*100:.1f}cm"
            )
        except Exception as exc:
            return ServoStatus(
                ready=False,
                approaching=True,
                err_xy_m=err_xy,
                err_z_m=err_z,
                message=f"servo error: {exc}",
            )
        return ServoStatus(
            ready=False,
            approaching=True,
            err_xy_m=err_xy,
            err_z_m=err_z,
            message=msg,
        )


def wait_until_ready(
    servo: EyeInHandServo,
    sample_fn,
    timeout_s: float = 60.0,
    period_s: float = 0.12,
) -> Tuple[bool, str]:
    """Call sample_fn() → Optional[ServoTarget] until ready or timeout."""
    t0 = time.monotonic()
    last = "waiting target"
    while time.monotonic() - t0 < timeout_s:
        tgt = sample_fn()
        if tgt is None:
            time.sleep(period_s)
            continue
        st = servo.step(tgt)
        last = st.message
        if st.ready:
            return True, last
        time.sleep(period_s)
    return False, f"approach timeout: {last}"
