#!/bin/bash
set +e
echo "=== board start_face defaults ==="
grep -nE 'FACE_(BRIDGE_FPS|JPEG|COLOR_COMPRESSED|IS_SYNC)' /home/sunrise/start_face_landmarks_gemini.sh | head -40
echo "=== board ui_restart FACE ==="
grep -nE 'FACE_|export FACE' /home/sunrise/ui_restart_pipeline.sh | head -40
echo "=== board resume_face ==="
grep -nE 'FACE_(BRIDGE_FPS|JPEG|COLOR_COMPRESSED|IS_SYNC)' /home/sunrise/resume_face_bpu.sh 2>/dev/null | head -20
echo "=== any export FACE in /home/sunrise ==="
grep -RsnE 'FACE_IS_SYNC_MODE=0|FACE_COLOR_COMPRESSED=1|FACE_BRIDGE_FPS=1[02]|FACE_BRIDGE_FPS=12' /home/sunrise --include='*.sh' 2>/dev/null | head -40
echo "=== face start log head ==="
head -30 /tmp/face_landmarks_gemini.log
echo "=== relancer outer ==="
tail -80 /tmp/relancer_stack_now.log 2>/dev/null
echo "=== face_restart_final ==="
tail -40 /tmp/face_restart_final.log 2>/dev/null
echo "=== md5 scripts ==="
md5sum /home/sunrise/start_face_landmarks_gemini.sh /home/sunrise/ui_restart_pipeline.sh /home/sunrise/gemini_bridge_960.py /home/sunrise/resume_face_bpu.sh 2>/dev/null
