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

### Camera geometry assumption

Gemini USB color+depth is treated as **eye-in-hand** (or fixed with the same axis map). Default map: cam \((X,Y,Z)\) → base \((Y,Z,X)\) via `AIRBOT_CAM_MAP_*`. If the camera is fixed off-arm, retune `AIRBOT_CAM_S*` / map; axial approach still uses depth-to-mouth along camera Z then PTP along that base axis.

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
| `AIRBOT_CAM_MAP_*` | X→1 Y→2 Z→0 | Camera→base axis map |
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
