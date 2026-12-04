#!/usr/bin/env python3
# send-flows.py —— 读 flows.csv，起 iperf3 服务端，并发打流，输出结果表
# 用法: sudo python3 send-flows.py flows.csv
#       sudo python3 send-flows.py flows.csv clean

import json
import os
import subprocess
import sys
import time

# 不是 root 就自动用 sudo 重新执行
if os.geteuid() != 0:
    os.execvp("sudo", ["sudo", sys.executable] + sys.argv)

PORT = 5201
RES = os.path.join(os.getcwd(), "results")   # 结果放在当前目录下的 results 文件夹

flow_file = sys.argv[1] if len(sys.argv) > 1 else "flows.csv"

# ---------------------------------------------- clean 模式
if len(sys.argv) > 2 and sys.argv[2] == "clean":
    subprocess.run("pkill -f 'iperf3 -s'", shell=True)
    print("已清理全部 iperf3 服务端")
    sys.exit()


def host_no(x):
    x = x.strip()
    return int(x[1:]) if x.startswith("h") else int(x.split(".")[-1])


# ---------------------------------------------- 读流文件
flows = []
for line in open(flow_file):
    f = line.replace(",", " ").split()
    if not f or f[0].startswith("#"):
        continue
    src = f[0]
    d = host_no(f[1])
    rate = int(float(f[2])) if len(f) > 2 else 10
    dur = int(float(f[3])) if len(f) > 3 else 10
    proto = f[4] if len(f) > 4 else "tcp"
    flows.append((src, d, rate, dur, proto))

# ---------------------------------------------- 起服务端
os.makedirs(RES, exist_ok=True)      # results 不存在就自动创建

# 清掉上一次运行留下的结果文件，避免和这次混在一起
for name in os.listdir(RES):
    if name.startswith("f") and name.endswith((".json", ".err")):
        os.remove(os.path.join(RES, name))

subprocess.run("pkill -f 'iperf3 -s'", shell=True)
time.sleep(1)

dsts = sorted({f"h{d}" for _, d, *_ in flows})
print(f"== 启动 iperf3 服务端（{len(dsts)} 台）==")
for ns in dsts:
    subprocess.run(f"ip netns exec {ns} iperf3 -s -D -p {PORT}",
                   shell=True, capture_output=True)
    print(f"  {ns} 已监听 {PORT}")

time.sleep(1)

# ---------------------------------------------- 并发打流
print("== 开始打流 ==")
procs = []
for i, (src, d, rate, dur, proto) in enumerate(flows, 1):
    dip = f"10.0.0.{d}"
    cmd = (f"ip netns exec {src} iperf3 -c {dip} -p {PORT} "
           f"-t {dur} -b {rate}M -J")
    if proto == "udp":
        cmd += " -u"

    print(f"  [{i}] {src} -> {dip}  {rate}Mbps {dur}s {proto}")
    procs.append(subprocess.Popen(
        cmd, shell=True,
        stdout=open(f"{RES}/f{i}.json", "w"),
        stderr=open(f"{RES}/f{i}.err", "w")))

for p in procs:
    p.wait()

# ---------------------------------------------- 汇总
print("\n" + f"{'源':<6}{'目的':<14}{'协议':<6}"
      f"{'目标Mbps':>10}{'实测Mbps':>12}{'达成率':>8}{'丢包':>8}")

for i, (src, d, rate, dur, proto) in enumerate(flows, 1):
    dip = f"10.0.0.{d}"
    try:
        end = json.load(open(f"{RES}/f{i}.json"))["end"]
        if proto == "udp":
            s = end["sum"]                      # UDP 结果在 sum
            loss = f'{s["lost_percent"]:.2f}%'
        else:
            s = end.get("sum_sent") or end["sum"]
            loss = "-"
        mbps = s["bits_per_second"] / 1e6
        print(f"{src:<6}{dip:<14}{proto:<6}{rate:>10}{mbps:>12.2f}"
              f"{mbps / rate * 100:>7.1f}%{loss:>8}")
    except Exception:
        print(f"{src:<6}{dip:<14}{proto:<6}{rate:>10}{'失败':>12}")

# 用 sudo 跑时把 results 目录和里面的文件属主改回原用户
uid, gid = os.environ.get("SUDO_UID"), os.environ.get("SUDO_GID")
if uid and gid:
    u, g = int(uid), int(gid)
    os.chown(RES, u, g)
    for name in os.listdir(RES):
        os.chown(os.path.join(RES, name), u, g)

print(f"\n结果目录: {RES}")
print(f"  f*.json  <- iperf3 原始输出")
print(f"  f*.err   <- 失败时的错误信息")
#（注：内容由AI生成）