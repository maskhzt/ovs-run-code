#!/usr/bin/env bash
# =============================================================================
# gen-flows.sh —— 生成"流量需求文件" flows.csv
#
# 这个文件描述的是"网络要承载哪些流"，OVS 不认识它，
# 它只是给后面的 send-flows.sh 读的输入。
#
# 用法：
#   bash gen-flows.sh [流条数] [主机数] [输出文件]
#   bash gen-flows.sh 8 16 flows.csv      # 16 台主机，随机生成 8 条流
#
# 输出格式（空格分隔，也兼容逗号）：
#   源主机   目的IP        速率Mbps  时长s  协议
#   h3       10.0.0.11     30        20     tcp
# =============================================================================
set -euo pipefail

NUM=${1:-8}            # 生成多少条流
HOSTS=${2:-16}         # 主机规模（h1 ~ hN）
OUT=${3:-flows.csv}    # 输出文件名

RATES=(10 20 30 50 100)    # 候选带宽档位（Mbps）
DUR=20                     # 每条流持续秒数

# 参数合法性检查
[[ "$NUM"   =~ ^[0-9]+$ ]] || { echo "流条数必须是数字" >&2; exit 1; }
[[ "$HOSTS" =~ ^[0-9]+$ ]] || { echo "主机数必须是数字" >&2; exit 1; }
(( HOSTS >= 2 )) || { echo "主机数至少为 2" >&2; exit 1; }
(( NUM <= HOSTS * (HOSTS - 1) )) || { echo "流条数超过可用主机对数量" >&2; exit 1; }

{
  echo "# 自动生成的流量需求文件"
  echo "# 生成时间 : $(date '+%Y-%m-%d %H:%M:%S')"
  echo "# 主机规模 : h1 ~ h${HOSTS}（对应 IP 10.0.0.1 ~ 10.0.0.${HOSTS}）"
  echo "# 字段顺序 : 源主机  目的IP  速率Mbps  时长s  协议"
  echo "#"

  declare -A seen        # 记录已用过的 (源,目的) 组合，避免重复
  n=0
  while (( n < NUM )); do
    s=$(( RANDOM % HOSTS + 1 ))      # 随机源主机号
    d=$(( RANDOM % HOSTS + 1 ))      # 随机目的主机号

    if (( s == d )); then continue; fi          # 自己发给自己没有意义

    key="${s}-${d}"
    if [[ -n "${seen[$key]:-}" ]]; then continue; fi   # 该主机对已用过
    seen[$key]=1

    r=${RATES[RANDOM % ${#RATES[@]}]}           # 随机选一个带宽档位

    proto="tcp"
    if (( RANDOM % 10 < 2 )); then proto="udp"; fi   # 约 20% 概率生成 UDP 流

    printf "h%-4s 10.0.0.%-4s %-4s %-4s %s\n" "$s" "$d" "$r" "$DUR" "$proto"
    n=$(( n + 1 ))
  done
} > "$OUT"

echo "已生成：$OUT"
echo "  流条数：$NUM"
echo "  主机数：$HOSTS"
echo "---------------- 文件内容 ----------------"
cat "$OUT"
echo "------------------------------------------"
echo "下一步：sudo bash build-fattree.sh   （先建网络）"
echo "然后  ：sudo bash send-flows.sh $OUT （再打流）"
#（注：内容由AI生成）