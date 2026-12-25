#!/system/bin/sh
# probe.sh —— 在目标设备上定位"手电筒亮度档位"真实存储位置
# 用法:
#   sh probe.sh info      查看设备信息、疑似键、模块配置
#   sh probe.sh snapshot  记录基线（期间暂停模块锁定循环）
#   sh probe.sh diff      与基线对比（结束后自动恢复锁定循环）

MODDIR=$(cd "${0%/*}/.." && pwd)
. "$MODDIR/tools/common.sh"
load_conf
mkdir -p "$DATA"
chmod 700 "$DATA"

BEFORE=$DATA/probe.before
AFTER=$DATA/probe.after

dump_all() {
  for ns in system secure global; do
    settings list "$ns" 2>/dev/null | sed "s/^/$ns|/"
  done
  getprop 2>/dev/null | sed 's/^/prop|/'
}

case "$1" in
  info)
    echo "== 设备 =="
    echo "机型     : $(getprop ro.product.model)"
    echo "ColorOS  : $(getprop ro.build.version.oplusrom)$(getprop ro.build.version.opporom)"
    echo "版本号   : $(getprop ro.build.display.id)"
    echo "Android  : $(getprop ro.build.version.release) (SDK $(getprop ro.build.version.sdk))"
    echo
    echo "== 名称含 flash/torch 的设置项 =="
    for ns in system secure global; do
      settings list "$ns" 2>/dev/null | grep -iE 'flash|torch' | sed "s/^/[$ns] /"
    done
    echo
    echo "== 模块配置 =="
    echo "固定最高档=$TARGET_VALUE  LOCK=$LOCK  AUTO_DISCOVER=$AUTO_DISCOVER"
    if [ -f "$STATE_KEYS" ]; then
      echo "已解析键:"
      sed 's/^/  /' "$STATE_KEYS"
    fi
    ;;
  snapshot)
    touch "$PAUSE"
    dump_all > "$BEFORE"
    echo "基线已记录（$(wc -l < "$BEFORE") 行），锁定循环已暂停。"
    echo "接下来：打开手电筒 → 长按控制中心手电筒图标 → 亮度拖到最高；再拖到最低（可选）。"
    echo "完成后执行： sh $MODDIR/tools/probe.sh diff"
    ;;
  diff)
    dump_all > "$AFTER"
    rm -f "$PAUSE"
    grep -v '^prop|' "$BEFORE" | sort > "$BEFORE.sorted"
    grep -v '^prop|' "$AFTER"  | sort > "$AFTER.sorted"
    echo "== 与基线相比发生变化的设置项 =="
    diff "$BEFORE.sorted" "$AFTER.sorted" | grep -E '^[<>]' | sed 's/^/  /' || echo "  （无）"
    echo
    echo "== 变化项中 flash/torch 键的数值变化（同一键 旧值 -> 新值） =="
    diff "$BEFORE.sorted" "$AFTER.sorted" | awk '
      /^</ {
        rest = substr($0, 3); ns = rest; sub(/\|.*/, "", ns)
        kv = rest; sub(/^[^|]*\|/, "", kv)
        k = kv; sub(/=.*/, "", k); v = kv; sub(/^[^=]*=/, "", v)
        if (tolower(k) ~ /flash|torch/) old[ns "|" k] = v
      }
      /^>/ {
        rest = substr($0, 3); ns = rest; sub(/\|.*/, "", ns)
        kv = rest; sub(/^[^|]*\|/, "", kv)
        k = kv; sub(/=.*/, "", k); v = kv; sub(/^[^=]*=/, "", v)
        if (tolower(k) ~ /flash|torch/) neu[ns "|" k] = v
      }
      END {
        hit = 0
        for (x in old) if (x in neu && old[x] != neu[x]) { printf "  %s : %s -> %s\n", x, old[x], neu[x]; hit = 1 }
        if (!hit) print "  （无；若上方也无 flash/torch 变化项，说明该版本档位不在 Settings 中）"
      }'
    echo
    echo "把上面出现的键名填入 $CONF 的 KEYS_SYSTEM / KEYS_SECURE / KEYS_GLOBAL（旧引擎按键名定位用，目标固定为最高档 4）。"
    ;;
  *)
    echo "用法: sh $0 {info|snapshot|diff}"
    ;;
esac
