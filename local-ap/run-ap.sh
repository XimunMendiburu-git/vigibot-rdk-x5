#!/usr/bin/env bash
# Long-running AP: configure USB dongle, then hostapd in foreground.
# Independent of vigiclient and of wlan0 / internet.
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
# Persistent identity written by the portal (overrides systemd Environment=).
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
sed -i 's/\r$//' "${DIR}/hostapd.conf" "${DIR}/dnsmasq-ap.conf" 2>/dev/null || true

if [[ -f "${DIR}/nm-unmanaged.conf" && -d /etc/NetworkManager/conf.d ]]; then
  cp "${DIR}/nm-unmanaged.conf" /etc/NetworkManager/conf.d/99-vigi-ap.conf
  nmcli general reload 2>/dev/null || true
fi

ensure_uap() {
  # Raspberry Pi brcmfmac: AP via virtual uap0 while wlan1 stays station.
  local phy="${AP_PHY:-phy0}"
  local name="${AP_UAP_IFACE:-uap0}"
  if [[ -d "/sys/class/net/${name}" ]]; then
    echo "${name}"
    return 0
  fi
  iw phy "${phy}" interface add "${name}" type __ap 2>/dev/null || return 1
  echo "${name}"
  return 0
}

# iw may be missing from systemd PATH — always use an absolute-friendly PATH.
_iw() { PATH=/usr/sbin:/sbin:/usr/bin:/bin iw "$@"; }

# STA frequency in MHz (empty if not associated).
sta_freq_mhz() {
  _iw dev "${1}" link 2>/dev/null | awk '/freq:/{print $2; exit}'
}

# STA channel number from iw info (fallback).
sta_chan_num() {
  _iw dev "${1}" info 2>/dev/null | awk '/channel/{print $2; exit}'
}

