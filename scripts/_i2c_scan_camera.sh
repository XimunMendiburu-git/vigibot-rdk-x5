#!/bin/bash
set +e
echo "=== tools ==="
which i2cdetect i2cdump 2>/dev/null
ls -la /dev/i2c-* 2>/dev/null || echo "no /dev/i2c-*"

echo
echo "=== scan all i2c buses ==="
for b in /dev/i2c-*; do
  [ -e "$b" ] || continue
  n="${b#/dev/i2c-}"
  echo "----- bus $n -----"
  if command -v i2cdetect >/dev/null 2>&1; then
    sudo -n i2cdetect -y "$n" 2>/dev/null || i2cdetect -y "$n" 2>/dev/null || echo "i2cdetect failed on bus $n"
  else
    echo "i2cdetect not installed"
  fi
done

echo
echo "=== known camera addrs (expect activity near 0x30 / 0x36 / 0x10 depending on sensor) ==="
echo "SC230AI often 0x30, IMX219 often 0x10, F37/GC often other"

echo
echo "=== sysfs i2c devices ==="
ls -la /sys/bus/i2c/devices 2>/dev/null | head -100

echo
echo "=== media / video ==="
ls -la /dev/video* /dev/media* 2>/dev/null || echo "no video/media nodes"

echo
echo "=== dmesg camera/i2c hints ==="
dmesg 2>/dev/null | grep -iE 'i2c|sc230|sc132|imx219|imx|sensor|mipi|csi|vin ' | tail -50
