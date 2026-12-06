#!/usr/bin/env bash
set +e
python3 /home/sunrise/_fix_crlf.py >/dev/null
bash /home/sunrise/start_face_landmarks_gemini.sh
