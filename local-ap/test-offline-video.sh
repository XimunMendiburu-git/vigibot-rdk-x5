#!/usr/bin/env bash
# Brief check: AP+portal stay up without vigiclient, then restore it.
set -euo pipefail
echo "==> stop vigiclient"
systemctl stop vigiclient
sleep 6
echo -n "ap="; systemctl is-active vigi-ap
echo -n "portal="; systemctl is-active vigi-portal
echo -n "client="; systemctl is-active vigiclient || true
curl -sS --max-time 3 http://127.0.0.1/api/status
echo
pgrep -a vigi-encode || echo "no encoder yet"
sleep 4
pgrep -a vigi-encode || echo "no encoder"
curl -sS --max-time 3 http://127.0.0.1/api/status
echo
echo "==> restore vigiclient"
systemctl start vigiclient
sleep 2
systemctl is-active vigiclient vigi-ap vigi-portal
