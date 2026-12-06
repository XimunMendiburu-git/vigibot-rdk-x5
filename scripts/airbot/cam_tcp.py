"""Camera (Gemini) ↔ gripper TCP extrinsics for eye-in-hand servo.

Camera optical frame (OpenCV / Orbbec color):
  +X right, +Y down, +Z forward (into the scene).

AIRBOT P7 Cartesian TCP (SDK ``move_end_pose``):
  +X ≈ gripper approach / "forward" of the pinch (into the scene at a
  typical observation pose), +Y lateral, +Z up in the tool frame.

Mount assumption for preset ``gemini_wrist_v1`` (default):
  Gemini fixed on the wrist, looking along the gripper approach.
  R_tcp_cam maps optical axes → TCP axes (NOT identity):

      cam +Z (optical forward) → TCP +X (approach)
      cam +X (image right)     → TCP +Y
      cam +Y (image down)      → TCP −Z

  Then d_base = R_base_tcp(quat live) @ d_tcp so "bottle in front of the
  camera" advances along the **gripper**, not world/TCP up.

  A pure identity R_tcp_cam is WRONG here: with identity quat it sends
  +camZ → +baseZ (vertical) — exactly the "object in front → arm dives /
  goes up" failure mode.

Legacy ``base_fixed`` applied the same permutation straight into *base*
axes and broke under wrist rotation.
"""

from __future__ import annotations

import os
from dataclasses import dataclass
from typing import List, Sequence, Tuple

from .kinematics import normalize_quaternion


def _env_float(name: str, default: float) -> float:
    try:
        return float(os.environ.get(name, default))
    except ValueError:
        return default


def _env_int(name: str, default: int) -> int:
    try:
        return int(float(os.environ.get(name, default)))
    except ValueError:
        return default


def quat_to_rotation_matrix(
    orientation: Sequence[float],
) -> List[List[float]]:
    """Unit quaternion (qx,qy,qz,qw) → 3×3 row-major R_base_tcp."""
    qx, qy, qz, qw = normalize_quaternion(
        (
            float(orientation[0]),
            float(orientation[1]),
            float(orientation[2]),
            float(orientation[3]),
        )
    )
    xx, yy, zz = qx * qx, qy * qy, qz * qz
    xy, xz, yz = qx * qy, qx * qz, qy * qz
    wx, wy, wz = qw * qx, qw * qy, qw * qz
    return [
        [1.0 - 2.0 * (yy + zz), 2.0 * (xy - wz), 2.0 * (xz + wy)],
        [2.0 * (xy + wz), 1.0 - 2.0 * (xx + zz), 2.0 * (yz - wx)],
        [2.0 * (xz - wy), 2.0 * (yz + wx), 1.0 - 2.0 * (xx + yy)],
    ]


def _mat_vec(m: Sequence[Sequence[float]], v: Sequence[float]) -> List[float]:
    return [
        m[0][0] * v[0] + m[0][1] * v[1] + m[0][2] * v[2],
        m[1][0] * v[0] + m[1][1] * v[1] + m[1][2] * v[2],
        m[2][0] * v[0] + m[2][1] * v[1] + m[2][2] * v[2],
    ]


def _parse_r_tcp_cam() -> List[List[float]]:
    """Optional AIRBOT_R_TCP_CAM=9 comma-separated row-major floats."""
    raw = os.environ.get("AIRBOT_R_TCP_CAM", "").strip()
    if not raw:
        return [
            [1.0, 0.0, 0.0],
            [0.0, 1.0, 0.0],
            [0.0, 0.0, 1.0],
        ]
    parts = [p.strip() for p in raw.replace(";", ",").split(",") if p.strip()]
    if len(parts) != 9:
        raise ValueError(
            f"AIRBOT_R_TCP_CAM needs 9 floats, got {len(parts)}: {raw!r}"
        )
    vals = [float(p) for p in parts]
    return [vals[0:3], vals[3:6], vals[6:9]]


