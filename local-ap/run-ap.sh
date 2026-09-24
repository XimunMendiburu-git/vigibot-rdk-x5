#!/usr/bin/env bash
# Long-running AP: configure USB dongle, then hostapd in foreground.
# Independent of vigiclient and of wlan0 / internet.
set -euo pipefail

SSID="${AP_SSID:-Robot-X5}"
PASS="${AP_PASS:-robotx5ap}"
ADDR="${AP_ADDR:-10.42.0.1}"
PREFIX="${AP_PREFIX:-24}"
DIR="$(cd "$(dirname "$0")" && pwd)"
sed -i 's/\r$//' "${DIR}/hostapd.conf" "${DIR}/dnsmasq-ap.conf" 2>/dev/null || true

if [[ -f "${DIR}/nm-unmanaged.conf" ]]; then
  cp "${DIR}/nm-unmanaged.conf" /etc/NetworkManager/conf.d/99-vigi-ap.conf
  nmcli general reload 2>/dev/null || true
fi

pick_iface() {
  if [[ -n "${AP_IFACE:-}" && -d "/sys/class/net/${AP_IFACE}" ]]; then
    echo "${AP_IFACE}"
    return
  fi
  local d
  for d in /sys/class/net/wlan*; do
    [[ -e "$d" ]] || continue
    local name
    name="$(basename "$d")"
    [[ "$name" == "wlan0" ]] && continue
    echo "$name"
    return
  done
  for d in /sys/class/net/wlx*; do
    [[ -e "$d" ]] || continue
    echo "$(basename "$d")"
    return
  done
  return 1
}

for _try in $(seq 1 30); do
  IFACE="$(pick_iface || true)"
  [[ -n "${IFACE}" ]] && break
  sleep 1
done
if [[ -z "${IFACE:-}" ]]; then
  echo "No USB Wi-Fi interface yet." >&2
  exit 1
fi

echo "==> AP on ${IFACE} SSID=${SSID} ${ADDR}/${PREFIX}"

nmcli dev set "${IFACE}" managed no 2>/dev/null || true
nmcli con down RobotAP 2>/dev/null || true

ip link set "${IFACE}" down || true
ip addr flush dev "${IFACE}" || true
ip addr add "${ADDR}/${PREFIX}" dev "${IFACE}"
ip link set "${IFACE}" up

sed -e "s/@IFACE@/${IFACE}/g" -e "s/@SSID@/${SSID}/g" -e "s/@PASS@/${PASS}/g" \
  "${DIR}/hostapd.conf" > /run/vigi-ap-hostapd.conf
sed -e "s/@IFACE@/${IFACE}/g" -e "s/@ADDR@/${ADDR}/g" \
  "${DIR}/dnsmasq-ap.conf" > /run/vigi-ap-dnsmasq.conf

pkill -x hostapd 2>/dev/null || true
if [[ -f /run/vigi-ap-dnsmasq.pid ]]; then
  kill "$(cat /run/vigi-ap-dnsmasq.pid)" 2>/dev/null || true
fi
pkill -f "dnsmasq --conf-file=/run/vigi-ap-dnsmasq.conf" 2>/dev/null || true
sleep 0.3

dnsmasq --conf-file=/run/vigi-ap-dnsmasq.conf --pid-file=/run/vigi-ap-dnsmasq.pid
echo "AP ready: ${SSID} http://${ADDR}/"
exec hostapd /run/vigi-ap-hostapd.conf
