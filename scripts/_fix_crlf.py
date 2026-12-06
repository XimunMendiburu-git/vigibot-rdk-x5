#!/usr/bin/env python3
from pathlib import Path
import sys

for arg in sys.argv[1:]:
    p = Path(arg)
    data = p.read_bytes().replace(b"\r\n", b"\n").replace(b"\r", b"\n")
    p.write_bytes(data)
    print("fixed", p)
