#!/bin/bash
set +e
# Kill hung previous install (apt/sudo wait)
pgrep -af 'install_orbbec_gemini' | awk '{print $1}' | while read -r p; do
  kill -9 "$p" 2>/dev/null || true
done
# Also clear stuck apt if any
echo sunrise | sudo -S killall -9 apt-get apt 2>/dev/null || true
sleep 1
sed -i 's/\r$//' /home/sunrise/install_orbbec_gemini_rdk.sh
chmod +x /home/sunrise/install_orbbec_gemini_rdk.sh
rm -f /tmp/install_orbbec_gemini.log
nohup bash /home/sunrise/install_orbbec_gemini_rdk.sh >/tmp/install_orbbec_gemini.nohup 2>&1 &
echo RESTARTED_PID=$!
sleep 5
tail -n 30 /tmp/install_orbbec_gemini.log
