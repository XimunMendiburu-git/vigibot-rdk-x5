#!/bin/bash
curl -s http://127.0.0.1:8012/api/control; echo
python3 -c 'import json;print(json.load(open("/tmp/cup_seek_status.json")))'
echo
tail -n 20 /tmp/cup_stereo_distance.log
