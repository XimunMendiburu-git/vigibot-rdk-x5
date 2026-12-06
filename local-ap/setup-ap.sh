#!/usr/bin/env bash
# Bring up a Wi-Fi access point on the USB dongle (not wlan0 / RobotMaker).
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
if [[ -f "${DIR}/ap.env" ]]; then
  # shellcheck disable=SC1091
  set -a
  # shellcheck disable=SC1090
  source "${DIR}/ap.env"
  set +a
fi
SSID="${AP_SSID:-Robot-X5}"
PASS="${AP_PASS:-robotx5ap}"
ADDR="${AP_ADDR:-10.42.0.1}"
PREFIX="${AP_PREFIX:-24}"
sed -i 's/\r$//' "${DIR}/hostapd.conf" "${DIR}/dnsmasq-ap.conf" "${DIR}/setup-ap.sh" 2>/dev/null || true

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
  if [[ "${AP_ALLOW_WLAN0:-0}" == "1" && -d /sys/class/net/wlan0 ]]; then
    echo "wlan0"
    return
  fi
  return 1
}

IFACE="$(pick_iface || true)"
if [[ -z "${IFACE}" ]]; then
  echo "No AP Wi-Fi interface. Set AP_IFACE=wlan0 (Pi) or plug a USB dongle." >&2
  echo "On RDK USB AP: sudo ${DIR}/install-rtl8811au.sh  # RTL8811AU" >&2
  echo "               sudo ${DIR}/install-rtl8188eu.sh  # RTL8188EUS" >&2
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
pkill -f "dnsmasq --conf-file=/run/vigi-ap-dnsmasq.conf" 2>/dev/null || true
sleep 0.3

hostapd -B /run/vigi-ap-hostapd.conf
dnsmasq --conf-file=/run/vigi-ap-dnsmasq.conf --pid-file=/run/vigi-ap-dnsmasq.pid
echo "AP ready: connect to ${SSID} then open http://${ADDR}/"
