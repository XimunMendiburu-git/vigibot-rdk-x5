#!/usr/bin/env python3
from hobot_dnn import pyeasy_dnn as dnn
import inspect
import glob
import hobot_dnn
import os

print("hobot_dnn", hobot_dnn.__file__)
print("dnn attrs", [x for x in dir(dnn) if not x.startswith("_")])
m = dnn.load(
    "/opt/tros/humble/share/face_landmarks_detection/config/faceLandmark106pts.hbm"
)[0]
print("model attrs", [x for x in dir(m) if not x.startswith("_")])
for name in ("forward", "roi_forward", "RoiInfer", "infer", "run"):
    if hasattr(m, name):
        print(name, getattr(m, name))
        try:
            print("  sig", inspect.signature(getattr(m, name)))
        except Exception as e:
            print("  nosig", e)

# search python packages for RoiInfer
for p in glob.glob("/usr/local/lib/python3.10/dist-packages/**/*.py", recursive=True):
    try:
        txt = open(p, encoding="utf-8", errors="ignore").read()
    except Exception:
        continue
    if "RoiInfer" in txt or "roi_infer" in txt or "roi_forward" in txt:
        print("HIT", p)

# Also check libdnn python examples on board
for root in ("/app", "/opt/hobot", "/home/sunrise"):
    for p in glob.glob(root + "/**/*roi*", recursive=True):
        if any(p.endswith(ext) for ext in (".py", ".cpp", ".h", ".hpp", ".md")):
            print("ROI_FILE", p)
