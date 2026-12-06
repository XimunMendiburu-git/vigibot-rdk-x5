#!/usr/bin/env python3
import re
import socket
import subprocess

print("=== arm gRPC :50071 ===")
try:
    s = socket.create_connection(("192.168.25.201", 50071), 2)
    s.close()
    print("arm_port_open")
except Exception as e:
    print(f"arm_port_fail: {e}")

print("=== log hits ===")
pat = re.compile(
    r"AIRBOT ready|mode=GRAB|enter approach|enter grasp|grasp result|"
    r"YOLO first|waiting for Gemini|DEADLINE|acquire_control|mouth_flag"
)
try:
    lines = open("/tmp/cup_stereo_distance.log", encoding="utf-8", errors="replace").read().splitlines()
    for line in lines[-100:]:
        if pat.search(line):
            print(line[-220:])
except Exception as e:
    print(e)

print("=== status ===")
try:
    print(open("/tmp/cup_seek_status.json", encoding="utf-8").read())
except Exception as e:
    print(e)

print("=== ports/usb0 ===")
subprocess.run("ss -ltn | grep -E '8000|8011|8012|8014' || true", shell=True)
subprocess.run("ip -br addr show usb0 || true", shell=True)

print("=== restore manual ui ===")
subprocess.run(["bash", "/home/sunrise/start_airbot_manual_ui.sh"], check=False)
