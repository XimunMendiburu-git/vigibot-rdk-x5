#!/bin/bash
set +e
PSK=$(nmcli -s -g 802-11-wireless-security.psk connection show "tel de xixi" 2>/dev/null)
SSID=$(nmcli -s -g 802-11-wireless.ssid connection show "tel de xixi" 2>/dev/null)
SSID=${SSID:-tel de xixi}
echo "ssid=[$SSID] psk_len=${#PSK}"

rfkill unblock wifi || true
ip link set wlan0 up
nmcli device set wlan0 managed yes
nmcli radio wifi on

# Mark as hidden + ensure PSK + autoconnect
nmcli connection modify "tel de xixi" \
  802-11-wireless.ssid "$SSID" \
  802-11-wireless.hidden yes \
  802-11-wireless-security.key-mgmt wpa-psk \
  802-11-wireless-security.psk "$PSK" \
  connection.autoconnect yes \
  connection.interface-name wlan0 \
  ipv4.method auto \
  ipv6.method ignore 2>&1

echo "=== try connection up hidden ==="
nmcli -w 45 connection up "tel de xixi" ifname wlan0 2>&1
echo UP_EXIT:$?
sleep 2

echo "=== try device wifi connect ==="
nmcli -w 45 device wifi connect "$SSID" password "$PSK" ifname wlan0 hidden yes 2>&1
echo CONNECT_EXIT:$?
sleep 2

echo "=== status ==="
iwgetid -r 2>/dev/null || echo no-assoc
iw dev wlan0 link 2>/dev/null | head -20
ip -br a show wlan0
ip -br a show usb0
nmcli -t -f DEVICE,STATE,CONNECTION device status

# Restore hidden=no for normal beacon case once connected or after fail
# Keep autoconnect yes either way
nmcli connection modify "tel de xixi" connection.autoconnect yes 2>/dev/null || true
nmcli connection show "tel de xixi" | grep -E 'ssid|hidden|autoconnect|psk-flags' || true
