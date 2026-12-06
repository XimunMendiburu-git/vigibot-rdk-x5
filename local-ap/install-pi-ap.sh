#!/usr/bin/env bash
# Install Vigibot local AP + portal on Raspberry Pi OS (single radio wlan0 OK).
# Run as root on the Pi after files are in /tmp/local-ap and /tmp/systemd-ap/.
set -euo pipefail

TARGET=/usr/local/vigiclient/local-ap
SRC="${1:-/tmp/local-ap}"

echo "==> packages"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq hostapd dnsmasq iptables python3 ffmpeg || \
  apt-get install -y hostapd dnsmasq iptables python3

# Our units own hostapd/dnsmasq; keep stock units installed but disabled.
systemctl stop hostapd dnsmasq 2>/dev/null || true
systemctl disable hostapd dnsmasq 2>/dev/null || true

echo "==> install ${TARGET}"
mkdir -p "${TARGET}/static"
cp -a "${SRC}/." "${TARGET}/"
find "${TARGET}" -type f -exec sed -i 's/\r$//' {} +
chmod +x "${TARGET}/"*.sh "${TARGET}/"*.py 2>/dev/null || true

if [[ ! -f "${TARGET}/ap.env" ]]; then
  cat > "${TARGET}/ap.env" <<'EOF'
AP_SSID=Robot-X5
AP_PASS=robotx5ap
AP_ADDR=10.42.0.1
AP_IFACE=wlan0
AP_ALLOW_WLAN0=1
SYNC_ROBOT=0
EOF
  chmod 600 "${TARGET}/ap.env"
fi

# Ensure Pi single-radio flags persist even if ap.env existed without them.
grep -q '^AP_IFACE=' "${TARGET}/ap.env" || echo 'AP_IFACE=wlan0' >> "${TARGET}/ap.env"
grep -q '^AP_ALLOW_WLAN0=' "${TARGET}/ap.env" || echo 'AP_ALLOW_WLAN0=1' >> "${TARGET}/ap.env"

echo "==> dhcpcd: denyinterfaces wlan0 (AP owns it)"
if [[ -f /etc/dhcpcd.conf ]]; then
  if ! grep -qE '^denyinterfaces\s+.*wlan0' /etc/dhcpcd.conf; then
    echo '' >> /etc/dhcpcd.conf
    echo '# Vigibot local AP — wlan0 managed by hostapd (vigi-ap)' >> /etc/dhcpcd.conf
    echo 'denyinterfaces wlan0' >> /etc/dhcpcd.conf
  fi
fi

echo "==> pigpio: leave to vigiclient (Node in-process). Do NOT enable pigpiod."
systemctl disable --now pigpiod 2>/dev/null || true
systemctl mask pigpiod 2>/dev/null || true
rm -f /var/run/pigpio.pid
mkdir -p /etc/systemd/system/vigiclient.service.d
cat > /etc/systemd/system/vigiclient.service.d/pigpio-lock.conf <<'EOF'
[Service]
ExecStartPre=/bin/bash -c 'if ! pgrep -x pigpiod >/dev/null; then rm -f /var/run/pigpio.pid; fi'
EOF

echo "==> AP drive yield: wrap pigpio so portal can own motors while /control is open"
if [[ -f /tmp/pi-pigpio-yield.js ]]; then
  cp /tmp/pi-pigpio-yield.js /usr/local/vigiclient/pi-pigpio-yield.js
elif [[ -f "${ROOT}/pi-pigpio-yield.js" ]]; then
  cp "${ROOT}/pi-pigpio-yield.js" /usr/local/vigiclient/pi-pigpio-yield.js
fi
if [[ -f /usr/local/vigiclient/clientrobotpi.js ]]; then
  # Official image: require("pigpio"). Adapted RDK copy: require("./rdk-pigpio").
  sed -i 's|require("pigpio")\.Gpio|require("./pi-pigpio-yield").Gpio|g' \
    /usr/local/vigiclient/clientrobotpi.js
  sed -i 's|require("./rdk-pigpio")\.Gpio|require("./pi-pigpio-yield").Gpio|g' \
    /usr/local/vigiclient/clientrobotpi.js
fi

echo "==> systemd units"
# Prefer Pi-specific portal unit when present.
if [[ -f /tmp/vigi-portal-pi.service ]]; then
  cp /tmp/vigi-portal-pi.service /etc/systemd/system/vigi-portal.service
else
  cp /tmp/vigi-portal.service /etc/systemd/system/
  sed -i '/LD_LIBRARY_PATH/d' /etc/systemd/system/vigi-portal.service || true
  grep -q VIGI_PLATFORM= /etc/systemd/system/vigi-portal.service \
    || sed -i '/\[Service\]/a Environment=VIGI_PLATFORM=pi' /etc/systemd/system/vigi-portal.service
fi
cp /tmp/vigi-ap.service /etc/systemd/system/

# Dual-radio Pi: AP on onboard wlan0, LAN/internet on USB wlan1.
mkdir -p /etc/systemd/system/vigi-ap.service.d
cat > /etc/systemd/system/vigi-ap.service.d/pi.conf <<'EOF'
[Service]
Environment=AP_IFACE=wlan0
Environment=AP_ALLOW_WLAN0=1
Environment=AP_WAN_IFACE=wlan1
EOF

# Keep dhcpcd off wlan0 (AP), allow wlan1 client.
if [[ -f /etc/dhcpcd.conf ]]; then
  if ! grep -qE '^denyinterfaces\s+.*wlan0' /etc/dhcpcd.conf; then
    echo '' >> /etc/dhcpcd.conf
    echo '# Vigibot local AP — wlan0 managed by hostapd (vigi-ap)' >> /etc/dhcpcd.conf
    echo 'denyinterfaces wlan0' >> /etc/dhcpcd.conf
  fi
fi

systemctl daemon-reload
systemctl enable vigi-ap.service vigi-portal.service

echo "==> start AP + portal (wlan0/uap0 AP keeps wlan1 on LAN when present)"
systemctl restart vigi-ap
systemctl restart vigi-portal
systemctl restart vigiclient || true
sleep 4
systemctl is-active vigi-ap vigi-portal vigiclient || true
ip -br a || true
iw dev 2>/dev/null | grep -E 'Interface|ssid|type|channel' || true
curl -sS --max-time 3 http://127.0.0.1/api/status || true
echo
echo "DONE — SSID Robot-X5 / robotx5ap → http://10.42.0.1/ (LAN may stay on wlan1)"