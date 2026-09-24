#!/usr/bin/env bash
# Build the out-of-tree driver for TP-Link Archer T2U Nano (RTL8811AU).
set -euo pipefail

KVER="$(uname -r)"
SRC="${SRC:-/home/sunrise/8821au-20210708}"
URL="${URL:-https://github.com/morrownr/8821au-20210708.git}"

if [[ "$(id -u)" -ne 0 ]]; then
  echo "Run as root (sudo)." >&2
  exit 1
fi

export KSRC="/lib/modules/${KVER}/build"
if [[ ! -d "${KSRC}" ]]; then
  if [[ -d "/usr/src/linux-headers-${KVER}" ]]; then
    export KSRC="/usr/src/linux-headers-${KVER}"
  else
    echo "Missing kernel build tree for ${KVER}" >&2
    exit 1
  fi
fi

if [[ ! -d "${SRC}/.git" ]]; then
  sudo -u sunrise git clone --depth 1 "${URL}" "${SRC}"
fi

make -C "${SRC}" clean || true
make -C "${SRC}" KVER="${KVER}" KSRC="${KSRC}" -j"$(nproc)"
make -C "${SRC}" KVER="${KVER}" KSRC="${KSRC}" install
depmod -a
modprobe -r 8821au 2>/dev/null || true
modprobe 8821au
sleep 2
ip -br link
echo "If wlan1 appeared, start: systemctl start vigi-ap vigi-portal"
