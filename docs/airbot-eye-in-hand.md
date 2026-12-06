# AIRBOT P7 eye-in-hand + Vigibot

## Flow (legacy cup / YOLO)

1. Mouth open ≥3s → YOLO bottle/cup seek  
2. Stereo depth lock → phase `approach`  
3. Eye-in-hand P-servo until \(Z \approx 0.20\) m and centered  
4. Grasp sequence (open → push → close → lift → `accueil`)  
5. Idle / resume Face  

## Flow (`AUTO_MODE=mouth_tube` — primary autonomous)

Simple tube-to-mouth pipeline (no YOLO). Script: `scripts/mouth_approach_ptp.py`.

1. **SEEK_MOUTH** — Face landmarks mouth center (kps 84/90/87/93/98/102) + Gemini depth ROI  
2. **APPROACH** — eye-in-hand P-servo until camera \(Z \approx 0.20\) m  
3. **PTP_INSERT** — Cartesian PTP **+0.18 m** along camera-Z mapped to base  
4. **DONE** — hold; software ESTOP via `/tmp/airbot_estop.flag`

Status HTTP: `:8013` (`/status`, `/overlay.js`). Cup YOLO code remains but is **not started** by `_start_mouth_tube_approach.sh`.

### Camera geometry assumption (cam ↔ pince)

Gemini optical frame: **+X right, +Y down, +Z forward**.

AIRBOT Cartesian TCP (SDK): **+X** ≈ approche pince, **+Y** latéral, **+Z** haut outil.

| Mode | Env | Behaviour |
|------|-----|-----------|
| **`tcp`** (default, preset `gemini_wrist_v1`) | `AIRBOT_CAM_MODE=tcp` | `d_cam → R_tcp_cam → d_tcp → R_base_tcp(quat live) → d_base`. |
| **`base_fixed`** (legacy) | `AIRBOT_CAM_MODE=base_fixed` | Same permutation stuck in *base* — breaks when the wrist rotates. |

Default `R_tcp_cam` (row-major):

```
cam +Z → TCP +X   (optical forward = gripper approach)
cam +X → TCP +Y   (image right)
cam +Y → TCP −Z   (image down)
matrix:  0 0 1 / 1 0 0 / 0 -1 0
```

Do **not** use identity `R_tcp_cam`: with identity quat, +camZ would become +baseZ (vertical).

Optional fine-tune: `AIRBOT_CAM_SX/SY/SZ`, `AIRBOT_R_TCP_CAM=9 floats`.

**Lateral polarity (image u):** default `AIRBOT_CAM_SX=-1`. With `SX=+1` the eye-in-hand P-law (`cam_dx ∝ err_u`) diverges sideways (bottle left → arm keeps going further off). Prefer flipping **SX only**; do not invert whole `R_tcp_cam`.

**Calib Manual UI (:8014):** `±camX / ±camY / ±camZ` → `/api/jog_cam`. Expect: **+camZ** toward the scene the camera sees (along approach), **not** straight world-up. Retest: bottle **left** of image center → arm jog should bring it toward center (not further left). `+camX` button should move the camera toward image-right. Flip `AIRBOT_CAM_S*` if a sign is inverted.

### Ops on RDK

```bash
bash /home/sunrise/_start_mouth_tube_approach.sh
curl -s http://127.0.0.1:8013/status
bash /home/sunrise/_verify_mouth_tube.sh
touch /tmp/airbot_estop.flag          # soft stop
bash /home/sunrise/_stop_mouth_tube_approach.sh
```

| Env | Default | Meaning |
|-----|---------|---------|
| `MOUTH_APPROACH_Z_M` | `0.20` | Approach standoff before PTP |
| `MOUTH_APPROACH_PTP_M` | `0.18` | PTP advance toward mouth |
| `MOUTH_APPROACH_HTTP_PORT` | `8013` | Status / overlay |
| `AUTO_MODE` | `mouth_tube` | Set by start script |

## RDK ↔ arm

| Env | Default | Meaning |
|-----|---------|---------|
| `AIRBOT_HOST` | `192.168.25.201` | P7 gRPC |
| `AIRBOT_PORT` | `50071` | |
| `AIRBOT_DRY_RUN` | `0` / auto | No motion if set |
| `AIRBOT_ENABLE` | `1` | Hook arm from `cup_stereo_distance` / mouth approach |
| `AIRBOT_GRASP_Z_M` | `0.20` | Target standoff |
| `AIRBOT_CAM_MODE` | `tcp` | `tcp` (eye-in-hand) or `base_fixed` (legacy) |
| `AIRBOT_CAM_PRESET` | `gemini_wrist_v1` | Identity cam↔TCP mount |
| `AIRBOT_CAM_S*` | `-1,1,1` (`tcp`) | Per-axis sign/scale; **SX=-1** fixes u→lateral |
| `AIRBOT_R_TCP_CAM` | identity | Optional 9 floats row-major |
| `AIRBOT_CAM_MAP_*` | X→1 Y→2 Z→0 | Only for `base_fixed` legacy |
| `AIRBOT_ESTOP_FLAG` | `/tmp/airbot_estop.flag` | Software E-stop |

## Install on board

```bash
# from repo root on PC, then on RDK:
bash scripts/install_airbot_sdk_rdk.sh
AIRBOT_DRY_RUN=1 python3 scripts/test_airbot_readonly.py
```

## Vigibot teleop (:8015)

```bash
AIRBOT_DRY_RUN=1 bash scripts/start_airbot_teleop.sh
curl -s http://127.0.0.1:8015/status
curl -s -X POST http://127.0.0.1:8015/api/mode -d '{"mode":"manual"}' -H 'Content-Type: application/json'
curl -s -X POST http://127.0.0.1:8015/api/pose_delta -d '{"dx":0.01,"dy":0,"dz":0}' -H 'Content-Type: application/json'
curl -s -X POST http://127.0.0.1:8015/api/auto_mode -d '{"enable":true}' -H 'Content-Type: application/json'
```

`POST /api/auto_mode` touches `/tmp/mouth_open_alert.flag` so the existing cup pipeline starts without a real mouth hold.
