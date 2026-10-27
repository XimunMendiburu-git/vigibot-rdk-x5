# Video Source 3 — Stereo disparity

## 1. Objective

Fourth Vigibot camera source: the official **hobot_stereonet (DStereo)**
visual (`/StereoNetNode/stereonet_visual`), encoded to H.264 like
the other sources. Same CSI exclusivity and TAP copy as sources 0–2.

## 2. Vigibot Integration

```json
"CMDDIFFUSION": [
  [ "/usr/local/vigiclient/vigi-encode-rdk.sh ", "WIDTH ", "HEIGHT ", "FPS ", "BITRATE" ],
  [ "/usr/local/vigiclient/vigi-encode-yolo.sh ", "WIDTH ", "HEIGHT ", "FPS ", "BITRATE" ],
  [ "/usr/local/vigiclient/vigi-encode-pose.sh ", "WIDTH ", "HEIGHT ", "FPS ", "BITRATE" ],
  [ "/usr/local/vigiclient/vigi-encode-stereo.sh ", "WIDTH ", "HEIGHT ", "FPS ", "BITRATE" ]
]
```

| Index | Script | Usage |
|-------|--------|--------|
| 3 | `vigi-encode-stereo.sh` | Stereo disparity (`SOURCE: 3`) |

Add a camera in the Vigibot Hardware list:

```json
{
  "TYPE": "",
  "SOURCE": 3,
  "WIDTH": 640,
  "HEIGHT": 480,
  "FPS": 15,
  "BITRATE": 1500000
}
```

`SOURCE: 3` must match the fourth `CMDDIFFUSION` entry. Cloud config is
required; board-side `sys.json` alone is not enough.

## 3. Pipeline

`mipi_cam` dual 1280×640 → `stereonet_model_node` (DStereo BPU) → ROS visual
topic → `vigi-encode-stereo` (C++ libx264) → `:8043` + TAP `:8050`.

## 4. Build

```bash
scp vigiclient/vigi-encode-stereo.cpp vigiclient/vigi-encode-stereo.sh \
    vigiclient/vigi_camera.h vigiclient/vigi_tap.h sunrise@<IP>:/tmp/
# on the board:
bash /tmp/rebuild-stereo-cpp-on-board.sh
```
