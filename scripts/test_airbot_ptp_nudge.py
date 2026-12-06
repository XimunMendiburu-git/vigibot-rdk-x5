#!/usr/bin/env python3
"""Small Cartesian PTP move (planning_control) — approach-style nudge then return."""

from __future__ import annotations

import math
import os
import sys
import time
import traceback

ROOT = os.path.expanduser("~/vigibot-airbot")
sys.path.insert(0, os.path.expanduser("~/.local/lib/python3.10/site-packages"))
sys.path.insert(0, os.path.join(ROOT, "scripts"))
sys.path.insert(0, os.path.join(ROOT, "third_party"))

from arm_p7_sdk import (  # noqa: E402
    AirbotClient,
    CartesianMoveOptions,
    CartesianPose,
    Controller,
)


def main() -> int:
    host = os.environ.get("AIRBOT_HOST", "192.168.25.201")
    port = int(os.environ.get("AIRBOT_PORT", "50071"))
    # Approach-like: forward +X and slightly down -Z (meters). Keep tiny.
    dx = float(os.environ.get("AIRBOT_PTP_DX_M", "0.025"))
    dz = float(os.environ.get("AIRBOT_PTP_DZ_M", "-0.015"))
    vel = float(os.environ.get("AIRBOT_PTP_VEL", "0.12"))
    acc = float(os.environ.get("AIRBOT_PTP_ACC", "0.10"))
    hold_s = float(os.environ.get("AIRBOT_PTP_HOLD_S", "1.0"))

    client = AirbotClient(
        backend="grpc", host=host, port=port, client_name="rdk-ptp-nudge"
    )
    switched = False
    try:
        st = client.get_service_state()
        print("fsm_before", None if st is None else st.fsm_state)
        print("estop_clear", client.set_arm_emergency_stop(False))
        time.sleep(0.4)

        pose0 = client.get_end_pose()
        if pose0 is None or not pose0.position:
            print("FAIL: no end pose")
            return 2
        p0 = [float(x) for x in pose0.position[:3]]
        o0 = [float(x) for x in pose0.orientation[:4]]
        print(f"tcp_before={p0}")
        print(f"ori={o0}")

        ok = client.acquire_control(preempt=True)
        print("acquire", ok)
        if not ok:
            return 3

        # Park idle then enter planning (PTP).
        client.switch_controller(Controller.idle, timeout_ms=5000)
        time.sleep(0.55)
        if not client.switch_controller(Controller.planning_control, timeout_ms=8000):
            print("FAIL: switch planning_control")
            return 4
        switched = True
        st = client.get_service_state()
        print("fsm_planning", None if st is None else st.fsm_state)

        # Joint speed floor on this FW is ~0.55 rad/s — use that, rely on scaling.
        client.set_arm_speed([0.55] * 7)

        target = [p0[0] + dx, p0[1], p0[2] + dz]
        # Soft floor — do not dive below 0.12 m.
        if target[2] < 0.12:
            target[2] = 0.12
        print(f"ptp_target={target} dx={dx} dz={dz} vel={vel} acc={acc}")

        opts = CartesianMoveOptions(
            eff=[6.0, 6.0, 5.0, 5.0, 3.0, 3.0, 2.0],
            motion_type="ptp",
            velocity_scaling_factor=vel,
            acceleration_scaling_factor=acc,
            allow_planning_time=5.0,
            blocking=True,
        )
        pose_t = CartesianPose(position=tuple(target), orientation=tuple(o0))
        t0 = time.monotonic()
        res = client.move_end_pose(pose_t, opts, timeout_ms=30_000)
        dt = time.monotonic() - t0
        pose1 = client.get_end_pose()
        p1 = [float(x) for x in pose1.position[:3]] if pose1 and pose1.position else None
        print(f"ptp_go ok={res} dt={dt:.2f}s tcp={p1}")
        if not res:
            return 5

        time.sleep(hold_s)

        pose_back = CartesianPose(position=tuple(p0), orientation=tuple(o0))
        t1 = time.monotonic()
        res2 = client.move_end_pose(pose_back, opts, timeout_ms=30_000)
        dt2 = time.monotonic() - t1
        pose2 = client.get_end_pose()
        p2 = [float(x) for x in pose2.position[:3]] if pose2 and pose2.position else None
        print(f"ptp_back ok={res2} dt={dt2:.2f}s tcp={p2}")
        if not res2:
            return 6

        if p1 is not None:
            err = math.sqrt(sum((p1[i] - target[i]) ** 2 for i in range(3)))
            print(f"reach_error_go={err*1000:.1f}mm")
        print("OK ptp nudge")
        return 0
    except Exception:
        traceback.print_exc()
        return 7
    finally:
        if switched:
            try:
                client.switch_controller(Controller.idle, timeout_ms=5000)
            except Exception:
                pass
        try:
            client.release_control()
        except Exception:
            pass
        client.close()


if __name__ == "__main__":
    raise SystemExit(main())
