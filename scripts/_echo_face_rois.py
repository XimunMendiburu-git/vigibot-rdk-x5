#!/usr/bin/env python3
import rclpy
from ai_msgs.msg import PerceptionTargets

rclpy.init()
node = rclpy.create_node("echo_face_rois")
seen = {"n": 0}


def cb(msg: PerceptionTargets):
    seen["n"] += 1
    print(f"--- msg#{seen['n']} stamp={msg.header.stamp.sec}.{msg.header.stamp.nanosec} targets={len(msg.targets)}")
    for t in msg.targets:
        rois = [(r.type, r.rect.x_offset, r.rect.y_offset, r.rect.width, r.rect.height) for r in t.rois]
        pts = [p.type for p in t.points]
        print(f"  target type={t.type!r} track={t.track_id} rois={rois} points={pts}")
    if seen["n"] >= 2:
        raise SystemExit(0)


node.create_subscription(PerceptionTargets, "/hobot_mono2d_body_detection", cb, 10)
try:
    rclpy.spin(node)
except SystemExit:
    pass
finally:
    node.destroy_node()
    rclpy.shutdown()
