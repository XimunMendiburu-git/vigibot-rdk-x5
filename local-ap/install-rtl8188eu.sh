#!/usr/bin/env bash
# Build out-of-tree SoftAP driver for RTL8188EUS USB (0bda:8179).
# aircrack-ng/rtl8188eus advertises WPA2/RSN correctly (lwfinger v5.2.2.4
# often beacons as "WEP" despite hostapd wpa=2).
set -euo pipefail

KVER="$(uname -r)"
SRC="${SRC:-/home/sunrise/rtl8188eus}"
URL="${URL:-https://github.com/aircrack-ng/rtl8188eus.git}"

if [[ "$(id -u)" -ne 0 ]]; then
  echo "Run as root (sudo)." >&2
  exit 1
fi

export KSRC="/lib/modules/${KVER}/build"
if [[ ! -d "${KSRC}" ]]; then
  if [[ -d "/usr/src/linux-headers-${KVER}" ]]; then
    ln -sfn "/usr/src/linux-headers-${KVER}" "${KSRC}"
  else
    echo "Missing kernel build tree for ${KVER}" >&2
    exit 1
  fi
fi

if [[ ! -d "${SRC}/.git" ]]; then
  rm -rf "${SRC}"
  sudo -u sunrise git clone --depth 1 "${URL}" "${SRC}"
fi

cat >/etc/modprobe.d/blacklist-r8188eu.conf <<EOF
blacklist r8188eu
blacklist rtl8xxxu
EOF
cat >/etc/modprobe.d/8188eu.conf <<EOF
options 8188eu rtw_power_mgnt=0 rtw_enusbss=0
EOF
echo 8188eu >/etc/modules-load.d/8188eu.conf

make -C "${SRC}" clean || true
make -C "${SRC}" KVER="${KVER}" KSRC="${KSRC}" -j"$(nproc)"
make -C "${SRC}" KVER="${KVER}" KSRC="${KSRC}" install
depmod -a

modprobe -r 8188eu 2>/dev/null || true
modprobe -r r8188eu 2>/dev/null || true
modprobe 8188eu
sleep 2

echo "=== module ==="
modinfo 8188eu 2>/dev/null | grep -iE 'filename|version|vermagic|alias.*8179' | head -20
echo "=== ifaces ==="
ip -br link
dmesg | grep -iE '8188|rtl8188' | tail -10
echo "If a wlan1/wlx* interface appeared: systemctl restart vigi-ap"
