#!/usr/bin/env bash
sleep 4
echo '===cup==='
cat /tmp/cup_seek_status.json; echo
echo '===8011==='
curl -s --max-time 2 http://127.0.0.1:8011/status; echo
curl -s -o /dev/null -w '8012=%{http_code}\n' --max-time 2 http://127.0.0.1:8012/
pgrep -af 'cup_stereo_distance|mouth_open_alert' | grep -v pgrep
tail -n 8 /tmp/cup_stereo_distance.log
