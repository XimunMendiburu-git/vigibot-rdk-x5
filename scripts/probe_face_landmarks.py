#!/usr/bin/env python3
"""Probe /hobot_face_landmarks_detection structure (one non-empty sample)."""
import time
import rclpy
from rclpy.node import Node
from ai_msgs.msg import PerceptionTargets


def main():
    rclpy.init()
    node = Node("probe_lm")
    best = {"msg": None, "score": -1}

    def score(msg):
        s = 0
        for t in msg.targets:
            s += len(t.rois) + len(t.attributes) + sum(len(p.point) for p in t.points)
        return s

    def cb(msg):
        sc = score(msg)
        if sc > best["score"]:
            best["score"] = sc
            best["msg"] = msg
        # Prefer a message that actually has landmark points
        if any(len(p.point) > 0 for t in msg.targets for p in t.points):
            dump(msg)
            raise SystemExit(0)

    def dump(msg):
        print("FPS", msg.fps, "N_TARGETS", len(msg.targets), "N_DISAPPEARED", len(msg.disappeared_targets))
        for ti, t in enumerate(msg.targets):
            print(f"=== TARGET[{ti}] type={t.type!r} track={t.track_id}")
            print("  N_ROIS", len(t.rois), "N_ATTR", len(t.attributes), "N_POINTS", len(t.points))
            for i, p in enumerate(t.points):
                print(f"  POINTSET[{i}] type={p.type!r} n={len(p.point)} conf_n={len(p.confidence)}")
                if p.point:
                    print("    first5", [(round(q.x, 1), round(q.y, 1)) for q in p.point[:5]])
                    print("    mid5", [(round(q.x, 1), round(q.y, 1)) for q in p.point[50:55]])
                    print("    last5", [(round(q.x, 1), round(q.y, 1)) for q in p.point[-5:]])
                if len(p.point) in (106, 68, 98, 5):
                    for j, q in enumerate(p.point):
                        print(f"    {j:3d}: {q.x:.1f},{q.y:.1f}")
            for a in t.attributes:
                print("  ATTR", a.type, a.value, a.confidence)
            for r in t.rois:
                print(
                    "  ROI",
                    r.type,
                    r.rect.x_offset,
                    r.rect.y_offset,
                    r.rect.width,
                    r.rect.height,
                    r.confidence,
                )

    node.create_subscription(PerceptionTargets, "/hobot_face_landmarks_detection", cb, 10)
    t0 = time.time()
    while time.time() - t0 < 25:
        rclpy.spin_once(node, timeout_sec=0.5)
    if best["msg"] is not None:
        print("NO_LANDMARK_POINTS; dumping best message score=", best["score"])
        dump(best["msg"])
    else:
        print("NO_MSG")
    rclpy.shutdown()


if __name__ == "__main__":
    main()
