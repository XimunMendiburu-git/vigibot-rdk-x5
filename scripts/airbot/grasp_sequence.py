"""Adaptive grasp sequence once eye-in-hand is near z_target and bottle is centered.

State steps (logged):
  GRASP_OPEN → ADVANCE → CLOSE → LIFT_5
    → OFFER_TO_FACE   # post-grasp: stored mouth-open stereo pose only
    → RETREAT → DONE

Advance distance adapts to measured range:
  push = push_base + (range_m − z_target)
so at 31 cm (z_target 25) we push +6 cm more; at 29 cm +4 cm more.

Mouth-open alert is the pre-grasp trigger (cup YOLO seek) AND the moment the
face/mouth stereo pose is snapshotted (UV + Orbbec depth → face_xyz /
offer_xyz). After CLOSE (+ short lift), OFFER_TO_FACE loads that stored pose
(no face re-detect — bottle blocks the camera) and jogs the TCP to offer_xyz
(~AIRBOT_FACE_OFFER_DIST_M, default 0.10 m in front of the stored face), then
HOLDS with gripper closed. Missing/stale pose → fail + light retreat.

push_base raised 0.69→1.00 m (franco): ADVANCE must physically reach the
bottle after many prior timid +15 cm bumps. push_max ≥ 1.20 so adaptive
does not clamp the new base. (Current defaults: push 0.35 / max 0.60.)
"""

from __future__ import annotations

import math
import os
import time
from dataclasses import dataclass
from typing import Callable, Optional, Sequence, Tuple

from .driver import AirbotArm


def _env_float(name: str, default: float) -> float:
    try:
        return float(os.environ.get(name, default))
    except ValueError:
        return default


def _env_bool(name: str, default: bool = False) -> bool:
    v = os.environ.get(name)
    if v is None:
        return default
    return v.strip().lower() in ("1", "true", "yes", "on")


@dataclass
class GraspResult:
    ok: bool
    message: str
    push_m: float = 0.0
    range_m: Optional[float] = None
    cmd_m: float = 0.0
    exec_m: float = 0.0
    offer_ok: Optional[bool] = None


