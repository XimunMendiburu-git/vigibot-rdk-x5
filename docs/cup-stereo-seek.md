# Mouth-open → Stereo + YOLO cup distance

## Goal

After a **mouth-open alert** (Face Landmarks 106-pt, hold ≥3s):

1. Launch **stereo** (`mipi_cam` dual + `hobot_stereonet`)
2. Run **YOLOv5** (COCO) on the left eye image and find **cup**
3. Read **depth** at the cup bbox → relative 3D + distance to travel
4. Show distance on the existing Face Landmarks overlay (`DETECTED` / `UNDETECTED`)

## Architecture

```
Face Landmarks (:8000) ──► mouth_open_alert.py (:8011 /status + overlay.js)
                              │ /mouth_open_alert Bool
                              ▼
                     cup_stereo_distance.py
                              │ on rising edge
                              ▼
              start_stereo_cup_pipeline.sh
                 mipi dual + stereonet_model
                              │
         ┌────────────────────┼────────────────────┐
         ▼                    ▼                    ▼
 origin_left_image    stereonet_depth(mm)    camera_info
         │                    │
         └──── YOLO (BPU) ────┘
                    │
            Z from depth ROI
            X,Y from (u,v,Z,fx)
                    │
            /tmp/cup_seek_status.json
                    │ merged into /status
                    ▼
              Overlay: "Tasse N cm à parcourir"
```

## Depth math

Stereonet publishes `/StereoNetNode/stereonet_depth` as **uint16 millimetres**.
Internally (and for debug) depth follows:

\[
Z = \frac{f \cdot B}{d}
\]

| Symbol | Meaning | Source |
|--------|---------|--------|
| \(f\) | Focal length [px] | `CameraInfo.k[0]` or `CUP_STEREO_FX` |
| \(B\) | Baseline [m] | `CameraInfo` / `CUP_STEREO_BASELINE_M` |
| \(d\) | Disparity [px] | implied: \(d = f B / Z\) |
| \(Z\) | Depth [m] | `depth_mm / 1000` |

Relative position in the camera frame (X right, Y down, Z forward):

\[
X = (u - c_x) Z / f_x,\quad
Y = (v - c_y) Z / f_y
\]

**Distance to travel** shown on the overlay is the range \(\sqrt{X^2+Y^2+Z^2}\) (cm).

## Placeholder calibration

Until a real stereo calib is loaded via `camera_info`, defaults are:

| Env | Default | Notes |
|-----|---------|--------|
| `CUP_STEREO_FX` / `FY` | `450` | Placeholder px @ model input |
| `CUP_STEREO_CX` / `CY` | `320` / `176` | Placeholder (640×352-ish) |
| `CUP_STEREO_BASELINE_M` | `0.08` | ~8 cm SC230AI-class module |

Set these to your measured values, or leave stereonet `camera_fx`/`baseline` at `0` so the node uses MIPI `camera_info` when present. Depth **Z** from `/stereonet_depth` is still usable without perfect placeholders; X/Y scale with fx/cx.

## Topics / URLs

| Item | Value |
|------|--------|
| Mouth overlay UI | `http://BOARD:8000/TogetheROS/` |
| Mouth JSON | `http://BOARD:8011/status` |
| Mouth alert | `/mouth_open_alert` (`std_msgs/Bool`) |
| Cup distance | `/cup_distance_m` (`std_msgs/Float32`) |
| Cup state | `/cup_seek_state` |
| Cup XYZ JSON | `/cup_relative_xyz` |
| Depth | `/StereoNetNode/stereonet_depth` |
| Left image | `/StereoNetNode/origin_left_image` |
| YOLO model | `/opt/hobot/model/x5/basic/yolov5s_v7_640x640_nv12.bin` |

## Files

| Path | Role |
|------|------|
| `scripts/mouth_open_alert.py` | Mouth detector + overlay (+ cup distance merge) |
| `scripts/cup_stereo_distance.py` | Trigger, YOLO, depth fusion |
| `scripts/start_stereo_cup_pipeline.sh` | MIPI dual + stereonet |
| `scripts/start_cup_seek.sh` | Launch cup node |
| `scripts/deploy_cup_seek_remote.sh` | On-board restart helper |

## How to test

1. Face Landmarks stack running on the board (TROS web `:8000`).
2. Deploy scripts (from PC):

```bash
pscp -pw sunrise scripts/mouth_open_alert.py scripts/cup_stereo_distance.py \
  scripts/start_stereo_cup_pipeline.sh scripts/start_cup_seek.sh \
  scripts/start_mouth_open_alert.sh scripts/inject_mouth_overlay.sh \
  scripts/deploy_cup_seek_remote.sh sunrise@192.168.127.10:/home/sunrise/
plink -pw sunrise sunrise@192.168.127.10 "bash /home/sunrise/deploy_cup_seek_remote.sh"
```

3. Open `http://192.168.127.10:8000/TogetheROS/` — overlay shows `UNDETECTED` / `DETECTED`.
4. Hold mouth open ≥3s → alert; CSI switches to stereo; overlay shows seeking then **Tasse N cm à parcourir**.
5. Check:

```bash
curl -s http://127.0.0.1:8011/status | jq .
cat /tmp/cup_seek_status.json
ros2 topic echo /cup_distance_m --once
```

## CSI note

Dual stereo and Face Landmarks **cannot share CSI**. After the mouth alert, the cup pipeline stops face/mono encoders. Mouth HTTP stays up; alert is frozen while `/tmp/cup_seek_active.flag` exists so `DETECTED` remains on the overlay.

## Blockers / limits

- **MIPI sensors must be visible to the kernel.** On a board where
  `mipi_cam` logs `The detected sensors are N less than expected` and
  `/dev/video*` is missing, stereo cannot start. Check ribbon seating,
  sensor power, and that SC230AI (or SC132GS) is the fitted module; then
  point `CUP_MIPI_CALIB` at `SC230ai_dual_calibration.yaml` or
  `SC132gs_dual_calibration.yaml`.
- Until sensors work, `CUP_ALLOW_DEMO_FALLBACK=1` (default) publishes a
  **DEMO** distance after `CUP_STEREO_WAIT_S` so the overlay path can be
  validated (`CUP_FORCE_DEMO=1` skips waiting).
- Placeholder fx/B until board `camera_info` is verified — Z from stereonet depth is preferred.
- YOLO COCO **cup** only (class 41); bottles need `CUP_CLASS_NAMES=cup,bottle`.
- First seek pays stereo + BPU warmup (~5–15s).
- No Vigibot H.264 encode in this path (topics/status only); SOURCE 3 remains available separately.
