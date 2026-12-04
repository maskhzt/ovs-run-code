#!/usr/bin/env bash
# =============================================================================
# build-fattree.sh —— 用 Open vSwitch + network namespace 搭建 k=4 的 fat-tree
#
# 规模：4 core + 8 agg + 8 edge = 20 台交换机；16 台主机（h1 ~ h16）
#       48 条链路：16 条主机链路 + 16 条 edge-agg + 16 条 agg-core
#
# 用法：
#   sudo bash build-fattree.sh          # 创建拓扑
#   sudo bash build-fattree.sh clean    # 拆除拓扑
#
# 前提：ovsdb-server / ovs-vswitchd 已启动（sudo ovs-ctl start）
# 说明：冗余链路会形成二层环路，脚本对全部网桥开启 RSTP 防环
#       收敛需要 10~30 秒，刚建完立刻 ping 可能不通，属正常
# =============================================================================
set -euo pipefail

K=4                          # 端口数；k=4 -> 4core/8agg/8edge/16host
PODS=$K                      # pod 数量 = k
AGG_PER_POD=$(( K / 2 ))     # 每个 pod 的 agg 数量
EDGE_PER_POD=$(( K / 2 ))    # 每个 pod 的 edge 数量
CORES=$(( K * K / 4 ))       # core 数量 = (k/2)^2
HOSTS_PER_EDGE=$(( K / 2 ))  # 每台 edge 挂的主机数

OVS="ovs-vsctl"

# ---------------------------- 清理 -----------------------------------------
cleanup() {
  for i in $(seq 1 $(( PODS * EDGE_PER_POD * HOSTS_PER_EDGE ))); do
    ip netns del "h$i" 2>/dev/null || true
  done
  for br in $($OVS list-br 2>/dev/null || true); do
    $OVS del-br "$br" 2>/dev/null || true
  done
}

if [[ "${1:-}" == "clean" ]]; then
  cleanup
  echo "已清理全部 fat-tree 交换机与主机"
  exit 0
fi

# ---------------------------- 前置检查 -------------------------------------
if ! $OVS show >/dev/null 2>&1; then
  echo "错误：连不上 OVS 数据库，请先启动服务：sudo ovs-ctl start" >&2
  exit 1
fi
if ! lsmod | grep -q '^openvswitch'; then
  echo "提示：内核模块未加载，尝试 modprobe openvswitch"
  modprobe openvswitch 2>/dev/null || \
    echo "警告：加载失败，将退回用户态 datapath（性能较低）"
fi

echo "== 清理旧环境 =="
cleanup

# ---------------------------- 建 20 个网桥 ---------------------------------
echo "== 创建交换机 =="
for c in $(seq 1 $CORES); do
  $OVS add-br "c$c"
  ip link set "c$c" up
done
for p in $(seq 1 $PODS); do
  for i in $(seq 1 $AGG_PER_POD); do
    $OVS add-br "a${p}${i}"
    ip link set "a${p}${i}" up
  done
  for j in $(seq 1 $EDGE_PER_POD); do
    $OVS add-br "e${p}${j}"
    ip link set "e${p}${j}" up
  done
done

# ---------------------------- 连线工具 -------------------------------------
# linkbr <网桥A> <网桥B>：用一对 veth 把两个网桥连起来
# 端口命名固定为 l-<本端>-<对端>，方便后面按名字反查 ofport 下发流表
linkbr() {
  local A=$1 B=$2
  local p1="l-${A}-${B}"
  local p2="l-${B}-${A}"
  ip link add "$p1" type veth peer name "$p2"
  ip link set "$p1" up
  ip link set "$p2" up
  $OVS add-port "$A" "$p1" >/dev/null
  $OVS add-port "$B" "$p2" >/dev/null
}

# ---------------------------- agg <-> core ---------------------------------
# 规则：第 i 个 agg 连 core 的 [(i-1)*k/2+1 .. i*k/2] 号
echo "== 连接 agg <-> core =="
for p in $(seq 1 $PODS); do
  for i in $(seq 1 $AGG_PER_POD); do
    for c in $(( (i - 1) * (K / 2) + 1 )) $(( i * (K / 2) )); do
      linkbr "a${p}${i}" "c${c}"
    done
  done
done

# ---------------------------- edge <-> agg ---------------------------------
# 规则：每台 edge 连本 pod 内全部 agg（全互联，构成冗余路径）
echo "== 连接 edge <-> agg =="
for p in $(seq 1 $PODS); do
  for j in $(seq 1 $EDGE_PER_POD); do
    for i in $(seq 1 $AGG_PER_POD); do
      linkbr "e${p}${j}" "a${p}${i}"
    done
  done
done

# ---------------------------- 主机接入 -------------------------------------
echo "== 创建主机并配置 IP =="
h=0
for p in $(seq 1 $PODS); do
  for j in $(seq 1 $EDGE_PER_POD); do
    for k in $(seq 1 $HOSTS_PER_EDGE); do
      h=$(( h + 1 ))
      ip netns add "h$h"
      ip link add "l-h${h}-e${p}${j}" type veth peer name "l-e${p}${j}-h${h}"
      ip link set "l-h${h}-e${p}${j}" netns "h$h"
      ip link set "l-e${p}${j}-h${h}" up
      $OVS add-port "e${p}${j}" "l-e${p}${j}-h${h}" >/dev/null

      ip netns exec "h$h" ip link set lo up
      ip netns exec "h$h" ip link set "l-h${h}-e${p}${j}" up
      ip netns exec "h$h" ip addr add "10.0.0.${h}/24" dev "l-h${h}-e${p}${j}"
    done
  done
done

# ---------------------------- 开 RSTP 防环 ---------------------------------
echo "== 开启 RSTP 防止广播风暴 =="
for br in $($OVS list-br); do
  $OVS set bridge "$br" rstp_enable=true
done

# ---------------------------- 汇总 -----------------------------------------
TOTAL_HOSTS=$(( PODS * EDGE_PER_POD * HOSTS_PER_EDGE ))
echo
echo "== 拓扑创建完成 =="
echo "  交换机 : $($OVS list-br | wc -l) 台"
echo "  主机   : $(ip netns list | grep -c '^h' || true) 台（h1 ~ h${TOTAL_HOSTS}）"
echo "  主机网络: 10.0.0.1 ~ 10.0.0.${TOTAL_HOSTS}，同属 10.0.0.0/24"
echo
echo "  等 10~30 秒 RSTP 收敛后验证："
echo "    sudo ip netns exec h1 ping -c 3 10.0.0.16"
echo "    sudo ovs-appctl stp/show c1"
echo
echo "  下一步：sudo bash send-flows.sh flows.csv"
echo "  拆 除 ：sudo bash build-fattree.sh clean"
#（注：内容由AI生成）