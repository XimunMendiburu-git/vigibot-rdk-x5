set -e
cd /home/sunrise
for f in _start_mouth_grab.sh _verify_mouth_grab.sh start_cup_seek.sh deploy_cup_seek_remote.sh; do tr -d "\r" < "$f" > "/tmp/$f" && mv "/tmp/$f" "$f" && chmod +x "$f"; done
bash /home/sunrise/_start_mouth_grab.sh