pick_iface() {
  if [[ "${AP_USE_UAP:-0}" == "1" ]]; then
    ensure_uap && return
  fi
  if [[ -n "${AP_IFACE:-}" ]]; then
    if [[ "${AP_IFACE}" == "uap0" ]]; then
      ensure_uap && return
    fi
    if [[ -d "/sys/class/net/${AP_IFACE}" ]]; then
      echo "${AP_IFACE}"
      return
    fi
  fi
  local d
  # Prefer USB / secondary Wi-Fi so onboard can stay on LAN/internet.
  for d in /sys/class/net/wlan*; do
    [[ -e "$d" ]] || continue
    local name drv
    name="$(basename "$d")"
    [[ "$name" == "wlan0" ]] && continue
    # Skip broken/limited SoftMAC clones for AP when uap is available.
    drv="$(basename "$(readlink -f "$d/device/driver" 2>/dev/null)" 2>/dev/null || true)"
    [[ "$drv" == "r8188eu" ]] && continue
    echo "$name"
    return
  done
  for d in /sys/class/net/wlx*; do
    [[ -e "$d" ]] || continue
    echo "$(basename "$d")"
    return
  done
  # Onboard AP (uap0/wlan0) only when explicitly enabled (Pi single-radio).
  # RDK-X5: AP = USB dongle only; STA = onboard wlan0 — never steal phy0.
  if [[ "${AP_ALLOW_WLAN0:-0}" == "1" ]] || [[ "${AP_USE_UAP:-0}" == "1" ]]; then
    if ensure_uap; then
      return
    fi
  fi
  if [[ "${AP_ALLOW_WLAN0:-0}" == "1" && -d /sys/class/net/wlan0 ]]; then
    echo "wlan0"
    return
  fi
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

# Raspberry Pi OS (dhcpcd + wpa_supplicant) must release the AP iface.
if command -v dhcpcd >/dev/null 2>&1; then
  dhcpcd -k "${IFACE}" 2>/dev/null || true
fi
if [[ -S "/run/wpa_supplicant/${IFACE}" ]] || pgrep -x wpa_supplicant >/dev/null 2>&1; then
  wpa_cli -i "${IFACE}" disconnect 2>/dev/null || true
  kill "$(cat /run/wpa_supplicant.${IFACE}.pid 2>/dev/null)" 2>/dev/null || true
  # Do not kill global wpa_supplicant if other ifaces need it; prefer iface down.
fi

rfkill unblock wifi 2>/dev/null || true
iw reg set FR 2>/dev/null || true
# Stop stock units if somehow active (do not disable on every restart — slow/fragile).
systemctl stop hostapd.service dnsmasq.service 2>/dev/null || true
pkill -x hostapd 2>/dev/null || true
if [[ -f /run/vigi-ap-dnsmasq.pid ]]; then
  kill "$(cat /run/vigi-ap-dnsmasq.pid)" 2>/dev/null || true
fi
pkill -f "dnsmasq --conf-file=/run/vigi-ap-dnsmasq.conf" 2>/dev/null || true

# brcmfmac / Pi: set AP type BEFORE addressing (fixes nl80211 driver mode errors).
ip link set "${IFACE}" down || true
ip addr flush dev "${IFACE}" || true
iw dev "${IFACE}" set type __ap 2>/dev/null || true
ip addr add "${ADDR}/${PREFIX}" dev "${IFACE}"
ip link set "${IFACE}" up
sleep 0.3

# Keep dhcpcd away from the AP iface (flaps / address fights).
if [[ -f /etc/dhcpcd.conf ]] && ! grep -qE "^denyinterfaces[[:space:]].*${IFACE}" /etc/dhcpcd.conf; then
  echo "denyinterfaces ${IFACE}" >> /etc/dhcpcd.conf
fi

# brcmfmac concurrent AP+STA: match the station channel or the AP flaps every ~15s.
# Prefer freq→channel (robust); "iw info" channel field has been wrong/stale on Pi.
HW_MODE="${AP_HW_MODE:-g}"
CHANNEL="${AP_CHANNEL:-6}"
STA_IFACE="${AP_WAN_IFACE:-wlan1}"
if [[ "${IFACE}" == "uap0" && -d "/sys/class/net/${STA_IFACE}" ]]; then
  # Wait briefly for STA association (boot race).
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    STA_FREQ="$(sta_freq_mhz "${STA_IFACE}" || true)"
    [[ -n "${STA_FREQ}" ]] && break
    sleep 1
  done
  if [[ -n "${STA_FREQ}" ]]; then
    if [[ "${STA_FREQ}" -ge 5000 ]]; then
      HW_MODE="a"
      CHANNEL=$(( (STA_FREQ - 5000) / 5 ))
    else
      HW_MODE="g"
      CHANNEL=$(( (STA_FREQ - 2407) / 5 ))
    fi
  else
    STA_CHAN="$(sta_chan_num "${STA_IFACE}" || true)"
    if [[ -n "${STA_CHAN}" ]]; then
      CHANNEL="${STA_CHAN}"
      if [[ "${CHANNEL}" -gt 14 ]]; then
        HW_MODE="a"
      fi
    fi
  fi
  echo "AP channel sync from ${STA_IFACE}: freq=${STA_FREQ:-?} hw_mode=${HW_MODE} channel=${CHANNEL}"
fi

sed -e "s/@IFACE@/${IFACE}/g" -e "s/@SSID@/${SSID}/g" -e "s/@PASS@/${PASS}/g" \
  -e "s/^hw_mode=.*/hw_mode=${HW_MODE}/" \
  -e "s/^channel=.*/channel=${CHANNEL}/" \
  "${DIR}/hostapd.conf" > /run/vigi-ap-hostapd.conf
# 5 GHz AP: enable ac and HT (harmless on 2.4 if hostapd ignores extras).
if [[ "${HW_MODE}" == "a" ]]; then
  if ! grep -q '^ieee80211ac=' /run/vigi-ap-hostapd.conf; then
    echo 'ieee80211ac=1' >> /run/vigi-ap-hostapd.conf
  fi
  if ! grep -q '^ieee80211d=' /run/vigi-ap-hostapd.conf; then
    echo 'ieee80211d=1' >> /run/vigi-ap-hostapd.conf
  fi
fi
# Never "except" the AP interface itself (breaks Pi when IFACE=wlan0).
sed -e "s/@IFACE@/${IFACE}/g" -e "s/@ADDR@/${ADDR}/g" \
  -e "/except-interface=${IFACE}\$/d" \
  "${DIR}/dnsmasq-ap.conf" > /run/vigi-ap-dnsmasq.conf

dnsmasq --conf-file=/run/vigi-ap-dnsmasq.conf --pid-file=/run/vigi-ap-dnsmasq.pid

# Share internet with AP clients when a separate WAN iface exists.
WAN_IFACE="${AP_WAN_IFACE:-}"
if [[ -z "${WAN_IFACE}" ]]; then
  # Prefer USB/client Wi-Fi (wlan1) then onboard then ethernet.
  for cand in wlan1 wlan0 eth0; do
    if [[ "${cand}" != "${IFACE}" && -d "/sys/class/net/${cand}" ]]; then
      WAN_IFACE="${cand}"
      break
    fi
  done
fi
if [[ -n "${WAN_IFACE}" && -d "/sys/class/net/${WAN_IFACE}" && "${WAN_IFACE}" != "${IFACE}" ]]; then
  echo 1 > /proc/sys/net/ipv4/ip_forward
  iptables -t nat -C POSTROUTING -o "${WAN_IFACE}" -j MASQUERADE 2>/dev/null \
    || iptables -t nat -A POSTROUTING -o "${WAN_IFACE}" -j MASQUERADE
  iptables -C FORWARD -i "${IFACE}" -o "${WAN_IFACE}" -j ACCEPT 2>/dev/null \
    || iptables -A FORWARD -i "${IFACE}" -o "${WAN_IFACE}" -j ACCEPT
  iptables -C FORWARD -i "${WAN_IFACE}" -o "${IFACE}" -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null \
    || iptables -A FORWARD -i "${WAN_IFACE}" -o "${IFACE}" -m state --state RELATED,ESTABLISHED -j ACCEPT
  echo "NAT ${IFACE} -> ${WAN_IFACE}"
fi

echo "AP ready: ${SSID} http://${ADDR}/"
exec hostapd /run/vigi-ap-hostapd.conf
