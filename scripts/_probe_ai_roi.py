#!/usr/bin/env python3
from ai_msgs.msg import PerceptionTargets, Target, Roi
r = Roi()
print("Roi fields", r.get_fields_and_field_types())
print("rect fields", r.rect.get_fields_and_field_types())
t = Target()
print("Target fields", t.get_fields_and_field_types())
