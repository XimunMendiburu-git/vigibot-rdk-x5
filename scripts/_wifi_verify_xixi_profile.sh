#!/bin/bash
set +e
CONN="tel de xixi"
PSK="chimoune"

echo "=== list xixi ==="
nmcli -t -f NAME,UUID,TYPE connection show | grep -i xixi || echo "NO_MATCH_IN_LIST"

if nmcli connection show "$CONN" >/dev/null 2>&1; then
  echo "PROFILE_FOUND"
  nmcli connection modify "$CONN" \
    802-11-wireless.hidden no \
    connection.autoconnect yes \
    connection.autoconnect-priority 100
  nmcli connection reload
  ACTION=restored
else
  echo "PROFILE_MISSING — recreating"
  nmcli connection add type wifi ifname wlan0 con-name "$CONN" ssid "$CONN" \
    wifi-sec.key-mgmt wpa-psk wifi-sec.psk "$PSK" \
    connection.autoconnect yes \
    connection.autoconnect-priority 100 \
    802-11-wireless.hidden no
  nmcli connection reload
  ACTION=recreated
fi

echo "=== profile ==="
nmcli -f connection.id,connection.autoconnect,connection.autoconnect-priority,802-11-wireless.ssid,802-11-wireless.hidden connection show "$CONN"
HIDDEN=$(nmcli -g 802-11-wireless.hidden connection show "$CONN")
AUTO=$(nmcli -g connection.autoconnect connection show "$CONN")
PRIO=$(nmcli -g connection.autoconnect-priority connection show "$CONN")
echo "RESULT action=$ACTION hidden=$HIDDEN autoconnect=$AUTO priority=$PRIO"

echo "=== usb ==="
ip -br a show usb0
ping -c 1 -W 2 192.168.128.100 >/dev/null && echo USB_OK || echo USB_PING_FAIL
