"""AIRBOT P7 driver for RDK X5 (gRPC) with dry-run fallback."""

from __future__ import annotations

import math
import os
import time
from dataclasses import dataclass, field
from typing import Any, List, Optional, Sequence, Tuple

from .kinematics import (
    NUM_JOINTS,
    euler_to_quaternion,
    forward_kinematics,
    quaternion_to_euler,
)
from .poses import SAFE_POSES
from .safety import SafetyLimits


def _env_bool(name: str, default: bool = False) -> bool:
    v = os.environ.get(name)
    if v is None:
        return default
    return v.strip().lower() in ("1", "true", "yes", "on")


def _env_float(name: str, default: float) -> float:
    try:
        return float(os.environ.get(name, default))
    except (TypeError, ValueError):
        return float(default)


def named_pose_speed_limits() -> Tuple[float, float, float]:
    """
    Slow caps for Accueil/Home/Observation (and other SAFE_POSES).

    Returns (max_vel_rad_s, velocity_scaling, acceleration_scaling).
    Defaults are clearly below manual-UI jog max_vel (~0.12) and SDK
    JointMoveOptions defaults (vel=0.4, accel=0.3).
    """
    # SDK rejects joint speeds below ~0.55 rad/s (logged: "no less than 0.5499").
    # Cap raised so Accueil/home can actually apply faster PTP.
    max_vel = max(0.55, min(1.50, _env_float("AIRBOT_HOME_MAX_VEL", 0.80)))
    accel = max(0.05, min(1.0, _env_float("AIRBOT_HOME_ACCEL", 0.40)))
    # Optional explicit vel scale; else derive from max_vel (Play-safe).
    vel_scale = _env_float(
        "AIRBOT_HOME_VEL_SCALE", max(0.35, min(0.75, max_vel / 1.20))
    )
    vel_scale = max(0.20, min(1.0, vel_scale))
    return max_vel, vel_scale, accel


@dataclass
class ArmState:
    q: List[float] = field(default_factory=lambda: [0.0] * NUM_JOINTS)
    tcp: List[float] = field(default_factory=lambda: [0.3, 0.0, 0.3])
    orientation: Tuple[float, float, float, float] = (0.0, 0.0, 0.0, 1.0)
    gripper_mm: float = 70.0
    armed: bool = False
    dry_run: bool = True
    connected: bool = False
    message: str = ""


