#!/bin/bash
set -euo pipefail
# Connect wlan0 to saved NM profile "tel de xixi" without dropping eth0 yet.
CONN="tel de xixi"
echo "=== before ==="
nmcli -t -f DEVICE,STATE,CONNECTION dev status
ip -br a

echo "=== up wifi ==="
# Prefer sudo nmcli (scan/up need polkit)
sudo nmcli radio wifi on || true
sudo nmcli connection up "$CONN" ifname wlan0
sleep 3

echo "=== after ==="
nmcli -t -f DEVICE,STATE,CONNECTION,IP4.ADDRESS dev show wlan0 2>/dev/null || true
ip -br a
WLAN_IP=$(ip -4 -o addr show wlan0 | awk '{print $4}' | cut -d/ -f1 | head -1)
echo "WLAN_IP=${WLAN_IP:-none}"
# Keep a copy for the PC to pick up
echo "$WLAN_IP" >/tmp/rdk_wlan_ip.txt
nmcli -f GENERAL.STATE,IP4.ADDRESS,GENERAL.CONNECTION device show wlan0 | head -20
