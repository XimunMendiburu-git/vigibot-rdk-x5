#!/bin/bash
set -e
echo "=== wait gemini preview ==="
for i in $(seq 1 20); do
  st=$(curl -s http://127.0.0.1:8012/api/control)
  echo "$i $st"
  echo "$st" | grep -q '"has_frame": true' && break
  sleep 1
done
rm -f /tmp/mouth_open_alert.flag
sleep 0.3
touch /tmp/mouth_open_alert.flag
echo "flag on"
for i in $(seq 1 25); do
  phase=$(python3 -c 'import json;print(json.load(open("/tmp/cup_seek_status.json")).get("phase"))')
  echo "t=$i phase=$phase"
  [ "$phase" = "yolo_seek" ] && break
  sleep 1
done
sleep 2
echo "=== sample frames 0.5s apart ==="
prev_md5=""
prev_seq=""
changed=0
seq_up=0
for i in $(seq 1 10); do
  ctrl=$(curl -s http://127.0.0.1:8012/api/control)
  seq=$(python3 -c "import json,sys;print(json.load(sys.stdin)['seq'])" <<<"$ctrl")
  title=$(python3 -c "import json,sys;print(json.load(sys.stdin).get('title',''))" <<<"$ctrl")
  curl -s -o /tmp/_lv$i.jpg "http://127.0.0.1:8012/snapshot.jpg?ts=$(date +%s%N)"
  md5=$(md5sum /tmp/_lv$i.jpg | awk '{print $1}')
  sz=$(wc -c </tmp/_lv$i.jpg)
  msg=$(python3 -c 'import json;print(json.load(open("/tmp/cup_seek_status.json")).get("message","")[:70])')
  echo "i=$i seq=$seq size=$sz md5=$md5"
  echo "  title=$title"
  echo "  msg=$msg"
  if [ -n "$prev_md5" ] && [ "$md5" != "$prev_md5" ]; then changed=$((changed+1)); fi
  if [ -n "$prev_seq" ] && [ "$seq" -gt "$prev_seq" ]; then seq_up=$((seq_up+1)); fi
  prev_md5=$md5
  prev_seq=$seq
  sleep 0.5
done
echo "RESULT md5_changes=$changed seq_increments=$seq_up"
tail -n 12 /tmp/cup_stereo_distance.log
