# Mouth-open → YOLO → Orbbec Gemini 335 distance

## Hardware

- **Orbbec Gemini 335** on USB3 (`lsusb` → `2bc5:0800`)
- Face Landmarks stays on **MIPI CSI** (Gemini does not steal CSI)

## Install (once)

```bash
bash ~/install_orbbec_gemini_rdk.sh
# log: /tmp/install_orbbec_gemini.log
source ~/ros2_ws/install/setup.bash
ros2 launch orbbec_camera gemini_330_series.launch.py
```

## Runtime flow

1. Face Landmarks + mouth overlay (`:8000` / `:8011`)
2. Mouth open ≥3s → YOLO on Face Landmarks `/image`
3. Cup found → `start_gemini_cup_pipeline.sh` (Orbbec color+depth)
4. Each frame: YOLO on `/camera/color/image_raw` + depth ROI on `/camera/depth/image_raw` → **XX cm**

## Topics

| Role | Topic |
|------|--------|
| Color (YOLO) | `/camera/color/image_raw` |
| Depth (mm) | `/camera/depth/image_raw` |
| Intrinsics | `/camera/color/camera_info` |
| Distance | `/cup_distance_m`, overlay + MJPEG `:8012` |

## Scripts

| File | Role |
|------|------|
| `install_orbbec_gemini_rdk.sh` | Clone/build OrbbecSDK_ROS2 v2 |
| `start_gemini_cup_pipeline.sh` | Launch Gemini 330 series |
| `cup_stereo_distance.py` | YOLO + depth fusion |
| `start_cup_seek.sh` | Defaults for Gemini topics |

Legacy MIPI stereonet: `CUP_STEREO_SCRIPT=~/start_stereo_cup_pipeline.sh`
