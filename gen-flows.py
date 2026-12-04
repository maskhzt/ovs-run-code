#!/usr/bin/env python3
# gen-flows.py —— 生成流量需求文件 flows.csv
# 用法: python3 gen-flows.py [流条数] [主机数] [输出文件]

import random
import sys

num = int(sys.argv[1]) if len(sys.argv) > 1 else 8
hosts = int(sys.argv[2]) if len(sys.argv) > 2 else 16
out = sys.argv[3] if len(sys.argv) > 3 else "flows.csv"

RATES = [10, 20, 30, 50, 100]   # 带宽档位 Mbps
DUR = 20                        # 每条流持续秒数

# 所有合法的 (源, 目) 主机对，打乱后取前 num 条
pairs = [(s, d) for s in range(1, hosts + 1)
         for d in range(1, hosts + 1) if s != d]
random.shuffle(pairs)

lines = [
    "# 自动生成的流量需求文件",
    f"# 主机规模: h1 ~ h{hosts}，对应 10.0.0.1 ~ 10.0.0.{hosts}",
    "# 字段: 源主机 目的IP 速率Mbps 时长s 协议",
]

for s, d in pairs[:num]:
    rate = random.choice(RATES)
    proto = "udp" if random.random() < 0.2 else "tcp"
    lines.append(f"h{s} 10.0.0.{d} {rate} {DUR} {proto}")

with open(out, "w") as f:
    f.write("\n".join(lines) + "\n")

print(f"已生成 {out}（{num} 条流，主机 h1~h{hosts}）")
print("\n".join(lines))
#（注：内容由AI生成）