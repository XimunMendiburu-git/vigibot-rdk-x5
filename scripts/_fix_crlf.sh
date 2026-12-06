#!/usr/bin/env bash
set -e
cd /home/sunrise
for f in start_cup_seek.sh deploy_cup_seek_remote.sh _start_mouth_grab.sh _verify_mouth_grab.sh _launch_cup_seek_now.sh _tmp_home_and_resume_cup.sh; do
  if [ -f "$f" ]; then
    tr -d '\r' < "$f" > "$f.tmp" && mv "$f.tmp" "$f"
    chmod +x "$f"
  fi
done
chmod +x cup_stereo_distance.py mouth_open_alert.py 2>/dev/null || true
echo "crlf fixed"