class AirbotArm:
    """Thin safe wrapper around arm_p7_sdk.AirbotClient (+ dry-run)."""

    GRIPPER_MAX_MM = 70.0

    def __init__(
        self,
        host: Optional[str] = None,
        port: Optional[int] = None,
        dry_run: Optional[bool] = None,
        client_name: Optional[str] = None,
        limits: Optional[SafetyLimits] = None,
    ) -> None:
        self.host = host or os.environ.get("AIRBOT_HOST", "192.168.25.201")
        self.port = int(port or os.environ.get("AIRBOT_PORT", "50071"))
        if dry_run is None:
            dry_run = _env_bool("AIRBOT_DRY_RUN", False)
        self.dry_run = dry_run
        self.client_name = client_name or os.environ.get(
            "AIRBOT_CLIENT_NAME", "rdk-x5-vigibot"
        )
        self.limits = limits or SafetyLimits()
        self._client: Any = None
        self._sdk: Any = None
        self._armed = False
        self._freedrive = False
        self._eef_csp = False
        self._state = ArmState(dry_run=self.dry_run)
        # Simulated pose when dry-run / offline.
        self._sim_pos = [0.30, 0.0, 0.35]
        self._sim_rpy = [0.0, 0.0, 0.0]
        self._sim_q = list(SAFE_POSES["observation"]["q"])
        self._sim_grip = 70.0

    # ---- lifecycle ---------------------------------------------------------

    def connect(self, timeout_s: float = 5.0) -> ArmState:
        if self.dry_run:
            self._armed = False
            self._freedrive = False
            self._state = ArmState(
                q=list(self._sim_q),
                tcp=list(self._sim_pos),
                orientation=euler_to_quaternion(*self._sim_rpy),
                gripper_mm=self._sim_grip,
                armed=False,
                dry_run=True,
                connected=True,
                message="DRY_RUN — no gRPC to P7",
            )
            return self.read_state()

        try:
            import arm_p7_sdk as sdk  # type: ignore
        except ImportError as exc:
            raise RuntimeError(
                "arm_p7_sdk missing — run scripts/install_airbot_sdk_rdk.sh "
                "or set AIRBOT_DRY_RUN=1"
            ) from exc

        self._sdk = sdk
        client = sdk.AirbotClient(
            backend="grpc",
            host=self.host,
            port=self.port,
            client_name=self.client_name,
        )
        deadline = time.monotonic() + timeout_s
        svc = None
        while time.monotonic() < deadline:
            try:
                svc = client.get_service_state()
                if svc is not None and getattr(svc, "valid", False):
                    break
            except Exception:
                pass
            time.sleep(0.1)
        if svc is None or not getattr(svc, "valid", False):
            try:
                client.close()
            except Exception:
                pass
            raise RuntimeError(
                f"AIRBOT P7 unreachable at {self.host}:{self.port} "
                f"(set AIRBOT_DRY_RUN=1 to develop offline)"
            )
        self._client = client
        self._state.connected = True
        self._state.dry_run = False
        self._state.message = f"connected {self.host}:{self.port}"
        return self.read_state()

    def close(self) -> None:
        try:
            if self._armed:
                self.disarm()
        except Exception:
            pass
        if self._client is not None:
            try:
                self._client.close()
            except Exception:
                pass
        self._client = None
        self._state.connected = False

    def __enter__(self) -> "AirbotArm":
        self.connect()
        return self

    def __exit__(self, *args: Any) -> None:
        self.close()

    # ---- state -------------------------------------------------------------

    def read_state(self) -> ArmState:
        if self.dry_run or self._client is None:
            self._state.q = list(self._sim_q)
            self._state.tcp = list(self._sim_pos)
            self._state.orientation = euler_to_quaternion(*self._sim_rpy)
            self._state.gripper_mm = self._sim_grip
            self._state.armed = self._armed
            self._state.dry_run = True
            self._state.connected = True
            return self._state

        js = self._client.get_arm_joint_state()
        if js is not None and getattr(js, "angles", None):
            self._state.q = [float(x) for x in js.angles[:NUM_JOINTS]]
        pose = None
        try:
            pose = self._client.get_end_pose()
        except Exception:
            pose = None
        if pose is not None and getattr(pose, "position", None):
            self._state.tcp = [float(x) for x in pose.position[:3]]
            ori = getattr(pose, "orientation", None)
            if ori is not None and len(ori) >= 4:
                self._state.orientation = (
                    float(ori[0]),
                    float(ori[1]),
                    float(ori[2]),
                    float(ori[3]),
                )
        else:
            _, tcp = forward_kinematics(self._state.q)
            self._state.tcp = list(tcp)
        try:
            eef = self._client.get_eef_joint_state()
            if eef is not None and getattr(eef, "eef_pos", None):
                self._state.gripper_mm = float(eef.eef_pos[0])
        except Exception:
            pass
        self._state.armed = self._armed
        self._state.dry_run = False
        self._state.connected = True
        return self._state

    # ---- arming ------------------------------------------------------------

    def arm(self) -> None:
        if self._armed and not self._freedrive:
            return
        if self.dry_run or self._client is None:
            self._freedrive = False
            self._armed = True
            self._state.armed = True
            self._state.message = "DRY_RUN armed"
            return
        # EMERGENCY_STOPPED rejects every switch — clear before acquire.
        try:
            self._client.set_arm_emergency_stop(False)
            time.sleep(0.05)
        except Exception:
            pass
        try:
            self._client.clear_error()
        except Exception:
            pass
        ok = False
        last_err = None
        # Retry acquire: SIGKILL'd UI may hold lease briefly after /api/yield.
        # Cap backoff — old 0.25*attempt summed to ~7s of pure sleep on sticky lease.
        for attempt in range(1, 8):
            try:
                ok = bool(
                    self._client.acquire_control(
                        lease_ms=20_000, renew_period_s=4.0, preempt=True
                    )
                )
            except Exception as exc:
                last_err = exc
                ok = False
            if ok:
                break
            time.sleep(min(0.12 * attempt, 0.35))
        if not ok:
            raise RuntimeError(
                f"acquire_control failed after retries "
                f"(another client holds the lease?) {last_err or ''}"
            )
        # FSM often rejects SERVO unless we park in IDLE first.
        # Also exits gravity-compensation (freedrive) via idle → servo.
        try:
            self._client.switch_controller(
                self._sdk.Controller.idle, timeout_ms=5_000
            )
            time.sleep(0.08)
        except Exception:
            pass
        sw = bool(
            self._client.switch_controller(
                self._sdk.Controller.servo_control, timeout_ms=5_000
            )
        )
        if not sw:
            try:
                st = self._client.get_service_state()
                msg = repr(st)
            except Exception:
                msg = "unknown"
            self._client.release_control()
            raise RuntimeError(
                f"switch_controller(servo_control) failed — state={msg}"
            )
        try:
            # Clamp to SDK floor (~0.55) — below that set_arm_speed errors and
            # the arm keeps a stale/crawl speed (seen in cup grab logs).
            spd = [max(0.55, float(v)) for v in self.limits.max_vel]
            self._client.set_arm_speed(spd)
            self._state.message = f"armed servo_control speed0={spd[0]:.2f}"
        except Exception as exc:
            self._state.message = f"armed servo_control (speed set failed: {exc})"
        self._freedrive = False
        self._armed = True
        self._state.armed = True

    def disarm(self) -> None:
        if self.dry_run or self._client is None:
            self._armed = False
            self._freedrive = False
            self._eef_csp = False
            self._state.armed = False
            self._state.message = "DRY_RUN disarmed"
            return
        try:
            self.set_gripper_idle()
        except Exception:
            pass
        try:
            self._client.switch_controller(
                self._sdk.Controller.idle, timeout_ms=5_000
            )
        except Exception:
            pass
        try:
            self._client.release_control()
        except Exception:
            pass
        self._armed = False
        self._freedrive = False
        self._eef_csp = False
        self._state.armed = False
        self._state.message = "disarmed idle"

    def estop(self) -> None:
        if self.dry_run or self._client is None:
            self._armed = False
            self._freedrive = False
            self._state.armed = False
            self._state.message = "DRY_RUN ESTOP"
            return
        try:
            self._client.set_arm_emergency_stop(True)
        except Exception:
            pass
        self._armed = False
        self._freedrive = False
        self._state.armed = False
        self._state.message = "ESTOP"

    # ---- freedrive / gravity compensation (hand guide) ---------------------

    def enable_freedrive(self) -> None:
        """Enter SDK gravity compensation so the arm can be moved by hand."""
        if self._freedrive:
            return
        if self.dry_run or self._client is None:
            self._freedrive = True
            self._armed = False
            self._state.armed = False
            self._state.message = "DRY_RUN FREEDRIVE ACTIF"
            return
        # EMERGENCY_STOPPED rejects mode switches — clear before acquire.
        try:
            self._client.set_arm_emergency_stop(False)
            time.sleep(0.35)
        except Exception:
            pass
        try:
            self._client.clear_error()
        except Exception:
            pass
        ok = bool(
            self._client.acquire_control(
                lease_ms=15_000, renew_period_s=5.0, preempt=True
            )
        )
        if not ok:
            raise RuntimeError(
                "acquire_control failed for freedrive (another client holds the lease?)"
            )
        # Servo / planning → idle first; gravity FSM switch is more reliable from idle.
        try:
            self._client.switch_controller(
                self._sdk.Controller.idle, timeout_ms=5_000
            )
            time.sleep(0.45)
        except Exception:
            pass
        res = bool(self._client.enter_gravity_compensation_mode(timeout_ms=5_000))
        if not res:
            try:
                st = self._client.get_service_state()
                msg = repr(st)
            except Exception:
                msg = "unknown"
            raise RuntimeError(
                f"enter_gravity_compensation_mode failed — state={msg}"
            )
        self._freedrive = True
        self._armed = False  # not in servo_control; jog/pose blocked
        self._state.armed = False
        self._state.message = "FREEDRIVE ACTIF"

    def disable_freedrive(self, rearm: bool = False) -> None:
        """Leave gravity compensation; optionally re-enter servo_control."""
        if self.dry_run or self._client is None:
            self._freedrive = False
            self._state.message = "DRY_RUN freedrive off"
            if rearm:
                self.arm()
            return
        try:
            self._client.switch_controller(
                self._sdk.Controller.idle, timeout_ms=5_000
            )
        except Exception:
            pass
        self._freedrive = False
        self._armed = False
        self._state.armed = False
        self._state.message = "freedrive off (idle)"
        if rearm:
            self.arm()

    # ---- motion ------------------------------------------------------------

    def _ensure_armed(self) -> None:
        if self._freedrive:
            raise RuntimeError("FREEDRIVE ACTIF — désactiver Guide main avant motion")
        if not self._armed:
            raise RuntimeError("arm not armed — call arm() first")

    def move_joints(self, q: Sequence[float], blocking: bool = False) -> bool:
        self._ensure_armed()
        q7 = [float(x) for x in q[:NUM_JOINTS]]
        lo, hi = self.limits.soft_lower(), self.limits.soft_upper()
        for i in range(NUM_JOINTS):
            q7[i] = min(max(q7[i], lo[i]), hi[i])
        if self.dry_run or self._client is None:
            self._sim_q = q7
            _, tcp = forward_kinematics(q7)
            self._sim_pos = list(tcp)
            return True
        opts = self._sdk.JointMoveOptions(
            eff=self.limits.effective_max_torque(),
            blocking=bool(blocking),
        )
        return bool(self._client.move_joint(q7, opts, timeout_ms=500 if not blocking else 30_000))

    def apply_named_pose(self, pose_id: str, blocking: bool = True) -> bool:
        """Move to a SAFE_POSES entry with dedicated slow home speed/accel caps.

        Uses planning PTP so ``AIRBOT_HOME_MAX_VEL`` / ``AIRBOT_HOME_ACCEL``
        (velocity & acceleration scaling) actually apply, then returns to
        servo_control so jog / grasp paths stay usable.
        """
        if pose_id not in SAFE_POSES:
            raise ValueError(f"unknown pose {pose_id}")
        self._ensure_armed()
        q = SAFE_POSES[pose_id]["q"]
        max_vel, vel_scale, accel_scale = named_pose_speed_limits()
        spd = [max_vel] * NUM_JOINTS
        msg = (
            f"named_pose[{pose_id}] max_vel={max_vel:.3f} rad/s "
            f"vel_scale={vel_scale:.3f} accel_scale={accel_scale:.3f}"
        )
        print(f"[airbot] {msg}", flush=True)
        self._state.message = msg

        if self.dry_run or self._client is None:
            return self.move_joints(q, blocking=blocking)

        q7 = [float(x) for x in q[:NUM_JOINTS]]
        lo, hi = self.limits.soft_lower(), self.limits.soft_upper()
        for i in range(NUM_JOINTS):
            q7[i] = min(max(q7[i], lo[i]), hi[i])

        # Servo → idle → planning for PTP, then restore servo + jog speeds.
        try:
            self._client.switch_controller(
                self._sdk.Controller.idle, timeout_ms=5_000
            )
            time.sleep(0.12)
        except Exception:
            pass
        if not bool(
            self._client.switch_controller(
                self._sdk.Controller.planning_control, timeout_ms=8_000
            )
        ):
            raise RuntimeError(
                f"switch_controller(planning_control) failed for pose {pose_id}"
            )
        try:
            try:
                self._client.set_arm_speed(spd)
            except Exception:
                pass
            opts = self._sdk.JointMoveOptions(
                eff=self.limits.effective_max_torque(),
                motion_type="ptp",
                velocity_scaling_factor=float(vel_scale),
                acceleration_scaling_factor=float(accel_scale),
                allow_planning_time=5.0,
                blocking=bool(blocking),
            )
            ok = bool(
                self._client.move_joint(
                    q7, opts, timeout_ms=2_000 if not blocking else 60_000
                )
            )
        finally:
            try:
                self._client.switch_controller(
                    self._sdk.Controller.idle, timeout_ms=5_000
                )
                time.sleep(0.10)
            except Exception:
                pass
            sw = bool(
                self._client.switch_controller(
                    self._sdk.Controller.servo_control, timeout_ms=5_000
                )
            )
            if not sw:
                self._armed = False
                raise RuntimeError(
                    f"return to servo_control after pose {pose_id} failed"
                )
            try:
                self._client.set_arm_speed(list(self.limits.max_vel))
            except Exception:
                pass
        return ok

    def get_pose(self) -> Tuple[List[float], Tuple[float, float, float, float]]:
        st = self.read_state()
        return list(st.tcp), tuple(st.orientation)  # type: ignore[return-value]

    def move_pose(
        self,
        position: Sequence[float],
        orientation: Optional[Sequence[float]] = None,
        blocking: bool = False,
    ) -> bool:
        """Cartesian servo via SDK move_end_pose (or dry-run integrate)."""
        self._ensure_armed()
        pos = [float(position[0]), float(position[1]), float(position[2])]
        if pos[2] < self.limits.z_min_m:
            pos[2] = self.limits.z_min_m
        cur_pos, cur_ori = self.get_pose()
        # Clamp step size for safety.
        dx = pos[0] - cur_pos[0]
        dy = pos[1] - cur_pos[1]
        dz = pos[2] - cur_pos[2]
        dist = math.sqrt(dx * dx + dy * dy + dz * dz)
        max_step = self.limits.cart_max_step_m
        if dist > max_step > 0:
            s = max_step / dist
            pos = [
                cur_pos[0] + dx * s,
                cur_pos[1] + dy * s,
                cur_pos[2] + dz * s,
            ]
        if orientation is None:
            ori = cur_ori
        else:
            ori = (
                float(orientation[0]),
                float(orientation[1]),
                float(orientation[2]),
                float(orientation[3]),
            )

        if self.dry_run or self._client is None:
            self._sim_pos = list(pos)
            self._sim_rpy = list(quaternion_to_euler(ori))
            return True

        pose = self._sdk.CartesianPose(position=tuple(pos), orientation=ori)
        opts = self._sdk.CartesianMoveOptions(
            eff=self.limits.effective_max_torque(),
            blocking=bool(blocking),
        )
        return bool(
            self._client.move_end_pose(
                pose, opts, timeout_ms=800 if not blocking else 30_000
            )
        )

    def jog_tcp(
        self,
        dxyz: Sequence[float],
        drpy: Optional[Sequence[float]] = None,
        blocking: bool = False,
    ) -> bool:
        """Relative jog in base frame (m / rad)."""
        pos, ori = self.get_pose()
        target = [
            pos[0] + float(dxyz[0]),
            pos[1] + float(dxyz[1]),
            pos[2] + float(dxyz[2]),
        ]
        if drpy is None:
            return self.move_pose(target, ori, blocking=blocking)
        r, p, y = quaternion_to_euler(ori)
        r += float(drpy[0])
        p += float(drpy[1])
        y += float(drpy[2])
        return self.move_pose(target, euler_to_quaternion(r, p, y), blocking=blocking)

    def move_ptp_delta(
        self,
        dxyz: Sequence[float],
        *,
        max_delta_m: float = 0.20,
        velocity_scale: float = 0.45,
        acceleration_scale: float = 0.30,
        blocking: bool = True,
        return_to_servo: bool = False,
    ) -> bool:
        """
        Relative Cartesian PTP in base frame via planning_control.

        Bypasses servo cart_max_step (needed for ~18 cm insert moves).
        Clamps |Δ| to max_delta_m for safety. Leaves arm in idle unless
        return_to_servo=True (re-enters servo_control).
        """
        self._ensure_armed()
        dx = float(dxyz[0])
        dy = float(dxyz[1])
        dz = float(dxyz[2])
        dist = math.sqrt(dx * dx + dy * dy + dz * dz)
        if dist < 1e-6:
            return True
        if dist > max_delta_m > 0:
            s = max_delta_m / dist
            dx, dy, dz = dx * s, dy * s, dz * s
            dist = max_delta_m

        pos, ori = self.get_pose()
        target = [pos[0] + dx, pos[1] + dy, pos[2] + dz]
        if target[2] < self.limits.z_min_m:
            target[2] = self.limits.z_min_m

        if self.dry_run or self._client is None:
            self._sim_pos = list(target)
            self._state.message = (
                f"DRY_RUN PTP Δ=({dx*1000:.0f},{dy*1000:.0f},{dz*1000:.0f})mm"
            )
            return True

        # Servo lease → idle → planning for PTP, then optional servo restore.
        try:
            self._client.switch_controller(
                self._sdk.Controller.idle, timeout_ms=5_000
            )
            time.sleep(0.45)
        except Exception:
            pass
        if not bool(
            self._client.switch_controller(
                self._sdk.Controller.planning_control, timeout_ms=8_000
            )
        ):
            raise RuntimeError("switch_controller(planning_control) failed for PTP")
        try:
            self._client.set_arm_speed([0.55] * NUM_JOINTS)
        except Exception:
            pass

        pose = self._sdk.CartesianPose(position=tuple(target), orientation=ori)
        opts = self._sdk.CartesianMoveOptions(
            eff=self.limits.effective_max_torque(),
            motion_type="ptp",
            velocity_scaling_factor=float(velocity_scale),
            acceleration_scaling_factor=float(acceleration_scale),
            allow_planning_time=5.0,
            blocking=bool(blocking),
        )
        ok = bool(
            self._client.move_end_pose(
                pose, opts, timeout_ms=30_000 if blocking else 2_000
            )
        )
        self._state.message = (
            f"PTP Δ=({dx*1000:.0f},{dy*1000:.0f},{dz*1000:.0f})mm ok={ok}"
        )

        try:
            self._client.switch_controller(
                self._sdk.Controller.idle, timeout_ms=5_000
            )
            time.sleep(0.35)
        except Exception:
            pass
        if return_to_servo:
            sw = bool(
                self._client.switch_controller(
                    self._sdk.Controller.servo_control, timeout_ms=5_000
                )
            )
            if not sw:
                self._armed = False
                raise RuntimeError("return to servo_control after PTP failed")
            try:
                self._client.set_arm_speed(list(self.limits.max_vel))
            except Exception:
                pass
        else:
            # Still hold lease; motion stack idle until next arm()/PTP.
            pass
        return ok

    # ---- gripper -----------------------------------------------------------

    def set_gripper(self, ratio: float) -> bool:
        """ratio 0=closed .. 1=open."""
        self._ensure_armed()
        ratio = max(0.0, min(1.0, float(ratio)))
        mm = round(ratio * self.GRIPPER_MAX_MM, 1)
        if self.dry_run or self._client is None:
            self._sim_grip = mm
            return True
        if not self._eef_csp:
            ok = bool(
                self._client.switch_eef_control_mode(
                    self._sdk.EEFControlMode.csp, timeout_ms=3_000
                )
            )
            if not ok:
                raise RuntimeError("EEF CSP switch failed")
            self._eef_csp = True
            try:
                self._client.set_eef_speed(self.limits.gripper_speed_mms)
            except Exception:
                pass
        opts = self._sdk.EEFMoveOptions(
            eff=[self.limits.gripper_effort],
            blocking=False,
        )
        return bool(self._client.move_eef([mm], opts, timeout_ms=500))

    def set_gripper_idle(self) -> None:
        if self.dry_run or self._client is None:
            self._eef_csp = False
            return
        if self._eef_csp:
            try:
                self._client.switch_eef_control_mode(
                    self._sdk.EEFControlMode.idle, timeout_ms=3_000
                )
            except Exception:
                pass
        self._eef_csp = False

    def to_dict(self) -> dict:
        st = self.read_state()
        return {
            "connected": st.connected,
            "armed": st.armed,
            "freedrive": bool(self._freedrive),
            "dry_run": st.dry_run,
            "host": self.host,
            "port": self.port,
            "q": st.q,
            "tcp": st.tcp,
            "orientation": list(st.orientation),
            "gripper_mm": st.gripper_mm,
            "message": st.message,
        }
