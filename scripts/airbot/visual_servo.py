"""Eye-in-hand P-servo: approach Z→25 cm, then 2D-center bottle in image.

Coupled FOV law during APPROACH_TO_25CM:
  - Image (u,v) errors drive XY so the bbox stays near image center.
  - Z advance is gated: if |err_u| or |err_v| is large → center only (no Z).
  - Mild off-center → reduced Z step + XY correction.
"""

from __future__ import annotations

import math
import os
import time
from dataclasses import dataclass
from typing import Optional, Tuple

from .cam_tcp import CamTcpExtrinsic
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
    # Optional image-space diagnostics (normalized half-image units).
    err_u: float = 0.0
    err_v: float = 0.0
    z_gated: bool = False
    last_d_cam: Optional[list] = None


class EyeInHandServo:
    """
    Map camera-frame errors → base-frame TCP jogs via CamTcpExtrinsic.

    Default ``AIRBOT_CAM_MODE=tcp`` (preset gemini_wrist_v1):
      d_cam → R_tcp_cam → d_tcp → R_base_tcp(quat) → d_base
    so "object in front of camera" advances along the gripper approach axis.

    Sequence contract:
      step()        → APPROACH_TO_25CM (Z gate + FOV XY); ready when |Z−z_target|≤tol
      step_image()  → CENTER_IN_IMAGE (2D only); ready when rather centered
    """

    def __init__(self, arm: AirbotArm) -> None:
        self.arm = arm
        self.z_target = _env_float("AIRBOT_GRASP_Z_M", 0.25)
        # Standoff band (~±8 cm): ±5 left CENTER↔APPROACH thrashing at Z≈30 cm.
        self.z_tol = _env_float("AIRBOT_GRASP_Z_TOL_M", 0.08)
        self.xy_tol = _env_float("AIRBOT_GRASP_XY_TOL_M", 0.04)
        self.gain_xy = _env_float("AIRBOT_SERVO_GAIN_XY", 0.55)
        self.gain_z = _env_float("AIRBOT_SERVO_GAIN_Z", 0.40)
        self.max_step = _env_float("AIRBOT_SERVO_MAX_STEP_M", 0.016)
        self.ext = CamTcpExtrinsic.from_env()
        # Back-compat aliases used by older call sites / logs.
        self.sx = self.ext.sx
        self.sy = self.ext.sy
        self.sz = self.ext.sz
        self.map_x = self.ext.map_x
        self.map_y = self.ext.map_y
        self.map_z = self.ext.map_z
        self._ready_hits = 0
        self._center_hits = 0
        # Consecutive Z-good frames before CENTER (far starts need more settles).
        self.ready_confirm_n = max(0, int(_env_float("AIRBOT_GRASP_CONFIRM_N", 4)))
        self.center_confirm_n = max(
            0, int(_env_float("AIRBOT_CENTER_CONFIRM_N", 4))
        )
        # Lateral centering stays soft; stereo Z/height gate blocks early PRISE.
        self.center_frac_tol = _env_float("AIRBOT_CENTER_FRAC_TOL", 0.22)
        self.center_px_tol = _env_float("AIRBOT_CENTER_PX_TOL", 110.0)
        # FOV gate during approach Z jogs only (log-only for ready/grasp entry).
        self.approach_gate_frac = _env_float("AIRBOT_APPROACH_GATE_FRAC", 0.28)
        # Soft band: between soft and hard gate → damp Z strongly.
        self.approach_soft_frac = _env_float("AIRBOT_APPROACH_SOFT_FRAC", 0.16)
        self.approach_z_damp = _env_float("AIRBOT_APPROACH_Z_DAMP", 0.25)
        # Far start (Z ≫ target): smaller steps + extra ready confirms.
        self.approach_far_z_extra = _env_float(
            "AIRBOT_APPROACH_FAR_Z_EXTRA_M", 0.20
        )
        self.approach_far_step_scale = _env_float(
            "AIRBOT_APPROACH_FAR_STEP_SCALE", 0.75
        )
        self.approach_far_extra_confirm = max(
            0, int(_env_float("AIRBOT_APPROACH_FAR_EXTRA_CONFIRM", 2))
        )
        self._saw_far = False
        self.follow_only = os.environ.get("AIRBOT_FOLLOW_ONLY", "0").strip().lower() in (
            "1",
            "true",
            "yes",
            "on",
        )
        # One-shot lateral anti-windup: if |err_u| grows after a cam-X jog, flip
        # the image-u → cam-X sign once and log (does not touch R_tcp_cam).
        # Needs N consecutive agreeing frames; thresholds resist YOLO jitter.
        self.anti_windup = os.environ.get(
            "AIRBOT_SERVO_ANTI_WINDUP", "1"
        ).strip().lower() in ("1", "true", "yes", "on")
        # ~0.10 half-width ≈ 32 px @ 640w (was 0.04 ≈ 13 px — below jitter).
        self.anti_u_grow_frac = _env_float("AIRBOT_ANTI_U_GROW_FRAC", 0.10)
        # Min accepted lateral cam step before blaming sign (was 0.1 mm).
        self.anti_u_min_d_cam = _env_float("AIRBOT_ANTI_U_MIN_D_CAM_M", 0.002)
        self.anti_u_confirm_n = max(
            1, int(_env_float("AIRBOT_ANTI_U_CONFIRM_N", 3))
        )
        self._last_d_cam: list[float] = [0.0, 0.0, 0.0]
        self._servo_u_sign = 1.0
        self._prev_err_u: Optional[float] = None
        self._anti_u_latched = False
        self._anti_u_hits = 0
        self._anti_u_ref_err: Optional[float] = None

    def reset(self) -> None:
        self._ready_hits = 0
        self._center_hits = 0
        self._saw_far = False
        self._last_d_cam = [0.0, 0.0, 0.0]
        self._servo_u_sign = 1.0
        self._prev_err_u = None
        self._anti_u_latched = False
        self._anti_u_hits = 0
        self._anti_u_ref_err = None

    def reset_center(self) -> None:
        self._center_hits = 0
        self._prev_err_u = None
        self._servo_u_sign = 1.0
        self._anti_u_latched = False
        self._anti_u_hits = 0
        self._anti_u_ref_err = None

    def last_d_cam(self) -> list[float]:
        return list(self._last_d_cam)

    def _clamp_step(self, v: float) -> float:
        return max(-self.max_step, min(self.max_step, v))

    def _maybe_anti_windup_u(self, err_u: float) -> str:
        """If |err_u| grew after a lateral jog for N frames → flip u→camX once."""
        tag = ""
        if self.anti_windup and not self._anti_u_latched:
            base = (
                self._anti_u_ref_err
                if self._anti_u_ref_err is not None
                else self._prev_err_u
            )
            candidate = (
                base is not None
                and abs(self._last_d_cam[0]) > self.anti_u_min_d_cam
                and abs(err_u) > abs(base) + self.anti_u_grow_frac
                and err_u * base > 0.0
            )
            if candidate:
                if self._anti_u_ref_err is None and self._prev_err_u is not None:
                    self._anti_u_ref_err = float(self._prev_err_u)
                self._anti_u_hits += 1
                if self._anti_u_hits >= self.anti_u_confirm_n:
                    ref = (
                        self._anti_u_ref_err
                        if self._anti_u_ref_err is not None
                        else self._prev_err_u
                    )
                    self._servo_u_sign *= -1.0
                    self._anti_u_latched = True
                    self._anti_u_hits = 0
                    self._anti_u_ref_err = None
                    tag = (
                        f" ANTI_WINDUP_U flip→{self._servo_u_sign:+.0f} "
                        f"|err| {abs(ref or 0.0):.2f}→{abs(err_u):.2f}"
                        f" (n={self.anti_u_confirm_n})"
                    )
                    print(
                        f"[EyeInHandServo]{tag} (latched; check AIRBOT_CAM_SX)",
                        flush=True,
                    )
            else:
                self._anti_u_hits = 0
                self._anti_u_ref_err = None
        self._prev_err_u = float(err_u)
        return tag

    def _tcp_orientation(self):
        try:
            _pos, ori = self.arm.get_pose()
            return ori
        except Exception:
            return None

    def _ensure_servo(self) -> None:
        """Re-arm servo_control if lease was lost mid-approach."""
        try:
            if not bool(getattr(self.arm, "_armed", False)):
                self.arm.arm()
        except Exception:
            # Caller surfaces jog errors; periodic re-arm is best-effort.
            pass

    def _jog_cam(self, d_cam: list[float], blocking: bool = False) -> list[float]:
        self._ensure_servo()
        d_base = self.ext.cam_to_base(d_cam, self._tcp_orientation())
        # Clamp magnitude in base after transform.
        mag = math.sqrt(sum(c * c for c in d_base))
        if mag > self.max_step > 0:
            s = self.max_step / mag
            d_base = [c * s for c in d_base]
        ok = False
        try:
            ok = bool(self.arm.jog_tcp(d_base, blocking=blocking))
        except Exception as exc:
            # Lease drop mid-servo → one re-arm + retry.
            msg = str(exc).lower()
            if "not armed" in msg or "lease" in msg or "acquire" in msg:
                self.arm.arm()
                ok = bool(self.arm.jog_tcp(d_base, blocking=blocking))
            else:
                raise
        # Only record displacement after jog_tcp accepted the move.
        if ok:
            self._last_d_cam = [
                float(d_cam[0]),
                float(d_cam[1]),
                float(d_cam[2]),
            ]
        else:
            self._last_d_cam = [0.0, 0.0, 0.0]
        return d_base

    def hold(self, message: str = "HOLD — cible perdue, pas de jog") -> ServoStatus:
        """No motion — used when YOLO loses the bottle."""
        self._last_d_cam = [0.0, 0.0, 0.0]
        return ServoStatus(
            ready=False,
            approaching=True,
            err_xy_m=0.0,
            err_z_m=0.0,
            message=message,
            z_gated=True,
            last_d_cam=[0.0, 0.0, 0.0],
        )

    def reverse_last_z(self, scale: float = 0.8) -> ServoStatus:
        """Undo a fraction of the last cam-Z jog (search / recover FOV)."""
        dz = float(self._last_d_cam[2]) if self._last_d_cam else 0.0
        if abs(dz) < 1e-4:
            return self.hold("HOLD — rien à inverser")
        try:
            d_base = self._jog_cam([0.0, 0.0, -dz * scale], blocking=False)
            msg = (
                f"RECULE FOV Δbase=({d_base[0]*1000:.0f},{d_base[1]*1000:.0f},"
                f"{d_base[2]*1000:.0f})mm (undo Z×{scale:.1f})"
            )
        except Exception as exc:
            return ServoStatus(
                ready=False,
                approaching=True,
                err_xy_m=0.0,
                err_z_m=0.0,
                message=f"reverse_z error: {exc}",
                z_gated=True,
            )
        # Clear so we don't reverse repeatedly.
        self._last_d_cam = [0.0, 0.0, 0.0]
        return ServoStatus(
            ready=False,
            approaching=True,
            err_xy_m=0.0,
            err_z_m=0.0,
            message=msg,
            z_gated=True,
            last_d_cam=[0.0, 0.0, 0.0],
        )

    @staticmethod
    def _image_err(
        u: float, v: float, iw: float, ih: float
    ) -> Tuple[float, float, float, float]:
        cx = max(1.0, float(iw) * 0.5)
        cy = max(1.0, float(ih) * 0.5)
        err_u = (float(u) - cx) / cx  # +right (normalized half-width)
        err_v = (float(v) - cy) / cy  # +down
        err_u_px = float(u) - cx
        err_v_px = float(v) - cy
        return err_u, err_v, err_u_px, err_v_px

    def step_image(
        self,
        u: float,
        v: float,
        iw: float,
        ih: float,
        report_ready: bool = False,
    ) -> ServoStatus:
        """
        2D visual servo: center cup bbox (u,v) in the image (no Z approach).

        When ``report_ready`` is True (CENTER_IN_IMAGE phase), returns ready
        on the first roughly-aimed frame (confirm_n≤0) or after N hits.
        Follow-only / approach fallback keeps ready=False.
        """
        gain = _env_float("AIRBOT_FOLLOW_GAIN", 0.55)
        # Slightly tighter deadzone while centering for grasp.
        dead = _env_float(
            "AIRBOT_CENTER_DEADZONE" if report_ready else "AIRBOT_FOLLOW_DEADZONE",
            self.center_frac_tol if report_ready else 0.06,
        )
        max_step = _env_float(
            "AIRBOT_CENTER_MAX_STEP_M" if report_ready else "AIRBOT_FOLLOW_MAX_STEP_M",
            min(self.max_step, 0.006) if report_ready else self.max_step,
        )
        err_u, err_v, err_u_px, err_v_px = self._image_err(u, v, iw, ih)
        anti_tag = self._maybe_anti_windup_u(err_u)
        err_xy = math.hypot(err_u, err_v)
        err_px = math.hypot(err_u_px, err_v_px)

        centered = (
            abs(err_u) <= self.center_frac_tol
            and abs(err_v) <= self.center_frac_tol
        ) or err_px <= self.center_px_tol

        if report_ready and not self.follow_only:
            if centered:
                self._center_hits += 1
            else:
                self._center_hits = 0
            # confirm≤0 → first good frame; else need N consecutive hits.
            need = 1 if self.center_confirm_n <= 0 else self.center_confirm_n
            if centered and self._center_hits >= need:
                return ServoStatus(
                    ready=True,
                    approaching=False,
                    err_xy_m=err_xy,
                    err_z_m=0.0,
                    message=(
                        f"CENTER_READY err_uv=({err_u:+.3f},{err_v:+.3f}) "
                        f"px={err_px:.0f} hits={self._center_hits}"
                    ),
                    err_u=err_u,
                    err_v=err_v,
                )

        if err_xy <= dead or centered:
            msg = (
                f"CENTER_HOLD err_uv=({err_u:+.3f},{err_v:+.3f}) px={err_px:.0f}"
                if report_ready
                else f"FOLLOW_2D centered err={err_xy:.3f}"
            )
            self._last_d_cam = [0.0, 0.0, 0.0]
            return ServoStatus(
                ready=False,
                approaching=True,
                err_xy_m=err_xy,
                err_z_m=0.0,
                message=msg,
                err_u=err_u,
                err_v=err_v,
                last_d_cam=[0.0, 0.0, 0.0],
            )

        # err_u>0 (bottle right) → +cam_dx before SX; SX=-1 corrects mount.
        cam_dx = max(
            -max_step,
            min(max_step, gain * self._servo_u_sign * err_u * max_step),
        )
        cam_dy = max(-max_step, min(max_step, gain * err_v * max_step))
        try:
            old = self.max_step
            self.max_step = max_step
            # Pure 2D: no cam-Z (no big approach during centering).
            d_base = self._jog_cam([cam_dx, cam_dy, 0.0], blocking=False)
            self.max_step = old
            tag = "CENTER_2D" if report_ready else "FOLLOW_2D"
            msg = (
                f"{tag} Δbase=({d_base[0]*1000:.0f},{d_base[1]*1000:.0f},"
                f"{d_base[2]*1000:.0f})mm err_uv=({err_u:+.2f},{err_v:+.2f}) "
                f"px={err_px:.0f} SX={self.ext.sx:+.0f} "
                f"u_sign={self._servo_u_sign:+.0f} [{self.ext.mode}]"
                f"{anti_tag}"
            )
        except Exception as exc:
            return ServoStatus(
                ready=False,
                approaching=True,
                err_xy_m=err_xy,
                err_z_m=0.0,
                message=f"center_2d error: {exc}",
                err_u=err_u,
                err_v=err_v,
            )
        return ServoStatus(
            ready=False,
            approaching=True,
            err_xy_m=err_xy,
            err_z_m=0.0,
            message=msg,
            err_u=err_u,
            err_v=err_v,
            last_d_cam=list(self._last_d_cam),
        )

    def step(
        self,
        target: ServoTarget,
        u: Optional[float] = None,
        v: Optional[float] = None,
        iw: Optional[float] = None,
        ih: Optional[float] = None,
    ) -> ServoStatus:
        """
        APPROACH_TO_25CM: bring Z → z_target (default 0.25 m) while keeping
        the bottle in the camera FOV (ideally near image center).

        When image (u,v,iw,ih) is provided:
          - |err_u| or |err_v| ≥ approach_gate_frac → XY centering only (no Z)
          - soft ≤ |err| < gate → strongly damped Z + XY
          - well centered → normal Z + gentle XY

        ``ready`` means distance gate passed (enter CENTER_IN_IMAGE next).
        FOV hard-gate no longer blocks ready/grasp entry — log only; Z jogs
        still damp/stop while off-center so we do not leave the frame blind.
        """
        err_x = float(target.x_m)
        err_y = float(target.y_m)
        err_z = float(target.z_m) - self.z_target
        err_xy = math.hypot(err_x, err_y)

        # Latch far-start so we keep extra settles even after closing the gap.
        is_far_now = float(target.z_m) > (self.z_target + self.approach_far_z_extra)
        if is_far_now:
            self._saw_far = True
        far_budget = self._saw_far
        step_scale = (
            self.approach_far_step_scale
            if (is_far_now and 0.0 < self.approach_far_step_scale < 1.0)
            else 1.0
        )
        old_max_step = self.max_step
        if step_scale < 1.0:
            self.max_step = max(0.004, old_max_step * step_scale)

        err_u = 0.0
        err_v = 0.0
        have_uv = (
            u is not None
            and v is not None
            and iw is not None
            and ih is not None
            and float(iw) > 1.0
            and float(ih) > 1.0
        )
        anti_tag = ""
        if have_uv:
            err_u, err_v, _, _ = self._image_err(
                float(u), float(v), float(iw), float(ih)
            )
            anti_tag = self._maybe_anti_windup_u(err_u)

        max_uv = max(abs(err_u), abs(err_v)) if have_uv else 0.0
        hard_gate = have_uv and max_uv >= self.approach_gate_frac
        soft_gate = (
            have_uv
            and (not hard_gate)
            and max_uv >= self.approach_soft_frac
        )

        # Distance gate only — FOV hard_gate is log-only for grasp entry.
        z_ready = abs(err_z) <= self.z_tol and target.z_m > 0.05
        if z_ready:
            self._ready_hits += 1
            if hard_gate:
                anti_tag += (
                    f" FOV_GATE_LOG_ONLY uv=({err_u:+.2f},{err_v:+.2f})"
                    f" max={max_uv:.2f}≥{self.approach_gate_frac:.2f}"
                )
        else:
            self._ready_hits = 0

        # confirm≤0 → first Z-good frame; else need N consecutive hits.
        # Far starts add extra consecutive settles before leaving APPROACH.
        need_ready = 1 if self.ready_confirm_n <= 0 else self.ready_confirm_n
        if far_budget:
            need_ready += self.approach_far_extra_confirm
        if self._ready_hits >= need_ready and not self.follow_only:
            self.max_step = old_max_step
            return ServoStatus(
                ready=True,
                approaching=False,
                err_xy_m=err_xy,
                err_z_m=err_z,
                message=(
                    f"APPROACH_READY stereo_Z={target.z_m*100:.0f}cm "
                    f"target_Z={self.z_target*100:.0f}cm "
                    f"tol=±{self.z_tol*100:.0f}cm hits={self._ready_hits}/"
                    f"{need_ready} far={int(far_budget)} "
                    f"→ CENTRAGE{anti_tag}"
                ),
                err_u=err_u,
                err_v=err_v,
            )
        if self.follow_only and z_ready:
            self.max_step = old_max_step
            return ServoStatus(
                ready=False,
                approaching=True,
                err_xy_m=err_xy,
                err_z_m=err_z,
                message=(
                    f"FOLLOW_HOLD Z={target.z_m*100:.0f}cm "
                    f"xy={err_xy*100:.1f}cm uv=({err_u:+.2f},{err_v:+.2f})"
                    f"{anti_tag}"
                ),
                err_u=err_u,
                err_v=err_v,
            )

        # --- Coupled XY (prefer image) + gated Z ---
        img_gain = _env_float("AIRBOT_FOLLOW_GAIN", 0.55)
        try:
            if have_uv:
                # Image-space P: keep bbox near center (FOV lock).
                # Lateral sign: _servo_u_sign × AIRBOT_CAM_SX (default SX=-1).
                cam_dx = self._clamp_step(
                    img_gain * self._servo_u_sign * err_u * self.max_step
                )
                cam_dy = self._clamp_step(img_gain * err_v * self.max_step)
                # If metric XY agrees and is large, blend a touch of depth XY.
                # Metric X uses same SX via cam_to_base; blend keeps u_sign on image term.
                if err_xy > self.xy_tol:
                    cam_dx = self._clamp_step(
                        0.7 * cam_dx
                        + 0.3 * self._servo_u_sign * self.gain_xy * err_x
                    )
                    cam_dy = self._clamp_step(
                        0.7 * cam_dy + 0.3 * self.gain_xy * err_y
                    )
            else:
                cam_dx = self._clamp_step(self.gain_xy * err_x)
                cam_dy = self._clamp_step(self.gain_xy * err_y)

            cam_dz = self._clamp_step(self.gain_z * err_z)
            # Near standoff: damp Z so we don't overshoot into the bottle.
            if abs(err_z) <= self.z_tol * 2.0:
                cam_dz *= 0.4

            z_gated = False
            if hard_gate:
                # Priority: re-center — never advance/retreat while leaving FOV.
                cam_dz = 0.0
                z_gated = True
                # Slightly larger XY authority when hard-gated.
                cam_dx = self._clamp_step(cam_dx * 1.25)
                cam_dy = self._clamp_step(cam_dy * 1.25)
            elif soft_gate:
                cam_dz *= self.approach_z_damp
                z_gated = True

            # Deadzone: if already well centered in image and Z nearly OK, hold.
            if have_uv and max_uv <= self.center_frac_tol and abs(cam_dz) < 1e-4:
                self._last_d_cam = [0.0, 0.0, 0.0]
                return ServoStatus(
                    ready=False,
                    approaching=True,
                    err_xy_m=err_xy,
                    err_z_m=err_z,
                    message=(
                        f"APPROCHE HOLD uv=({err_u:+.2f},{err_v:+.2f}) "
                        f"Z={target.z_m*100:.0f}cm"
                    ),
                    err_u=err_u,
                    err_v=err_v,
                    z_gated=z_gated,
                    last_d_cam=[0.0, 0.0, 0.0],
                )

            try:
                d_base = self._jog_cam([cam_dx, cam_dy, cam_dz], blocking=False)
                if hard_gate:
                    tag = "CENTRE_SEUL"
                elif soft_gate:
                    tag = "APPROCHE_doux"
                elif is_far_now:
                    tag = "APPROCHE_loin"
                else:
                    tag = "APPROCHE→25cm"
                far_tag = (
                    f" far_step={step_scale:.2f}" if step_scale < 1.0 else ""
                )
                msg = (
                    f"{tag} Δbase=({d_base[0]*1000:.0f},{d_base[1]*1000:.0f},"
                    f"{d_base[2]*1000:.0f})mm Z={target.z_m*100:.0f}cm "
                    f"uv=({err_u:+.2f},{err_v:+.2f}) "
                    f"xy_err={err_xy*100:.1f}cm SX={self.ext.sx:+.0f} "
                    f"u_sign={self._servo_u_sign:+.0f} [{self.ext.mode}]"
                    f"{far_tag}{anti_tag}"
                )
            except Exception as exc:
                return ServoStatus(
                    ready=False,
                    approaching=True,
                    err_xy_m=err_xy,
                    err_z_m=err_z,
                    message=f"servo error: {exc}",
                    err_u=err_u,
                    err_v=err_v,
                    z_gated=z_gated,
                )
            return ServoStatus(
                ready=False,
                approaching=True,
                err_xy_m=err_xy,
                err_z_m=err_z,
                message=msg,
                err_u=err_u,
                err_v=err_v,
                z_gated=z_gated,
                last_d_cam=list(self._last_d_cam),
            )
        finally:
            self.max_step = old_max_step


def wait_until_ready(
    servo: EyeInHandServo,
    sample_fn,
    timeout_s: Optional[float] = None,
    period_s: float = 0.12,
) -> Tuple[bool, str]:
    """Call sample_fn() → Optional[ServoTarget] until ready or timeout.

    Default timeout from AIRBOT_APPROACH_TIMEOUT_S (150s) — not the YOLO seek 120s.
    """
    if timeout_s is None:
        timeout_s = _env_float("AIRBOT_APPROACH_TIMEOUT_S", 150.0)
    t0 = time.monotonic()
    last = "waiting target"
    last_rearm = 0.0
    while time.monotonic() - t0 < timeout_s:
        now = time.monotonic()
        if now - last_rearm >= 1.0:
            last_rearm = now
            servo._ensure_servo()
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
