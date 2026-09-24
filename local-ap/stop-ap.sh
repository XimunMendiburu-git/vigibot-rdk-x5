#!/usr/bin/env bash
# Tear down the USB-dongle AP without touching wlan0 / usb0.
set -euo pipefail
pkill -x hostapd 2>/dev/null || true
if [[ -f /run/vigi-ap-dnsmasq.pid ]]; then
  kill "$(cat /run/vigi-ap-dnsmasq.pid)" 2>/dev/null || true
  rm -f /run/vigi-ap-dnsmasq.pid
fi
pkill -f "dnsmasq --conf-file=/run/vigi-ap-dnsmasq.conf" 2>/dev/null || true
rm -f /run/vigi-ap-hostapd.conf /run/vigi-ap-dnsmasq.conf
echo "AP stopped"
