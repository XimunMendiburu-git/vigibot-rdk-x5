#!/usr/bin/env python3
from hbm_img_msgs.msg import HbmMsg1080P, HbmMsg540P, HbmMsg480P

for cls in (HbmMsg480P, HbmMsg540P, HbmMsg1080P):
    m = cls()
    print(cls.__name__, [s for s in m.get_fields_and_field_types().items()])
    # try data field size
    for attr in ("data", "buff", "buffer", "width", "height", "step", "encoding", "index", "time_stamp"):
        if hasattr(m, attr):
            v = getattr(m, attr)
            print(" ", attr, type(v), (len(v) if hasattr(v, "__len__") and not isinstance(v, str) else v))
