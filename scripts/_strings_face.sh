#!/usr/bin/env bash
strings /opt/tros/humble/lib/face_landmarks_detection/face_landmarks_detection | grep -E 'hobot_|shared_mem|ai_msg|model_file|/image|hbmem' | sort -u | head -60
echo ---
strings /opt/tros/humble/lib/mono2d_body_detection/mono2d_body_detection | grep -E 'shared_mem|ros_img|hbmem|model_file|image_raw' | sort -u | head -60
