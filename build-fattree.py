#!/usr/bin/env python3
# build-fattree.py —— 用 OVS + netns 搭 k=4 fat-tree
#   20 台交换机（4 core + 8 agg + 8 edge）+ 16 台主机 + 48 条链路
# 用法: sudo python3 build-fattree.py         # 创建
#       sudo python3 build-fattree.py clean   # 拆除

import subprocess
import sys

K = 4
PODS = K               # 4 个 pod
AGG = K // 2           # 每 pod 2 个 agg
EDGE = K // 2          # 每 pod 2 个 edge
CORES = K * K // 4     # 4 个 core
HPE = K // 2           # 每台 edge 挂 2 台主机


def run(cmd):
    subprocess.run(cmd, shell=True)


def bridges():
    r = subprocess.run("ovs-vsctl list-br", shell=True,
                       capture_output=True, text=True)
    return r.stdout.split()


def cleanup():
    for i in range(1, PODS * EDGE * HPE + 1):
        run(f"ip netns del h{i} 2>/dev/null")
    for br in bridges():
        run(f"ovs-vsctl del-br {br} 2>/dev/null")


def linkbr(a, b):
    """用一对 veth 把两个网桥连起来，端口命名 l-<本端>-<对端>"""
    run(f"ip link add l-{a}-{b} type veth peer name l-{b}-{a}")
    run(f"ip link set l-{a}-{b} up")
    run(f"ip link set l-{b}-{a} up")
    run(f"ovs-vsctl add-port {a} l-{a}-{b}")
    run(f"ovs-vsctl add-port {b} l-{b}-{a}")


if len(sys.argv) > 1 and sys.argv[1] == "clean":
    cleanup()
    print("已清理全部交换机与主机")
    sys.exit()

print("== 清理旧环境 ==")
cleanup()

print("== 创建 20 台交换机 ==")
for c in range(1, CORES + 1):
    run(f"ovs-vsctl add-br c{c}")
    run(f"ip link set c{c} up")
for p in range(1, PODS + 1):
    for i in range(1, AGG + 1):
        run(f"ovs-vsctl add-br a{p}{i}")
        run(f"ip link set a{p}{i} up")
    for j in range(1, EDGE + 1):
        run(f"ovs-vsctl add-br e{p}{j}")
        run(f"ip link set e{p}{j} up")

print("== 连接 agg <-> core ==")
# 第 i 个 agg 连 core 的 [(i-1)*k/2+1 .. i*k/2] 号
for p in range(1, PODS + 1):
    for i in range(1, AGG + 1):
        for c in range((i - 1) * (K // 2) + 1, i * (K // 2) + 1):
            linkbr(f"a{p}{i}", f"c{c}")

print("== 连接 edge <-> agg ==")
# 每台 edge 连本 pod 内全部 agg
for p in range(1, PODS + 1):
    for j in range(1, EDGE + 1):
        for i in range(1, AGG + 1):
            linkbr(f"e{p}{j}", f"a{p}{i}")

print("== 创建 16 台主机并配 IP ==")
h = 0
for p in range(1, PODS + 1):
    for j in range(1, EDGE + 1):
        for _ in range(HPE):
            h += 1
            run(f"ip netns add h{h}")
            run(f"ip link add l-h{h}-e{p}{j} type veth peer name l-e{p}{j}-h{h}")
            run(f"ip link set l-h{h}-e{p}{j} netns h{h}")
            run(f"ip link set l-e{p}{j}-h{h} up")
            run(f"ovs-vsctl add-port e{p}{j} l-e{p}{j}-h{h}")
            run(f"ip netns exec h{h} ip link set lo up")
            run(f"ip netns exec h{h} ip link set l-h{h}-e{p}{j} up")
            run(f"ip netns exec h{h} ip addr add 10.0.0.{h}/24 dev l-h{h}-e{p}{j}")

print("== 开启 RSTP 防止广播风暴 ==")
for br in bridges():
    run(f"ovs-vsctl set bridge {br} rstp_enable=true")

total = PODS * EDGE * HPE
print(f"""
== 拓扑创建完成 ==
  交换机 : {len(bridges())} 台
  主机   : {total} 台（h1 ~ h{total}），同属 10.0.0.0/24

  等 10~30 秒 RSTP 收敛后验证：
    sudo ip netns exec h1 ping -c 3 10.0.0.{total}
    sudo ovs-appctl stp/show c1
""")
#（注：内容由AI生成）