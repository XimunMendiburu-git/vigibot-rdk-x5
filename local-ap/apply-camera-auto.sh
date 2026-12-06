#!/usr/bin/env bash
# Install auto camera detect + mono quality profile on RDK X5.
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"

for f in \
  vigi-detect-camera.sh \
  vigi-boot-video.sh \
  vigi-encode-rdk.sh \
  vigi_camera.h \
  vigi-encode-x264.cpp \
  encode.conf
do
  src=""
  for cand in "/tmp/$f" "$ROOT/vigiclient/$f" "$ROOT/systemd/vigiclient.service.d/$f"; do
    if [[ -f "$cand" ]]; then src="$cand"; break; fi
  done
  if [[ -z "$src" ]]; then
    echo "missing $f" >&2
    exit 1
  fi
  sed -i 's/\r$//' "$src"
  case "$f" in
    encode.conf)
      mkdir -p /etc/systemd/system/vigiclient.service.d
      cp "$src" /etc/systemd/system/vigiclient.service.d/encode.conf
      ;;
    vigi_camera.h|vigi-encode-x264.cpp)
      cp "$src" "/usr/local/vigiclient/$f"
      ;;
    *)
      cp "$src" "/usr/local/vigiclient/$f"
      chmod +x "/usr/local/vigiclient/$f"
      ;;
  esac
done

# Rebuild x264 encoder against updated vigi_camera.h
INC="${VIGI_SPDEV_INC:-/home/sunrise/x5-hobot-spdev/src/clang}"
if [[ ! -d "$INC" ]]; then
  INC=/usr/include
fi
echo "==> rebuild vigi-encode-x264 (INC=$INC)"
g++ -O2 -std=c++17 /usr/local/vigiclient/vigi-encode-x264.cpp \
  -o /usr/local/vigiclient/vigi-encode-x264 \
  -I"$INC" -I/usr/local/vigiclient \
  -lx264 -lspcdev -lpthread
chmod +x /usr/local/vigiclient/vigi-encode-x264

systemctl daemon-reload
systemctl restart vigiclient
sleep 8

echo '=== detect ==='
/usr/local/vigiclient/vigi-detect-camera.sh || true
echo '=== env ==='
cat /run/vigi-camera.env 2>/dev/null || true
echo '=== procs ==='
pgrep -af 'vigi-encode|vigi-boot|mipi_cam|stereonet' || true
echo '=== sockets ==='
ss -tnp | grep -E '8043|8050' || true
echo '=== log ==='
journalctl -u vigiclient --since '30 sec ago' --no-pager | \
  grep -E 'vigi-detect|vigi-boot|vigi-encode|camera ready|kind=|sp_open' | tail -40
echo DONE
