#!/bin/bash
set -eu
# 1) stop motion, go home
curl -sS -X POST http://127.0.0.1:8015/api/twist \
  -H 'Content-Type: application/json' \
  -d '{"vx":0,"vy":0,"vz":0,"wx":0,"wy":0,"wz":0,"hold_s":0.01}' >/tmp/home1.json
curl -sS -X POST http://127.0.0.1:8015/api/mode \
  -H 'Content-Type: application/json' \
  -d '{"mode":"manual"}' >/tmp/home2.json
echo "=== pose accueil ==="
curl -sS -X POST http://127.0.0.1:8015/api/pose \
  -H 'Content-Type: application/json' \
  -d '{"name":"accueil"}'
echo
sleep 3
curl -sS -X POST http://127.0.0.1:8015/api/arm \
  -H 'Content-Type: application/json' \
  -d '{"armed":false}' >/tmp/home3.json
echo "=== status after home ==="
curl -sS http://127.0.0.1:8015/status
echo
