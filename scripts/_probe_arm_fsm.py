#!/usr/bin/env python3
"""Dump P7 FSM / clear estop / tiny slow joint nudge."""

from __future__ import annotations

import math
import os
import sys
import time
import traceback

ROOT = os.path.expanduser("~/vigibot-airbot")
# Prefer site-packages (real loguru/grpcio) over third_party shim.
sys.path.insert(0, os.path.join(ROOT, "scripts"))
# arm_p7_sdk lives in third_party — but exclude loguru package dir pollution
# by putting user site first after import path tweak below.
import site

site.addsitedir(os.path.expanduser("~/.local/lib/python3.10/site-packages"))
sys.path.insert(0, os.path.join(ROOT, "third_party"))

from arm_p7_sdk import AirbotClient, Controller, JointMoveOptions  # noqa: E402


def dump(client: AirbotClient, tag: str) -> None:
    st = client.get_service_state()
    print(f"--- {tag} ---")
    if st is None:
        print("service_state unavailable")
        return
    print("service_state", getattr(st, "service_state", None))
    print("fsm_state", getattr(st, "fsm_state", None))
    print("controller_state", getattr(st, "controller_state", None))
    print(st)


def main() -> int:
    host = os.environ.get("AIRBOT_HOST", "192.168.25.201")
    port = int(os.environ.get("AIRBOT_PORT", "50071"))
    client = AirbotClient(
        backend="grpc", host=host, port=port, client_name="rdk-nudge-probe"
    )
    try:
        dump(client, "before")
        print("estop_clear", client.set_arm_emergency_stop(False))
        time.sleep(0.5)
        dump(client, "after_estop_clear")

        ok = client.acquire_control(preempt=True)
        print("acquire_control", ok)
        if not ok:
            return 2
        dump(client, "after_acquire")

        print("switch idle", client.switch_controller(Controller.idle, timeout_ms=5000))
        time.sleep(0.6)
        dump(client, "after_idle")

        print(
            "switch servo",
            client.switch_controller(Controller.servo_control, timeout_ms=5000),
        )
        time.sleep(0.3)
        dump(client, "after_servo")

        js = client.get_arm_joint_state()
        q = [float(x) for x in js.angles[:7]]
        print("q_before", [round(x, 4) for x in q])

        spd = 0.08  # rad/s — very slow
        client.set_arm_speed([spd] * 7)
        q2 = list(q)
        q2[5] = q[5] + math.radians(3.0)  # wrist +3 deg
        opts = JointMoveOptions(eff=[5, 5, 4, 4, 2, 2, 1.5], blocking=True)
        print("move +3deg J6", client.move_joint(q2, opts, timeout_ms=15000))
        time.sleep(0.5)
        print("move back", client.move_joint(q, opts, timeout_ms=15000))
        js2 = client.get_arm_joint_state()
        print("q_after", [round(float(x), 4) for x in js2.angles[:7]])
        print("OK nudge")
        return 0
    except Exception:
        traceback.print_exc()
        return 4
    finally:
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
