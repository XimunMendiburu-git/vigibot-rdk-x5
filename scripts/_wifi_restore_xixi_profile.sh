#!/bin/bash
set +e
nmcli connection modify "tel de xixi" \
  802-11-wireless.hidden no \
  connection.autoconnect yes \
  connection.autoconnect-priority 100
nmcli connection reload
echo "=== profile ==="
nmcli -f connection.id,connection.autoconnect,connection.autoconnect-priority,802-11-wireless.ssid,802-11-wireless.hidden connection show "tel de xixi"
echo "=== interfaces ==="
ip -br a show usb0
ip -br a show wlan0
ping -c 1 -W 2 192.168.128.100 >/dev/null && echo USB_OK || echo USB_PING_FAIL