class GraspSequence:
    """
    open → advance along cam+Z → close → lift (base +Z) → offer to face → retreat.
    """

    def __init__(self, arm: AirbotArm) -> None:
        self.arm = arm
        # Nominal push when exactly at z_target (default 0.35 m; was 0.30).
        self.push_m = _env_float("AIRBOT_GRASP_PUSH_M", 0.35)
        self.lift_m = _env_float("AIRBOT_GRASP_LIFT_M", 0.05)
        self.retreat_m = _env_float("AIRBOT_GRASP_RETREAT_M", self.push_m)
        self.z_target = _env_float("AIRBOT_GRASP_Z_M", 0.25)
        self.push_min_m = _env_float("AIRBOT_GRASP_PUSH_MIN_M", 0.08)
        # Max must stay above base so adaptive push is never clipped at base.
        self.push_max_m = _env_float("AIRBOT_GRASP_PUSH_MAX_M", 0.60)
        self.open_ratio = _env_float("AIRBOT_GRASP_OPEN", 1.0)
        self.close_ratio = _env_float("AIRBOT_GRASP_CLOSE", 0.05)
        # Settles are pure wall-clock waits between already-blocking motions.
        self.settle_s = _env_float("AIRBOT_GRASP_SETTLE_S", 0.12)
        # Chunked jogs use blocking=True — pause only for ESTOP poll, not motion.
        self.step_pause_s = _env_float("AIRBOT_GRASP_STEP_PAUSE_S", 0.005)
        # Larger chunks = fewer blocking round-trips for ~1 m ADVANCE.
        self.chunk_m = _env_float("AIRBOT_GRASP_CHUNK_M", 0.032)

        # Face offer from mouth-open stored stereo pose (no live re-detect).
        self.face_offer = _env_bool("AIRBOT_FACE_OFFER", True)
        self.face_offer_dist_m = _env_float("AIRBOT_FACE_OFFER_DIST_M", 0.10)
        self.face_offer_timeout_s = _env_float("AIRBOT_FACE_OFFER_TIMEOUT_S", 10.0)
        self.face_offer_max_travel_m = _env_float(
            "AIRBOT_FACE_OFFER_MAX_TRAVEL_M", 0.50
        )
        self.face_offer_hold_s = _env_float("AIRBOT_FACE_OFFER_HOLD_S", 2.5)
        self.face_offer_tol_m = _env_float("AIRBOT_FACE_OFFER_TOL_M", 0.03)
        self.face_offer_stale_s = _env_float("AIRBOT_FACE_OFFER_STALE_S", 120.0)
        # After offer: prefer a light retreat (not full home push).
        # Empty/negative → keep classic adaptive retreat.
        self.face_offer_retreat_m = _env_float("AIRBOT_FACE_OFFER_RETREAT_M", 0.08)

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

    def _pose_xyz(self) -> Optional[Sequence[float]]:
        try:
            pos, _ori = self.arm.get_pose()
            return [float(pos[0]), float(pos[1]), float(pos[2])]
        except Exception:
            return None

    @staticmethod
    def _dist(a: Sequence[float], b: Sequence[float]) -> float:
        return math.sqrt(
            (float(a[0]) - float(b[0])) ** 2
            + (float(a[1]) - float(b[1])) ** 2
            + (float(a[2]) - float(b[2])) ** 2
        )

    def _jog_base_chunked(
        self,
        d_base: Sequence[float],
        abort: Callable[[], bool],
        log: Callable[[str], None],
        label: str,
        *,
        ignore_visual_abort: bool = False,
        max_travel_m: Optional[float] = None,
    ) -> Optional[str]:
        """Jog TCP by d_base in chunks; log commanded vs executed travel."""
        mag = math.sqrt(sum(float(c) * float(c) for c in d_base))
        if mag < 1e-6:
            return None
        if max_travel_m is not None and mag > max_travel_m > 0:
            scale = float(max_travel_m) / mag
            d_base = [float(c) * scale for c in d_base]
            log(
                f"grasp: {label} clamp travel {mag*100:.1f}→{max_travel_m*100:.1f}cm"
            )
            mag = float(max_travel_m)
        old = self.arm.limits.cart_max_step_m
        # Chunk size: prefer GRASP_CHUNK_M; never smaller than cart step.
        step_lim = max(0.008, min(max(self.chunk_m, 0.012), 0.040))
        # Temporarily raise cart clamp so each chunk is NOT truncated by move_pose.
        self.arm.limits.cart_max_step_m = max(old, step_lim + 0.002, mag + 0.005)
        pos0 = self._pose_xyz()
        traveled = 0.0
        try:
            steps = max(1, int(math.ceil(mag / step_lim)))
            log(
                f"grasp: {label} cmd={mag*100:.1f}cm chunks={steps} "
                f"chunk≈{step_lim*1000:.0f}mm cart_lim={self.arm.limits.cart_max_step_m*1000:.0f}mm"
            )
            for i in range(steps):
                # ESTOP always aborts. During ADVANCE/RETREAT ignore_visual_abort
                # means the caller must pass an ESTOP-only abort (no FOV/YOLO).
                if self._estop_only() or (abort() and not ignore_visual_abort):
                    pos1 = self._pose_xyz()
                    if pos0 is not None and pos1 is not None:
                        traveled = self._dist(pos0, pos1)
                    log(
                        f"grasp: {label} ABORT mid-push "
                        f"cmd={mag*100:.1f}cm exec≈{traveled*100:.1f}cm "
                        f"step={i}/{steps}"
                    )
                    return f"aborted during {label}"
                if not bool(getattr(self.arm, "_armed", False)):
                    self.arm.arm()
                chunk = [
                    float(d_base[0]) / steps,
                    float(d_base[1]) / steps,
                    float(d_base[2]) / steps,
                ]
                try:
                    self.arm.jog_tcp(chunk, blocking=True)
                except Exception as exc:
                    msg = str(exc).lower()
                    if "not armed" in msg or "lease" in msg or "acquire" in msg:
                        self.arm.arm()
                        self.arm.jog_tcp(chunk, blocking=True)
                    else:
                        raise
                if self.step_pause_s > 0:
                    time.sleep(self.step_pause_s)
                if (i + 1) % max(1, steps // 3) == 0 or i + 1 == steps:
                    log(f"grasp: {label} step {i+1}/{steps}")
            pos1 = self._pose_xyz()
            if pos0 is not None and pos1 is not None:
                traveled = self._dist(pos0, pos1)
            log(
                f"grasp: {label} DONE cmd={mag*100:.1f}cm "
                f"exec≈{traveled*100:.1f}cm "
                f"err≈{(mag - traveled)*100:+.1f}cm"
            )
            if traveled + 0.03 < mag * 0.55:
                log(
                    f"grasp: {label} WARN short travel "
                    f"(exec {traveled*100:.1f} << cmd {mag*100:.1f}) "
                    f"— check cart clamp / axis / lease"
                )
        finally:
            self.arm.limits.cart_max_step_m = old
        return None

    def _estop_only(self) -> bool:
        return os.path.isfile(
            os.environ.get("AIRBOT_ESTOP_FLAG", "/tmp/airbot_estop.flag")
        )

    def _keep_gripper_closed(self, log: Callable[[str], None]) -> None:
        """Never drop the bottle during offer / light retreat."""
        try:
            self.arm.set_gripper(self.close_ratio)
        except Exception as exc:
            log(f"grasp: gripper re-close warn: {exc}")

    def _offer_delta_cam(
        self, face_xyz: Sequence[float]
    ) -> Tuple[list[float], list[float], float, float]:
        """Camera-frame jog that stops offer_dist in front of face along cam→face.

        Returns (delta_cam, offer_target, face_range, remain_err).
        """
        fx, fy, fz = float(face_xyz[0]), float(face_xyz[1]), float(face_xyz[2])
        r = math.sqrt(fx * fx + fy * fy + fz * fz)
        offer = max(0.04, float(self.face_offer_dist_m))
        if r < 1e-4:
            return [0.0, 0.0, 0.0], [0.0, 0.0, 0.0], r, r
        # Point on the camera→face ray that is `offer` metres before the face.
        scale = max(0.0, (r - offer) / r)
        target = [fx * scale, fy * scale, fz * scale]
        # Camera origin ≈ eye-in-hand; delta to that target is the target itself.
        remain = abs(r - offer)
        return target, target, r, remain

    def _run_offer_to_face(
        self,
        abort: Callable[[], bool],
        log: Callable[[str], None],
        step: Callable[[str], None],
        *,
        get_stored_offer_pose: Optional[
            Callable[[], Optional[dict]]
        ] = None,
    ) -> Tuple[bool, str]:
        """Post-CLOSE+LIFT: bring bottle to mouth-open stored offer pose + HOLD."""
        step("OFFER_TO_FACE")
        if not self.face_offer:
            log("grasp: OFFER_TO_FACE skipped (AIRBOT_FACE_OFFER=0)")
            return True, "offer skipped"
        if get_stored_offer_pose is None:
            log("grasp: OFFER_TO_FACE skipped (no stored pose loader)")
            return False, "no stored pose loader"

        self._keep_gripper_closed(log)
        try:
            stored = get_stored_offer_pose()
        except Exception as exc:
            log(f"grasp: stored pose load err: {exc}")
            stored = None
        if not stored:
            log(
                "grasp: OFFER_TO_FACE FAIL — pose stockée manquante/périmée "
                f"(>{self.face_offer_stale_s:.0f}s) — retrait léger"
            )
            return False, "stored face pose missing/stale"

        face = stored.get("face_xyz")
        offer_cam = stored.get("offer_xyz")
        offer_base = stored.get("offer_xyz_base")
        age_s = float(stored.get("age_s") or 0.0)
        if offer_cam is None and face is not None:
            _d, offer_cam, _r, _e = self._offer_delta_cam(face)
        if offer_cam is None and offer_base is None:
            log("grasp: OFFER_TO_FACE FAIL — stored pose incomplete")
            return False, "stored pose incomplete"

        face_s = (
            f"face_xyz=({float(face[0]):+.3f},{float(face[1]):+.3f},{float(face[2]):.3f})"
            if face is not None
            else "face_xyz=?"
        )
        offer_s = (
            f"offer_cam=({float(offer_cam[0]):+.3f},{float(offer_cam[1]):+.3f},"
            f"{float(offer_cam[2]):.3f})"
            if offer_cam is not None
            else "offer_cam=?"
        )
        log(
            f"grasp: OFFER_TO_FACE stored-only age={age_s:.1f}s {face_s} {offer_s} "
            f"z_depth={stored.get('z_depth')} uv={stored.get('uv')} "
            f"hold={self.face_offer_hold_s:.1f}s (no live re-detect)"
        )

        traveled_total = 0.0
        last_err = 0.0
        deadline = time.monotonic() + self.face_offer_timeout_s

        # Prefer absolute base target (cam→base at mouth-open snapshot).
        if offer_base is not None and len(offer_base) >= 3:
            while time.monotonic() < deadline:
                if self._estop_only() or abort():
                    return False, "aborted during offer"
                cur = self._pose_xyz()
                if cur is None:
                    log("grasp: OFFER_TO_FACE no TCP pose — stop")
                    break
                d_base = [
                    float(offer_base[0]) - float(cur[0]),
                    float(offer_base[1]) - float(cur[1]),
                    float(offer_base[2]) - float(cur[2]),
                ]
                last_err = math.sqrt(sum(c * c for c in d_base))
                log(
                    f"grasp: OFFER_TO_FACE base target "
                    f"({float(offer_base[0]):+.3f},{float(offer_base[1]):+.3f},"
                    f"{float(offer_base[2]):.3f}) err={last_err*100:.1f}cm "
                    f"traveled={traveled_total*100:.1f}cm"
                )
                if last_err <= self.face_offer_tol_m:
                    break
                budget = max(0.0, self.face_offer_max_travel_m - traveled_total)
                if budget < 0.01:
                    log(
                        f"grasp: OFFER_TO_FACE max travel "
                        f"{self.face_offer_max_travel_m*100:.0f}cm reached"
                    )
                    break
                self._keep_gripper_closed(log)
                pos0 = self._pose_xyz()
                err = self._jog_base_chunked(
                    d_base,
                    lambda: self._estop_only(),
                    log,
                    "OFFER_TO_FACE",
                    ignore_visual_abort=True,
                    max_travel_m=min(budget, last_err),
                )
                pos1 = self._pose_xyz()
                if pos0 is not None and pos1 is not None:
                    traveled_total += self._dist(pos0, pos1)
                if err:
                    self._keep_gripper_closed(log)
                    return False, err
                time.sleep(max(0.08, self.settle_s))
                # Single corrective pass is enough for a frozen target.
                break
        else:
            # Fallback: stored cam offer as delta via live cam_tcp extrinsic.
            assert offer_cam is not None
            d_cam = [
                float(offer_cam[0]),
                float(offer_cam[1]),
                float(offer_cam[2]),
            ]
            mag = math.sqrt(sum(c * c for c in d_cam))
            last_err = mag
            if mag > self.face_offer_tol_m:
                budget = max(0.0, self.face_offer_max_travel_m)
                d_base, ext = self._cam_delta_base(d_cam)
                log(
                    f"grasp: OFFER_TO_FACE cam→base [{ext.mode}] "
                    f"|d_cam|={mag*100:.1f}cm "
                    f"d_base=({d_base[0]*1000:.0f},{d_base[1]*1000:.0f},"
                    f"{d_base[2]*1000:.0f})mm"
                )
                self._keep_gripper_closed(log)
                pos0 = self._pose_xyz()
                err = self._jog_base_chunked(
                    d_base,
                    lambda: self._estop_only(),
                    log,
                    "OFFER_TO_FACE",
                    ignore_visual_abort=True,
                    max_travel_m=min(budget, mag),
                )
                pos1 = self._pose_xyz()
                if pos0 is not None and pos1 is not None:
                    traveled_total += self._dist(pos0, pos1)
                    last_err = abs(mag - traveled_total)
                if err:
                    self._keep_gripper_closed(log)
                    return False, err

        self._keep_gripper_closed(log)
        log(
            f"grasp: OFFER_TO_FACE HOLD {self.face_offer_hold_s:.1f}s "
            f"(pose stockée) err≈{last_err*100:.1f}cm "
            f"traveled={traveled_total*100:.1f}cm"
        )
        if self.face_offer_hold_s > 0:
            t_hold = time.monotonic()
            while (time.monotonic() - t_hold) < self.face_offer_hold_s:
                if self._estop_only() or abort():
                    break
                if int((time.monotonic() - t_hold) * 5) % 5 == 0:
                    self._keep_gripper_closed(log)
                time.sleep(0.1)
        ok = last_err <= max(self.face_offer_tol_m * 2.5, 0.08) or traveled_total > 0.02
        return ok, (
            f"offer stored hold err={last_err*100:.1f}cm"
            if ok
            else f"offer soft-fail err={last_err*100:.1f}cm"
        )

    def run(
        self,
        abort: Optional[Callable[[], bool]] = None,
        log: Optional[Callable[[str], None]] = None,
        on_step: Optional[Callable[[str], None]] = None,
        range_m: Optional[float] = None,
        get_stored_offer_pose: Optional[
            Callable[[], Optional[dict]]
        ] = None,
    ) -> GraspResult:
        def _log(msg: str) -> None:
            if log:
                log(msg)

        def _step(name: str) -> None:
            _log(f"grasp_step: {name}")
            if on_step:
                on_step(name)

        def _aborted() -> bool:
            # Only ESTOP aborts mid-ADVANCE; FOV/YOLO loss must NOT truncate push.
            if self._estop_only():
                return True
            return bool(abort and abort())

        push = self.adaptive_push_m(range_m)
        # Retreat mirrors the adaptive advance so the arm returns similarly.
        retreat = push if abs(self.retreat_m - self.push_m) < 1e-6 else float(self.retreat_m)
        if range_m is not None and abs(self.retreat_m - self.push_m) < 1e-6:
            retreat = push

        cmd_m = 0.0
        exec_m = 0.0
        offer_ok: Optional[bool] = None
        try:
            # Re-arm if lease was dropped during approach/centering.
            if not self.arm._armed:
                self.arm.arm()

            delta_cm = None
            if range_m is not None:
                delta_cm = (float(range_m) - float(self.z_target)) * 100.0
            clamped = abs(push - self.push_m) > 1e-6 and (
                abs(push - self.push_max_m) < 1e-9 or abs(push - self.push_min_m) < 1e-9
            )
            _log(
                f"grasp: adaptive push={push*100:.1f}cm "
                f"(base={self.push_m*100:.0f}cm max={self.push_max_m*100:.0f}cm"
                + (
                    f", range={float(range_m)*100:.1f}cm, "
                    f"Δvs target={delta_cm:+.1f}cm"
                    if range_m is not None
                    else ""
                )
                + (", CLAMPED" if clamped else ", no_clamp")
                + ")"
            )
            if push + 1e-9 >= self.push_max_m and self.push_m >= self.push_max_m - 0.01:
                _log(
                    f"grasp: WARN push_max={self.push_max_m} too low vs base="
                    f"{self.push_m} — raise AIRBOT_GRASP_PUSH_MAX_M"
                )

            # --- GRASP_OPEN ---
            _step("GRASP_OPEN")
            self.arm.set_gripper(self.open_ratio)
            # No settle after open — ADVANCE immediately (cut grasp-entry hesitation).
            if self._estop_only():
                return GraspResult(
                    False, "aborted before advance", push_m=push, range_m=range_m
                )

            # --- ADVANCE (cam +Z → TCP/base via extrinsic) ---
            _step("ADVANCE")
            d_fwd, ext = self._cam_delta_base([0.0, 0.0, push])
            cmd_m = math.sqrt(sum(c * c for c in d_fwd))
            _log(
                f"grasp: advance {push*100:.1f} cm cam+Z → "
                f"base Δ=({d_fwd[0]*1000:.0f},{d_fwd[1]*1000:.0f},{d_fwd[2]*1000:.0f})mm "
                f"|base|={cmd_m*100:.1f}cm [{ext.mode}]"
            )
            pos0 = self._pose_xyz()
            # ignore_visual_abort: never truncate ADVANCE on YOLO FOV loss.
            err = self._jog_base_chunked(
                d_fwd,
                lambda: self._estop_only(),
                _log,
                "ADVANCE",
                ignore_visual_abort=True,
            )
            pos1 = self._pose_xyz()
            if pos0 is not None and pos1 is not None:
                exec_m = self._dist(pos0, pos1)
            _log(
                f"grasp: ADVANCE cmd_vs_exec cmd={cmd_m*100:.1f}cm "
                f"exec≈{exec_m*100:.1f}cm"
            )
            if err:
                return GraspResult(
                    False,
                    err,
                    push_m=push,
                    range_m=range_m,
                    cmd_m=cmd_m,
                    exec_m=exec_m,
                )
            time.sleep(self.settle_s)
            if self._estop_only():
                return GraspResult(
                    False,
                    "aborted after advance",
                    push_m=push,
                    range_m=range_m,
                    cmd_m=cmd_m,
                    exec_m=exec_m,
                )

            # --- CLOSE ---
            _step("CLOSE")
            self.arm.set_gripper(self.close_ratio)
            # Gripper close needs a short settle; keep brief.
            time.sleep(max(0.25, self.settle_s))
            if self._estop_only():
                return GraspResult(
                    False,
                    "aborted after close",
                    push_m=push,
                    range_m=range_m,
                    cmd_m=cmd_m,
                    exec_m=exec_m,
                )

            # --- LIFT_5 (base +Z = up) ---
            _step("LIFT_5")
            _log(f"grasp: lift {self.lift_m*100:.0f} cm base+Z")
            err = self._jog_base_chunked(
                [0.0, 0.0, self.lift_m],
                lambda: self._estop_only(),
                _log,
                "LIFT_5",
                ignore_visual_abort=True,
            )
            if err:
                return GraspResult(
                    False,
                    err,
                    push_m=push,
                    range_m=range_m,
                    cmd_m=cmd_m,
                    exec_m=exec_m,
                )
            time.sleep(self.settle_s)
            if self._estop_only():
                return GraspResult(
                    False,
                    "aborted after lift",
                    push_m=push,
                    range_m=range_m,
                    cmd_m=cmd_m,
                    exec_m=exec_m,
                )

            # --- OFFER_TO_FACE (stored mouth-open pose only; HOLD; no re-detect) ---
            offer_msg = "offer skipped"
            if self.face_offer:
                offer_ok, offer_msg = self._run_offer_to_face(
                    _aborted,
                    _log,
                    _step,
                    get_stored_offer_pose=get_stored_offer_pose,
                )
                _log(f"grasp: OFFER_TO_FACE result ok={offer_ok} ({offer_msg})")
                self._keep_gripper_closed(_log)
                # Prefer light retreat after offer (or timeout) instead of full home.
                if self.face_offer_retreat_m > 0.0:
                    retreat = float(self.face_offer_retreat_m)
                    _log(
                        f"grasp: post-offer light retreat={retreat*100:.0f}cm "
                        f"(was adaptive {push*100:.0f}cm)"
                    )

            if self._estop_only():
                return GraspResult(
                    False,
                    "aborted after offer",
                    push_m=push,
                    range_m=range_m,
                    cmd_m=cmd_m,
                    exec_m=exec_m,
                    offer_ok=offer_ok,
                )

            # --- RETREAT (cam −Z; light after offer, else adaptive) ---
            _step("RETREAT")
            d_back, ext2 = self._cam_delta_base([0.0, 0.0, -abs(retreat)])
            _log(
                f"grasp: retreat {abs(retreat)*100:.1f} cm cam−Z → "
                f"base Δ=({d_back[0]*1000:.0f},{d_back[1]*1000:.0f},{d_back[2]*1000:.0f})mm "
                f"[{ext2.mode}]"
            )
            self._keep_gripper_closed(_log)
            err = self._jog_base_chunked(
                d_back,
                lambda: self._estop_only(),
                _log,
                "RETREAT",
                ignore_visual_abort=True,
            )
            if err:
                return GraspResult(
                    False,
                    err,
                    push_m=push,
                    range_m=range_m,
                    cmd_m=cmd_m,
                    exec_m=exec_m,
                    offer_ok=offer_ok,
                )

            _step("DONE")
            return GraspResult(
                True,
                f"grasp complete (push={push*100:.1f}cm "
                f"adv_cmd={cmd_m*100:.1f}cm adv_exec≈{exec_m*100:.1f}cm"
                f", offer={offer_msg})",
                push_m=push,
                range_m=range_m,
                cmd_m=cmd_m,
                exec_m=exec_m,
                offer_ok=offer_ok,
            )
        except Exception as exc:
            return GraspResult(
                False,
                f"grasp failed: {exc}",
                push_m=push,
                range_m=range_m,
                cmd_m=cmd_m,
                exec_m=exec_m,
                offer_ok=offer_ok,
            )
