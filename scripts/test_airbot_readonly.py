#!/usr/bin/env python3
"""Read-only smoke test for AIRBOT P7 from RDK (or DRY_RUN)."""

from __future__ import annotations

import json
import os
import sys

_SCRIPTS = os.path.dirname(os.path.abspath(__file__))
if _SCRIPTS not in sys.path:
    sys.path.insert(0, _SCRIPTS)


def main() -> int:
    from airbot.driver import AirbotArm

    dry = os.environ.get("AIRBOT_DRY_RUN", "").strip()
    print(f"AIRBOT_HOST={os.environ.get('AIRBOT_HOST', '192.168.25.201')}")
    print(f"AIRBOT_PORT={os.environ.get('AIRBOT_PORT', '50071')}")
    print(f"AIRBOT_DRY_RUN={dry or '(auto)'}")
    arm = AirbotArm()
    try:
        st = arm.connect(timeout_s=3.0)
    except Exception as exc:
        print(f"CONNECT_FAIL: {exc}")
        print("Hint: export AIRBOT_DRY_RUN=1 for offline bring-up")
        return 2
    print("STATE:", json.dumps(arm.to_dict(), indent=2))
    if st.armed:
        print("ERROR: connect must remain disarmed")
        return 3
    print("OK read-only")
    arm.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
