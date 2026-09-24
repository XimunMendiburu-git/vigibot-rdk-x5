#!/usr/bin/env bash
set -u
for f in vigi-portal.py vigi-encode-rdk.sh vigi-encode-yolo.sh vigi-encode-pose.sh vigi-boot-video.sh encode.conf; do
  sed -i 's/\r$//' "/tmp/$f"
done
cp /tmp/vigi-encode-rdk.sh /usr/local/vigiclient/vigi-encode-rdk.sh
cp /tmp/vigi-encode-yolo.sh /usr/local/vigiclient/vigi-encode-yolo.sh
cp /tmp/vigi-encode-pose.sh /usr/local/vigiclient/vigi-encode-pose.sh
cp /tmp/vigi-boot-video.sh /usr/local/vigiclient/vigi-boot-video.sh
chmod +x /usr/local/vigiclient/vigi-encode-*.sh /usr/local/vigiclient/vigi-boot-video.sh
mkdir -p /etc/systemd/system/vigiclient.service.d
cp /tmp/encode.conf /etc/systemd/system/vigiclient.service.d/encode.conf
systemctl daemon-reload

systemctl restart vigi-portal
systemctl restart vigiclient
sleep 14
echo '=== encoders ==='
pgrep -a vigi-encode || echo NONE
echo '=== sockets ==='
ss -tnp | grep -E '8043|8050' || true
echo '=== log ==='
tail -8 /var/log/vigiclient.log
echo '=== svc ==='
systemctl is-active vigiclient vigi-portal
