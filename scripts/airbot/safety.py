"""Débutant safety limits for RDK-side AIRBOT control."""

from __future__ import annotations

from dataclasses import dataclass, field
from typing import List

from .kinematics import JOINT_HARD_LOWER, JOINT_HARD_UPPER, JOINT_RATED_TORQUE, NUM_JOINTS


@dataclass
class SafetyLimits:
    """Ultra-soft defaults (P7-Airbot « debutant »)."""

    max_vel: List[float] = field(
        default_factory=lambda: [0.30, 0.30, 0.30, 0.35, 0.40, 0.40, 0.45]
    )
    max_torque: List[float] = field(
        default_factory=lambda: [8.0, 8.0, 6.0, 6.0, 3.0, 3.0, 2.5]
    )
    z_min_m: float = 0.08
    soft_margin_rad: float = 0.04
    cart_max_step_m: float = 0.012
    cart_max_rot_rad: float = 0.08
    gripper_effort: float = 3.0
    gripper_speed_mms: float = 40.0

    def effective_max_torque(self) -> List[float]:
        return [
            min(self.max_torque[i], JOINT_RATED_TORQUE[i] * 0.65)
            for i in range(NUM_JOINTS)
        ]

    def soft_lower(self) -> List[float]:
        return [JOINT_HARD_LOWER[i] + self.soft_margin_rad for i in range(NUM_JOINTS)]

    def soft_upper(self) -> List[float]:
        return [JOINT_HARD_UPPER[i] - self.soft_margin_rad for i in range(NUM_JOINTS)]
