#!/usr/bin/env bash
sleep 3
echo '=== status ==='
cat /tmp/cup_seek_status.json
echo
echo '=== log ==='
tail -25 /tmp/cup_stereo_distance.log
echo
echo '=== api ==='
curl --max-time 2 -s http://127.0.0.1:8012/api/control
echo
echo '=== procs ==='
ps -ef | grep -E 'cup_stereo|orbbec_camera|component_container' | grep -v grep
