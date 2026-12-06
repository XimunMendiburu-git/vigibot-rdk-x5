#!/bin/bash
set +e
echo "=== rfkill ==="
rfkill list || true
rfkill unblock wifi || true
rfkill unblock all || true

echo "=== link up ==="
ip link set wlan0 up
nmcli device set wlan0 managed yes
nmcli radio wifi on
sleep 1
ip -br link show wlan0

echo "=== saved profile secrets ==="
nmcli -s -g 802-11-wireless.ssid,802-11-wireless-security.psk,connection.autoconnect,802-11-wireless.hidden,802-11-wireless.band connection show "tel de xixi" 2>/dev/null
echo "--- nm files ---"
ls -la /etc/NetworkManager/system-connections/ 2>/dev/null
grep -E '^(ssid|psk|id)=' /etc/NetworkManager/system-connections/* 2>/dev/null || true

echo "=== rescans ==="
for n in 1 2 3 4 5; do
  nmcli device wifi rescan ifname wlan0 2>/dev/null
  sleep 3
  echo "-- pass $n --"
  nmcli -t -f SSID,CHAN,SIGNAL,SECURITY device wifi list ifname wlan0 | grep -iE 'xixi|tel' || true
done

# targeted scan
nmcli device wifi rescan ifname wlan0 ssid "tel de xixi" 2>/dev/null || true
sleep 4
iwdev=$(iw dev wlan0 scan trigger ssid "tel de xixi" 2>&1)
echo "iw trigger: $iwdev"
sleep 5
echo "=== iw dump match ==="
iw dev wlan0 scan dump 2>/dev/null | grep -iA10 -E 'SSID:.*(xixi|tel )' | head -40 || echo "NO_IW_MATCH"

echo "=== all SSIDs ==="
nmcli -t -f SSID device wifi list ifname wlan0 | sort -u

echo "=== usb0 ==="
ip -br a show usb0
