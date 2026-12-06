#!/usr/bin/env bash
set +e
echo '===== body_det_face_landmarks_det.launch.py ====='
wc -l /opt/tros/humble/share/face_landmarks_detection/launch/body_det_face_landmarks_det.launch.py
sed -n '1,250p' /opt/tros/humble/share/face_landmarks_detection/launch/body_det_face_landmarks_det.launch.py
echo '===== mono2d without camera ====='
sed -n '1,200p' /opt/tros/humble/share/mono2d_body_detection/launch/mono2d_body_detection_without_camera.launch.py
echo '===== start_face on board ====='
sed -n '1,80p' /home/sunrise/start_face_landmarks.sh
