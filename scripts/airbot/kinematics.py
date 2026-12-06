"""Minimal P7 FK + quaternion helpers (eye-in-hand / teleop)."""

from __future__ import annotations

import math
from typing import List, Tuple

NUM_JOINTS = 7

BASE_HEIGHT = 0.145
SHOULDER_OFFSET = 0.120
UPPER_ARM = 0.280
FOREARM = 0.275
WRIST_1 = 0.085
WRIST_2 = 0.075
TOOL_LEN = 0.110

JOINT_HARD_LOWER = [-2.9669, -2.5831, -2.9669, -2.4435, -2.9669, -0.78539, -1.5708]
JOINT_HARD_UPPER = [2.9669, 0.83775, 2.9669, 0.17452, 2.9669, 0.78539, 1.2217]
JOINT_RATED_TORQUE = [70.0, 70.0, 40.0, 40.0, 12.0, 12.0, 12.0]


def _rot_z(a: float) -> List[List[float]]:
    c, s = math.cos(a), math.sin(a)
    return [[c, -s, 0.0], [s, c, 0.0], [0.0, 0.0, 1.0]]


def _rot_y(a: float) -> List[List[float]]:
    c, s = math.cos(a), math.sin(a)
    return [[c, 0.0, s], [0.0, 1.0, 0.0], [-s, 0.0, c]]


def _mat_mul(a: List[List[float]], b: List[List[float]]) -> List[List[float]]:
    return [
        [sum(a[i][k] * b[k][j] for k in range(3)) for j in range(3)]
        for i in range(3)
    ]


def _mat_vec(m: List[List[float]], v: Tuple[float, float, float]) -> Tuple[float, float, float]:
    return (
        m[0][0] * v[0] + m[0][1] * v[1] + m[0][2] * v[2],
        m[1][0] * v[0] + m[1][1] * v[1] + m[1][2] * v[2],
        m[2][0] * v[0] + m[2][1] * v[1] + m[2][2] * v[2],
    )


def _add(a: Tuple[float, float, float], b: Tuple[float, float, float]) -> Tuple[float, float, float]:
    return (a[0] + b[0], a[1] + b[1], a[2] + b[2])


def forward_kinematics(q: List[float]) -> Tuple[List[List[float]], List[float]]:
    q1, q2, q3, q4, q5, q6, q7 = q[:NUM_JOINTS]
    p0 = (0.0, 0.0, 0.0)
    r = _rot_z(q1)
    p1 = (0.0, 0.0, BASE_HEIGHT)
    r = _mat_mul(r, _rot_y(-q2))
    p2 = _add(p1, _mat_vec(r, (0.0, 0.0, SHOULDER_OFFSET)))
    r = _mat_mul(r, _rot_z(q3))
    p3 = _add(p2, _mat_vec(r, (0.0, 0.0, UPPER_ARM)))
    r = _mat_mul(r, _rot_y(-q4))
    p4 = _add(p3, _mat_vec(r, (0.0, 0.0, FOREARM)))
    r = _mat_mul(r, _rot_z(q5))
    p5 = _add(p4, _mat_vec(r, (0.0, 0.0, WRIST_1)))
    r = _mat_mul(r, _rot_y(q6))
    p6 = _add(p5, _mat_vec(r, (0.0, 0.0, WRIST_2)))
    r = _mat_mul(r, _rot_z(q7))
    p7 = _add(p6, _mat_vec(r, (0.0, 0.0, TOOL_LEN)))
    points = [
        [round(p[0], 4), round(p[1], 4), round(p[2], 4)]
        for p in (p0, p1, p2, p3, p4, p5, p6, p7)
    ]
    return points, points[-1]


def wrap_angle(angle: float) -> float:
    return (angle + math.pi) % (2.0 * math.pi) - math.pi


def normalize_quaternion(
    orientation: Tuple[float, float, float, float],
) -> Tuple[float, float, float, float]:
    qx, qy, qz, qw = orientation
    norm = math.sqrt(qx * qx + qy * qy + qz * qz + qw * qw)
    if norm <= 1e-12:
        return (0.0, 0.0, 0.0, 1.0)
    return (qx / norm, qy / norm, qz / norm, qw / norm)


def quaternion_to_euler(
    orientation: Tuple[float, float, float, float],
) -> Tuple[float, float, float]:
    qx, qy, qz, qw = normalize_quaternion(orientation)
    sinr_cosp = 2.0 * (qw * qx + qy * qz)
    cosr_cosp = 1.0 - 2.0 * (qx * qx + qy * qy)
    roll = math.atan2(sinr_cosp, cosr_cosp)
    sinp = 2.0 * (qw * qy - qz * qx)
    pitch = math.copysign(math.pi / 2.0, sinp) if abs(sinp) >= 1.0 else math.asin(sinp)
    siny_cosp = 2.0 * (qw * qz + qx * qy)
    cosy_cosp = 1.0 - 2.0 * (qy * qy + qz * qz)
    yaw = math.atan2(siny_cosp, cosy_cosp)
    return (wrap_angle(roll), wrap_angle(pitch), wrap_angle(yaw))


def euler_to_quaternion(
    roll: float, pitch: float, yaw: float
) -> Tuple[float, float, float, float]:
    cr = math.cos(roll * 0.5)
    sr = math.sin(roll * 0.5)
    cp = math.cos(pitch * 0.5)
    sp = math.sin(pitch * 0.5)
    cy = math.cos(yaw * 0.5)
    sy = math.sin(yaw * 0.5)
    qx = sr * cp * cy - cr * sp * sy
    qy = cr * sp * cy + sr * cp * sy
    qz = cr * cp * sy - sr * sp * cy
    qw = cr * cp * cy + sr * sp * sy
    return normalize_quaternion((qx, qy, qz, qw))
