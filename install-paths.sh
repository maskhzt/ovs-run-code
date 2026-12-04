#!/bin/bash
# install-paths.sh —— 读 flows.csv，给每条流算出一条路径并下发流表
# 用法: sudo bash install-paths.sh flows.csv
#       sudo bash install-paths.sh clear

if [ "$1" = "clear" ]; then
  for br in $(ovs-vsctl list-br); do ovs-ofctl del-flows "$br" ip; done
  echo "已清除全部 ip 流表"
  exit 0
fi

FILE=${1:-flows.csv}
idx=0

pod()  { echo $(( ($1 - 1) / 4 + 1 )); }                          # 主机号 -> pod 号
edge() { echo $(( (($1 - 1) % 4) / 2 + 1 )); }                    # 主机号 -> pod 内 edge 号
port() { ovs-vsctl get Interface "l-$1-$2" ofport 2>/dev/null; }  # 按端口名查 ofport

while IFS=', ' read -r src dst rate dur proto; do
  [ -z "$src" ] && continue
  case "$src" in \#*) continue ;; esac

  idx=$((idx + 1))
  s=${src#h}
  d=$(echo "$dst" | sed 's/^h//; s/^10\.0\.0\.//')
  sip=10.0.0.$s
  dip=10.0.0.$d

  ps=$(pod $s)
  pd=$(pod $d)
  se="e${ps}$(edge $s)"        # 源侧 edge
  de="e${pd}$(edge $d)"        # 目的侧 edge

  if [ "$se" = "$de" ]; then
    echo "[$idx] $src -> $dst 同接一台 edge($se)，走默认转发，不装流表"
    continue
  fi

  if [ "$ps" = "$pd" ]; then
    i=$(( idx % 2 + 1 ))                       # 源侧任选一个 agg
    path="$se a${ps}${i} $de"
  else
    is=$(( idx % 2 + 1 ))                      # 源侧 agg 位置 1 或 2
    c=$(( (is - 1) * 2 + idx / 2 % 2 + 1 ))    # 该 agg 可达的两个 core 里挑一个
    id=$(( (c + 1) / 2 ))                      # 该 core 只能接对应位置的 agg
    path="$se a${ps}${is} c${c} a${pd}${id} $de"
  fi

  echo "[$idx] $src -> $dst  路径: $path"
  arr=($path)
  n=${#arr[@]}

  for ((k = 0; k < n; k++)); do
    cur=${arr[k]}
    if [ $k -eq $((n - 1)) ]; then
      outp=$(port "$cur" "h$d")                # 最后一跳：出到目的主机
    else
      outp=$(port "$cur" "${arr[k+1]}")        # 中间跳：出到下一台交换机
    fi

    if [ $k -eq 0 ]; then
      inp=$(port "$cur" "h$s")                 # 第一跳：从源主机进来
      ovs-ofctl add-flow "$cur" \
        "priority=200,ip,in_port=$inp,nw_src=$sip,nw_dst=$dip,actions=output:$outp"
    else
      ovs-ofctl add-flow "$cur" \
        "priority=200,ip,nw_src=$sip,nw_dst=$dip,actions=output:$outp"
    fi
    echo "      $cur  出端口 $outp"
  done
done < "$FILE"

echo
echo "下发完成。NORMAL 流保留，所以 ARP 和反向流量照常通。"
echo "验证: sudo ovs-ofctl dump-flows c1 | grep 10.0.0."
#（注：内容由AI生成）