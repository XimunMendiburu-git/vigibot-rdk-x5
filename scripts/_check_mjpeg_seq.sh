#!/bin/bash
echo "=== mjpeg control ==="
for i in $(seq 1 12); do
  st=$(curl -s "http://127.0.0.1:8012/control" 2>/dev/null || curl -s "http://127.0.0.1:8012/status" 2>/dev/null || echo "{}")
  phase=$(python3 -c 'import json;print(json.load(open("/tmp/cup_seek_status.json")).get("phase"), json.load(open("/tmp/cup_seek_status.json")).get("message","")[:60])' 2>/dev/null)
  echo "i=$i ctrl=$st phase=$phase"
  curl -s -o /tmp/_sf$i.jpg "http://127.0.0.1:8012/snapshot.jpg?ts=$(date +%s%N)"
  md5sum /tmp/_sf$i.jpg | awk -v i=$i '{print "  snap md5="$1" size="$2}'
  # fix size
  echo "  size=$(wc -c </tmp/_sf$i.jpg)"
  sleep 1
done
