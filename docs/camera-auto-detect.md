# Auto camera detect (mono IMX219 vs stereo SC230AI)

## Goal

On RDK X5, pick the right MIPI open mode and encode quality profile at boot:

| Camera | Detect | Source 0 stack | Encode profile |
|--------|--------|----------------|----------------|
| Normal (IMX219) | i2c `0x10` / sysfs `imx219` | `vigi-encode-rdk.sh` → `vigi-encode-x264` | **1280×720 @ 20 fps, ~2.5 Mbps, preset `faster`** |
| Stereo (2× SC230AI) | i2c `0x30` / sysfs `sc230*` | same source-0 one-eye path (1080p→640) | 640×480 @ 15 fps, ~1.5 Mbps (720p VPS flaky) |

Stereonet disparity remains Vigibot **SOURCE 3** (`vigi-encode-stereo.sh`), unchanged.

## Files

| Path | Role |
|------|------|
| `vigiclient/vigi-detect-camera.sh` | Probe MIPI, write `/run/vigi-camera.env` |
| `vigiclient/vigi-boot-video.sh` | Detect + start matching source-0 encoder |
| `vigiclient/vigi-encode-rdk.sh` | Cap resolution by `VIGI_CAM_KIND` |
| `vigiclient/vigi_camera.h` | Prefer mono or stereo open tries |
| `vigiclient/vigi-encode-x264.cpp` | Higher quality when `VIGI_CAM_KIND=mono` |
| `systemd/.../encode.conf` | `ExecStartPre` detect + `ExecStartPost` boot video |
| `local-ap/apply-camera-auto.sh` | Install + rebuild on board |

## Override

```bash
# Force mono high quality
export VIGI_CAM_KIND=mono
export VIGI_MONO_ENCODE_W=1280 VIGI_MONO_ENCODE_H=720
export VIGI_MONO_ENCODE_FPS=20 VIGI_MONO_ENCODE_BR=2500000

# Force stereo eye
export VIGI_CAM_KIND=stereo VIGI_CAM_INDEX=-1
```

## Deploy

```bash
scp vigiclient/vigi-detect-camera.sh vigiclient/vigi-boot-video.sh \
    vigiclient/vigi-encode-rdk.sh vigiclient/vigi_camera.h \
    vigiclient/vigi-encode-x264.cpp \
    systemd/vigiclient.service.d/encode.conf \
    local-ap/apply-camera-auto.sh \
    sunrise@<RDK>:/tmp/
ssh sunrise@<RDK> 'tr -d "\r" < /tmp/apply-camera-auto.sh | sudo bash'
```
