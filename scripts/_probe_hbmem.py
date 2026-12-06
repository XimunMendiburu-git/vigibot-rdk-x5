#!/usr/bin/env python3
import pkgutil
import sys

print("pythonpath ok")
for name in ("hbm_img_msgs", "img_msgs", "hobot_shm"):
    try:
        m = __import__(name)
        print(name, "OK", getattr(m, "__file__", m))
        print("  ", dir(m)[:30])
    except Exception as e:
        print(name, "FAIL", e)

try:
    from hbm_img_msgs.msg import HbmMsg1080P
    print("HbmMsg1080P", HbmMsg1080P)
except Exception as e:
    print("HbmMsg1080P FAIL", e)

try:
    from hbm_img_msgs.msg import HbmMsg640P
    print("HbmMsg640P", HbmMsg640P)
except Exception as e:
    print("HbmMsg640P FAIL", e)

# list msg types
try:
    import hbm_img_msgs.msg as hm
    print("hbm msgs", [x for x in dir(hm) if not x.startswith("_")])
except Exception as e:
    print("list fail", e)
