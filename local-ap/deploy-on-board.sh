#!/usr/bin/env bash
# Run on the RDK as root after files were copied to /tmp.
set -euo pipefail

TARGET=/usr/local/vigiclient
INC_SP="${SPDEV_INC:-/home/sunrise/x5-hobot-spdev/src/clang}"

mkdir -p "${TARGET}/local-ap/static"
cp -a /tmp/local-ap/. "${TARGET}/local-ap/"
find "${TARGET}/local-ap" -type f -exec sed -i 's/\r$//' {} +
chmod +x "${TARGET}/local-ap/"*.sh "${TARGET}/local-ap/"*.py

cp /tmp/vigi_tap.h /tmp/vigi-encode-x264.cpp /tmp/vigi-encode-yolo.cpp \
   /tmp/vigi-encode-pose.cpp /tmp/rdk-gpio-helper.c "${TARGET}/"

cp /tmp/vigi-ap.service /tmp/vigi-portal.service /etc/systemd/system/
mkdir -p /etc/systemd/system/vigiclient.service.d
cp /tmp/encode.conf /etc/systemd/system/vigiclient.service.d/encode.conf

echo "==> rebuild gpio helper"
gcc -std=gnu11 -O2 -Wall -Wextra -Werror -Wno-error=format-truncation \
  -Wno-unused-function -pthread \
  -I/usr/local/include -L/usr/local/lib -Wl,-rpath,/usr/local/lib \
  "${TARGET}/rdk-gpio-helper.c" -o "${TARGET}/rdk-gpio-helper" -lwiringPi -lrt
chmod 0755 "${TARGET}/rdk-gpio-helper"

echo "==> rebuild x264 encoder (tap)"
g++ -O2 -std=c++17 "${TARGET}/vigi-encode-x264.cpp" \
  -o "${TARGET}/vigi-encode-x264" \
  -I"${INC_SP}" -I"${TARGET}" -lx264 -lspcdev -lpthread
chmod +x "${TARGET}/vigi-encode-x264"

if [[ -f "${TARGET}/yolov5_post_process.cpp" ]]; then
  echo "==> rebuild yolo encoder (tap)"
  g++ -O2 -std=c++17 "${TARGET}/vigi-encode-yolo.cpp" \
    "${TARGET}/yolov5_post_process.cpp" \
    -o "${TARGET}/vigi-encode-yolo" \
    -I"${INC_SP}" -I"${TARGET}" -lx264 -lspcdev -ldnn -lopencv_world -lpthread \
    && chmod +x "${TARGET}/vigi-encode-yolo" || echo "WARN yolo rebuild failed"
fi
if [[ -f "${TARGET}/pose_post_process.cpp" ]]; then
  echo "==> rebuild pose encoder (tap)"
  g++ -O2 -std=c++17 "${TARGET}/vigi-encode-pose.cpp" \
    "${TARGET}/pose_post_process.cpp" \
    -o "${TARGET}/vigi-encode-pose" \
    -I"${INC_SP}" -I"${TARGET}" -lx264 -lspcdev -ldnn -lopencv_world -lpthread \
    && chmod +x "${TARGET}/vigi-encode-pose" || echo "WARN pose rebuild failed"
fi

systemctl daemon-reload
systemctl enable vigi-ap.service vigi-portal.service
systemctl restart vigiclient
systemctl restart vigi-portal

echo "==> local-ap deployed"
ls -l "${TARGET}/local-ap" "${TARGET}/vigi-encode-x264" "${TARGET}/rdk-gpio-helper"
systemctl is-active vigiclient vigi-portal || true
ip -br link || true
lsusb | grep -i -E 'realtek|tp-link|2357' || true
