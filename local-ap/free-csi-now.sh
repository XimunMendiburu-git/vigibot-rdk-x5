#!/usr/bin/env bash
set -u
sed -i 's/\r$//' /tmp/vigi-portal.py
cp /tmp/vigi-portal.py /usr/local/vigiclient/local-ap/vigi-portal.py
# Drop local CSI preview; leave vigiclient running.
systemctl restart vigi-portal
sleep 2
echo '=== encoders ==='
pgrep -a vigi-encode || echo NONE
echo '=== portal ==='
systemctl is-active vigi-portal
echo '=== vigiclient children ==='
systemctl status vigiclient --no-pager -n 15
echo '=== sockets ==='
ss -tnp | grep -E '8043|8050' || true
