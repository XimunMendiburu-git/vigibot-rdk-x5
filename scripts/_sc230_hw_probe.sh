#!/bin/bash
set +e
echo "=== sc230 sensor dir ==="
ls -la /app/multimedia_samples/vp_sensors/sc230ai/
echo "=== sensor source host/i2c hints ==="
grep -nE 'host|i2c|0x30|1920|chip|mipi' /app/multimedia_samples/vp_sensors/sc230ai/* 2>/dev/null | head -60

echo "=== find open/test bins ==="
find /app/multimedia_samples /usr/hobot /home/sunrise/x5-hobot-spdev -type f \( -name 'open_cam*' -o -name '*sensor_test*' -o -name 'chip_base*' -o -name 'get_camera*' \) 2>/dev/null | head -40

echo "=== start_face_landmarks.sh ==="
sed -n '1,80p' /home/sunrise/start_face_landmarks.sh

echo "=== try chip_base_test if exists ==="
CB=$(find /app/multimedia_samples -name 'chip_base_test' -type f 2>/dev/null | head -1)
if [ -n "$CB" ]; then
  ls -la "$CB"
  timeout 10 "$CB" 2>&1 | tail -40
fi

echo "=== try sample get sensor list ==="
find /app/multimedia_samples -name 'Makefile' -path '*vp_sensors*' | head
# Look for prebuilt binaries
find /app/multimedia_samples -type f -executable 2>/dev/null | head -40

echo "=== gpio / camera power nodes ==="
ls /sys/class/gpio/
find /sys/devices -iname '*cam*pwr*' -o -iname '*sensor*pwr*' -o -iname '*pwdn*' 2>/dev/null | head -30
cat /proc/device-tree/soc/*/i2c@*/camera*/status 2>/dev/null
find /proc/device-tree -iname '*sc230*' -o -iname '*camera*' 2>/dev/null | head -40

echo "=== vcon bus attrs ==="
for i in 0 1 2 3; do
  echo "vcon$i:"
  ls /sys/class/vps/vin${i}_src 2>/dev/null
  cat /sys/class/vps/vin${i}_src/* 2>/dev/null | head -5
done
