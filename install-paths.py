#!/usr/bin/env python3
# install-paths.py —— 读 flows.csv，给每条流算路径并下发流表
# 用法: sudo python3 install-paths.py flows.csv
#       sudo python3 install-paths.py clear

import subprocess
import sys


def ofport(sw, peer):
    """按端口名 l-<本端>-<对端> 反查 OpenFlow 端口号"""
    r = subprocess.run(f"ovs-vsctl get Interface l-{sw}-{peer} ofport",
                       shell=True, capture_output=True, text=True)
    return r.stdout.strip()


def add(sw, rule):
    subprocess.run(f'ovs-ofctl add-flow {sw} "{rule}"', shell=True)


def host_no(x):
    """h5 / 10.0.0.5 -> 5"""
    x = x.strip()
    return int(x[1:]) if x.startswith("h") else int(x.split(".")[-1])


def pod(h):
    return (h - 1) // 4 + 1


def edge_no(h):
    return ((h - 1) % 4) // 2 + 1


# ------------------------------------------------ clear 模式
if len(sys.argv) > 1 and sys.argv[1] == "clear":
    brs = subprocess.run("ovs-vsctl list-br", shell=True,
                         capture_output=True, text=True).stdout.split()
    for br in brs:
        subprocess.run(f"ovs-ofctl del-flows {br} ip", shell=True)
    print("已清除全部 ip 流表")
    sys.exit()

path_file = sys.argv[1] if len(sys.argv) > 1 else "flows.csv"

# ------------------------------------------------ 主流程
idx = 0
for line in open(path_file):
    f = line.replace(",", " ").split()
    if not f or f[0].startswith("#"):
        continue

    idx += 1
    src, dst = f[0], f[1]
    s, d = host_no(src), host_no(dst)
    sip, dip = f"10.0.0.{s}", f"10.0.0.{d}"

    ps, pd = pod(s), pod(d)
    se = f"e{ps}{edge_no(s)}"      # 源侧 edge
    de = f"e{pd}{edge_no(d)}"      # 目的侧 edge

    if se == de:
        print(f"[{idx}] {src} -> {dst} 同接 {se}，走默认转发")
        continue

    if ps == pd:
        i = idx % 2 + 1                       # 同 pod：任挑一个 agg
        path = [se, f"a{ps}{i}", de]
    else:
        is_ = idx % 2 + 1                     # 源侧 agg 位置 1 或 2
        c = (is_ - 1) * 2 + (idx // 2) % 2 + 1  # 该 agg 可达的两个 core 里挑一个
        id_ = (c + 1) // 2                    # 该 core 只能接对应位置的 agg
        path = [se, f"a{ps}{is_}", f"c{c}", f"a{pd}{id_}", de]

    print(f"[{idx}] {src} -> {dst}  路径: {' '.join(path)}")

    n = len(path)
    for k in range(n):
        cur = path[k]
        nxt = f"h{d}" if k == n - 1 else path[k + 1]
        outp = ofport(cur, nxt)

        if k == 0:
            inp = ofport(cur, f"h{s}")
            rule = (f"priority=200,ip,in_port={inp},"
                    f"nw_src={sip},nw_dst={dip},actions=output:{outp}")
        else:
            rule = (f"priority=200,ip,"
                    f"nw_src={sip},nw_dst={dip},actions=output:{outp}")

        add(cur, rule)
        print(f"      {cur} 出端口 {outp}")

print("\n下发完成。NORMAL 流保留，ARP 和反向流量照常通。")
#（注：内容由AI生成）