#!/bin/bash
set +e
echo "=== mipi host status/fatal ==="
for h in /sys/class/vps/mipi_host0 /sys/class/vps/mipi_host1 /sys/class/vps/mipi_host2 /sys/class/vps/mipi_host3; do
  echo "----- $h -----"
  echo -n "status="; cat "$h/status" 2>/dev/null; echo
  echo -n "fatal="; cat "$h/fatal" 2>/dev/null; echo
done
echo "=== board conf ==="
ls /etc/hobot.conf/
head -100 /etc/hobot.conf/x5rdk.conf 2>/dev/null
echo "=== vigiclient ==="
systemctl is-active vigiclient 2>/dev/null
cat /run/vigi-camera.env 2>/dev/null
ls /usr/local/vigiclient/*camera* 2>/dev/null
echo "=== i2c 1 7 8 ==="
for n in 1 7 8; do
  echo "----- bus $n -----"
  echo sunrise | sudo -S i2cdetect -y "$n" 2>/dev/null | head -9
done
echo "=== open_cam probe if available ==="
ls /app/multimedia_samples 2>/dev/null | head
find /home/sunrise/x5-hobot-spdev /app -name 'open_cam*' 2>/dev/null | head
