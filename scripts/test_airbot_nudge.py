#!/usr/bin/env python3
"""Live comms check + tiny slow TCP nudge (requires AIRBOT_ALLOW_MOTION=1)."""

from __future__ import annotations

import json
import os
import sys
import time

_SCRIPTS = os.path.dirname(os.path.abspath(__file__))
if _SCRIPTS not in sys.path:
    sys.path.insert(0, _SCRIPTS)


def main() -> int:
    allow = os.environ.get("AIRBOT_ALLOW_MOTION", "").strip().lower() in (
        "1",
        "true",
        "yes",
    )
    # Force live path unless user explicitly asks for dry-run.
    os.environ.setdefault("AIRBOT_DRY_RUN", "0")
    os.environ.setdefault("AIRBOT_HOST", "192.168.25.201")
    os.environ.setdefault("AIRBOT_PORT", "50071")

    from airbot.driver import AirbotArm
    from airbot.safety import SafetyLimits

    # Extra-soft: ~0.12 rad/s joints, 8 mm max cartesian step.
    limits = SafetyLimits(
        max_vel=[0.12, 0.12, 0.12, 0.15, 0.18, 0.18, 0.20],
        cart_max_step_m=0.008,
    )
    dz = float(os.environ.get("AIRBOT_NUDGE_DZ_M", "0.015"))  # +15 mm up
    hold_s = float(os.environ.get("AIRBOT_NUDGE_HOLD_S", "1.0"))

    print(f"AIRBOT_HOST={os.environ.get('AIRBOT_HOST')}")
    print(f"AIRBOT_PORT={os.environ.get('AIRBOT_PORT')}")
    print(f"AIRBOT_DRY_RUN={os.environ.get('AIRBOT_DRY_RUN')}")
    print(f"ALLOW_MOTION={allow} nudge_dz={dz:.3f}m")

    arm = AirbotArm(dry_run=False, limits=limits)
    try:
        st = arm.connect(timeout_s=5.0)
    except Exception as exc:
        print(f"CONNECT_FAIL: {exc}")
        return 2

    print("STATE:", json.dumps(arm.to_dict(), indent=2))
    if st.dry_run or not st.connected:
        print("FAIL: expected live connection")
        arm.close()
        return 3
    print("OK communication (read-only)")

    if not allow:
        print("Skipping motion — set AIRBOT_ALLOW_MOTION=1 for the nudge")
        arm.close()
        return 0

    try:
        arm.arm()
        before = arm.read_state().tcp
        print(f"armed tcp_before={before}")
        ok = arm.jog_tcp([0.0, 0.0, dz], blocking=True)
        print(f"jog_up ok={ok}")
        time.sleep(hold_s)
        mid = arm.read_state().tcp
        print(f"tcp_mid={mid}")
        ok2 = arm.jog_tcp([0.0, 0.0, -dz], blocking=True)
        print(f"jog_back ok={ok2}")
        time.sleep(0.3)
        after = arm.read_state().tcp
        print(f"tcp_after={after}")
    except Exception as exc:
        print(f"MOTION_FAIL: {exc}")
        try:
            arm.estop()
        except Exception:
            pass
        try:
            arm.disarm()
        except Exception:
            pass
        arm.close()
        return 4
    finally:
        try:
            arm.disarm()
        except Exception as exc:
            print(f"disarm: {exc}")
        arm.close()

    print("OK nudge motion")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
