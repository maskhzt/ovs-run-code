#!/usr/bin/env bash
# =============================================================================
# send-flows.sh —— 读流文件，自动起 iperf3 服务端、并发打流、输出结果表
#
# 用法：
#   sudo bash send-flows.sh flows.csv           # 打流并出结果
#   sudo bash send-flows.sh flows.csv clean     # 清理残留的 iperf3 服务端
#   PROTO=udp sudo bash send-flows.sh flows.csv # 全部按 UDP 打
#
# 依赖：iperf3、python3、ovs-vsctl
# 前提：build-fattree.sh 已建好拓扑（h1~h16 存在），且能 ping 通
# =============================================================================
set -uo pipefail

FLOWFILE="${1:-flows.csv}"
PORT="${IPERF_PORT:-5201}"
DEFAULT_PROTO="${PROTO:-tcp}"
RESDIR="/tmp/ovs-flows"

die() { echo "[错误] $*" >&2; exit 1; }

# ---------------------------- 清理模式 -------------------------------------
if [[ "${2:-}" == "clean" ]]; then
  pkill -f "iperf3 -s" 2>/dev/null || true
  echo "已清理全部 iperf3 服务端"
  exit 0
fi

# ---------------------------- 前置检查 -------------------------------------
[[ -f "$FLOWFILE" ]]            || die "找不到流文件：$FLOWFILE（先用 gen-flows.sh 生成）"
command -v iperf3  >/dev/null   || die "缺少 iperf3：sudo apt install -y iperf3"
command -v python3 >/dev/null   || die "缺少 python3"
ovs-vsctl show     >/dev/null 2>&1 || die "OVS 未运行，请先 sudo ovs-ctl start"

ns_exists() { ip netns list | awk '{print $1}' | grep -qx "$1"; }

# 主机名 <-> IP 互转（约定 hN <-> 10.0.0.N）
ip_of() {
  if [[ "$1" =~ ^10\.0\.0\.[0-9]+$ ]]; then echo "$1"; else echo "10.0.0.${1#h}"; fi
}
ns_of() {
  if [[ "$1" =~ ^10\.0\.0\.([0-9]+)$ ]]; then echo "h${BASH_REMATCH[1]}"; else echo "$1"; fi
}

# ---------------------------- 准备结果目录 ---------------------------------
rm -rf "$RESDIR"; mkdir -p "$RESDIR"
: > "$RESDIR/index.txt"

# ---------------------------- 起 iperf3 服务端 -----------------------------
echo "== 启动 iperf3 服务端（端口 $PORT）=="
pkill -f "iperf3 -s" 2>/dev/null || true     # 清掉上次残留，避免端口占用
sleep 1

while IFS=', ' read -r src dst rate dur proto; do
  [[ -z "${src:-}" || "$src" == \#* ]] && continue
  ns_of "$dst"
done < "$FLOWFILE" | sort -u > "$RESDIR/dsts.txt"

while read -r h; do
  [[ -z "$h" ]] && continue
  if ns_exists "$h"; then
    ip netns exec "$h" iperf3 -s -D -p "$PORT" >/dev/null 2>&1 \
      && echo "  $h 已监听" || echo "  [警告] $h 启动失败"
  else
    echo "  [警告] 命名空间 $h 不存在，跳过"
  fi
done < "$RESDIR/dsts.txt"

sleep 1

# ---------------------------- 并发打流 -------------------------------------
echo "== 开始打流 =="
idx=0
while IFS=', ' read -r src dst rate dur proto; do
  [[ -z "${src:-}" || "$src" == \#* ]] && continue
  idx=$(( idx + 1 ))

  if ! ns_exists "$src"; then
    echo "  [跳过] 源主机 $src 不存在"
    continue
  fi

  dip=$(ip_of "$dst")
  p="${proto:-$DEFAULT_PROTO}"
  dur="${dur:-10}"

  args=(-c "$dip" -p "$PORT" -t "$dur" -b "${rate}M" -J)
  [[ "$p" == "udp" ]] && args+=(-u)      # UDP 必须 -u，且必须配 -b

  printf "  [%d] %-4s -> %-12s %5s Mbps %3ss %s\n" "$idx" "$src" "$dip" "$rate" "$dur" "$p"
  echo "${idx}|${src}|${dip}|${rate}|${dur}|${p}" >> "$RESDIR/index.txt"

  # 后台并发：每条流独立一个 json，末尾 & 是并发关键
  ip netns exec "$src" iperf3 "${args[@]}" \
      > "$RESDIR/f${idx}.json" 2> "$RESDIR/f${idx}.err" &
done < "$FLOWFILE"

wait
echo "== 全部完成，汇总结果 =="

# ---------------------------- 汇总输出 -------------------------------------
python3 - "$RESDIR" <<'PY'
import json, os, sys

d = sys.argv[1]
print("{:<6}{:<14}{:<6}{:>11}{:>13}{:>8}{:>9}".format(
      "源", "目的", "协议", "目标Mb/s", "实测Mb/s", "达成率", "丢包"))

for line in open(os.path.join(d, "index.txt")):
    n, src, dst, rate, dur, proto = line.strip().split("|")
    try:
        j = json.load(open(os.path.join(d, f"f{n}.json")))
        end = j["end"]
        if proto == "udp":
            s = end["sum"]                       # UDP 结果在 sum 里
            mbps = s["bits_per_second"] / 1e6
            loss = f'{s["lost_percent"]:.2f}%'
        else:
            s = end.get("sum_sent") or end["sum"]  # TCP 优先取 sum_sent
            mbps = s["bits_per_second"] / 1e6
            loss = "-"
        ratio = f"{mbps / float(rate) * 100:.1f}%"
        print("{:<6}{:<14}{:<6}{:>11}{:>13.2f}{:>8}{:>9}".format(
              src, dst, proto, rate, mbps, ratio, loss))
    except Exception as e:
        print("{:<6}{:<14}{:<6}{:>11}{:>13}{:>8}{:>9}  ({})".format(
              src, dst, proto, rate, "失败", "-", "-", type(e).__name__))

print(f"\n原始结果：{d}/f*.json")
print(f"失败日志：{d}/f*.err")
PY

echo
echo "查看 OVS 是否在转发："
echo "  sudo ovs-ofctl dump-ports e11"
echo "  sudo ovs-appctl dpif/dump-flows e11"
#（注：内容由AI生成）