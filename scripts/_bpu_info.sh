#!/bin/bash
echo "core_num=$(cat /sys/devices/system/bpu/core_num)"
echo "users=$(cat /sys/devices/system/bpu/users)"
echo "ratio=$(cat /sys/devices/system/bpu/ratio)"
ls -la /sys/class/misc/ | grep bpu
echo "---"
# try set cores and one infer timing
python3 - <<'PY'
import time, numpy as np, hbm_runtime
path='/opt/hobot/model/x5/basic/yolov5s_v7_640x640_nv12.bin'
m=hbm_runtime.HB_HBMRuntime(path)
name=m.model_names[0]
print('default cores', m.sched_params[name].bpu_cores)
H=m.input_shapes[name][m.input_names[name][0]][2]
W=m.input_shapes[name][m.input_names[name][0]][3]
nv12=np.zeros((1, H*3//2, W, 1), dtype=np.uint8)
inp={name:{m.input_names[name][0]:nv12}}
# warmup
m.run(inp)
t0=time.perf_counter()
for _ in range(10):
    m.run(inp)
t1=time.perf_counter()
print(f'default 10x avg={(t1-t0)/10*1000:.1f}ms')
m.set_scheduling_params(bpu_cores={name:[0,1]}, priority={name:0})
print('set cores', m.sched_params[name].bpu_cores)
m.run(inp)
t0=time.perf_counter()
for _ in range(10):
    m.run(inp)
t1=time.perf_counter()
print(f'dualmask 10x avg={(t1-t0)/10*1000:.1f}ms')
# two models pinned
m0=hbm_runtime.HB_HBMRuntime(path)
m1=hbm_runtime.HB_HBMRuntime(path)
n0=m0.model_names[0]; n1=m1.model_names[0]
m0.set_scheduling_params(bpu_cores={n0:[0]}, priority={n0:0})
m1.set_scheduling_params(bpu_cores={n1:[1]}, priority={n1:0})
import threading
def run_n(model, n, loops=10):
    name=model.model_names[0]
    inp={name:{model.input_names[name][0]:nv12}}
    for _ in range(loops):
        model.run(inp)
# parallel
t0=time.perf_counter()
th0=threading.Thread(target=run_n, args=(m0,0))
th1=threading.Thread(target=run_n, args=(m1,1))
th0.start(); th1.start(); th0.join(); th1.join()
t1=time.perf_counter()
print(f'parallel 2x10 infer wall={(t1-t0)*1000:.1f}ms (~{(20/(t1-t0)):.1f} fps aggregate)')
print('m0 cores', m0.sched_params[n0].bpu_cores, 'm1 cores', m1.sched_params[n1].bpu_cores)
PY