@dataclass
class CamTcpExtrinsic:
    """Map a camera-frame delta (m) into a base-frame TCP jog (m)."""

    mode: str
    sx: float
    sy: float
    sz: float
    # Legacy base_fixed axis indices (cam axis → base axis index).
    map_x: int
    map_y: int
    map_z: int
    r_tcp_cam: List[List[float]]

    @classmethod
    def from_env(cls) -> "CamTcpExtrinsic":
        mode = os.environ.get("AIRBOT_CAM_MODE", "tcp").strip().lower()
        # Preset name alias.
        preset = os.environ.get("AIRBOT_CAM_PRESET", "gemini_wrist_v1").strip().lower()
        if mode in ("gemini_wrist_v1", "wrist", "tcp_aligned"):
            mode = "tcp"
            preset = "gemini_wrist_v1"
        if mode in ("legacy", "old", "base"):
            mode = "base_fixed"

        # Default R: cam(Z,X,Y) → tcp(X,Y,−Z). Override with AIRBOT_R_TCP_CAM.
        default_r = [
            [0.0, 0.0, 1.0],
            [1.0, 0.0, 0.0],
            [0.0, -1.0, 0.0],
        ]
        # Default SX=-1: wrist mount sends +optical-X the wrong way into TCP Y
        # with SX=+1, causing image-u positive feedback (arm drifts sideways).
        # Fix lateral polarity here — do NOT invert whole R_tcp_cam.
        if preset == "gemini_wrist_v1" and mode == "tcp":
            raw = os.environ.get("AIRBOT_R_TCP_CAM", "").strip()
            r = _parse_r_tcp_cam() if raw else [row[:] for row in default_r]
            sx = _env_float("AIRBOT_CAM_SX", -1.0)
            sy = _env_float("AIRBOT_CAM_SY", 1.0)
            sz = _env_float("AIRBOT_CAM_SZ", 1.0)
        elif mode == "base_fixed":
            # Same permutation but applied in base (legacy).
            r = [row[:] for row in default_r]
            sx = _env_float("AIRBOT_CAM_SX", -1.0)
            # Legacy baked the Y sign into AIRBOT_CAM_SY default.
            sy = _env_float("AIRBOT_CAM_SY", -1.0)
            sz = _env_float("AIRBOT_CAM_SZ", 1.0)
        else:
            raw = os.environ.get("AIRBOT_R_TCP_CAM", "").strip()
            r = _parse_r_tcp_cam() if raw else [row[:] for row in default_r]
            sx = _env_float("AIRBOT_CAM_SX", -1.0)
            sy = _env_float("AIRBOT_CAM_SY", 1.0)
            sz = _env_float("AIRBOT_CAM_SZ", 1.0)

        return cls(
            mode=mode,
            sx=sx,
            sy=sy,
            sz=sz,
            map_x=_env_int("AIRBOT_CAM_MAP_X", 1),
            map_y=_env_int("AIRBOT_CAM_MAP_Y", 2),
            map_z=_env_int("AIRBOT_CAM_MAP_Z", 0),
            r_tcp_cam=r,
        )

    def describe(self) -> str:
        r = self.r_tcp_cam
        return (
            f"mode={self.mode} S=({self.sx:.2f},{self.sy:.2f},{self.sz:.2f}) "
            f"R_tcp_cam=[{r[0][0]:.1f},{r[0][1]:.1f},{r[0][2]:.1f}; "
            f"{r[1][0]:.1f},{r[1][1]:.1f},{r[1][2]:.1f}; "
            f"{r[2][0]:.1f},{r[2][1]:.1f},{r[2][2]:.1f}] "
            f"legacy_map=({self.map_x},{self.map_y},{self.map_z})"
        )

    def scale_cam(self, d_cam: Sequence[float]) -> List[float]:
        return [
            float(d_cam[0]) * self.sx,
            float(d_cam[1]) * self.sy,
            float(d_cam[2]) * self.sz,
        ]

    def cam_to_tcp(self, d_cam: Sequence[float]) -> List[float]:
        return _mat_vec(self.r_tcp_cam, self.scale_cam(d_cam))

    def cam_to_base(
        self,
        d_cam: Sequence[float],
        tcp_orientation: Sequence[float] | None = None,
    ) -> List[float]:
        """Camera-frame delta (m) → base-frame jog (m)."""
        if self.mode == "base_fixed":
            s = self.scale_cam(d_cam)
            out = [0.0, 0.0, 0.0]
            out[self.map_x] += s[0]
            out[self.map_y] += s[1]
            out[self.map_z] += s[2]
            return out

        d_tcp = self.cam_to_tcp(d_cam)
        if tcp_orientation is None:
            # Without orientation, assume TCP ≈ base (home-ish). Prefer passing quat.
            return d_tcp
        r_base_tcp = quat_to_rotation_matrix(tcp_orientation)
        return _mat_vec(r_base_tcp, d_tcp)


def cam_axis_unit(axis: str) -> List[float]:
    a = axis.strip().lower()
    if a in ("x", "cam_x", "+x"):
        return [1.0, 0.0, 0.0]
    if a in ("-x",):
        return [-1.0, 0.0, 0.0]
    if a in ("y", "cam_y", "+y"):
        return [0.0, 1.0, 0.0]
    if a in ("-y",):
        return [0.0, -1.0, 0.0]
    if a in ("z", "cam_z", "+z"):
        return [0.0, 0.0, 1.0]
    if a in ("-z",):
        return [0.0, 0.0, -1.0]
    raise ValueError("cam axis must be x|y|z (optionally prefixed with -)")
