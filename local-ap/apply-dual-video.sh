#!/usr/bin/env bash
set -u
sed -i 's/\r$//' /tmp/vigi-portal.py
cp /tmp/vigi-portal.py /usr/local/vigiclient/local-ap/vigi-portal.py
systemctl restart vigi-portal
sleep 6
echo '=== encoders ==='
pgrep -a vigi-encode || echo NONE
echo '=== sockets ==='
ss -tnp | grep -E '8043|8050' || true
echo '=== portal ==='
systemctl is-active vigi-portal
