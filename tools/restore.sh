#!/system/bin/sh
# restore.sh —— 手动恢复/停用：还原原始档位、解除锁定、停止 watcher/guard
# 注意：只有本脚本会解除锁定；模块卸载/升级不会自动解除。
MODDIR=$(cd "${0%/*}/.." && pwd)
. "$MODDIR/tools/common.sh"
load_conf
mkdir -p "$DATA"
chmod 700 "$DATA"

touch "$DISABLED"

if [ "$(detect_engine)" = oplus16 ]; then
  . "$MODDIR/tools/oplus16.sh"
  restore_oplus16
fi

if [ -f "$ORIG" ]; then
  while IFS='|' read -r ns k v; do
    case "$ns" in system|secure|global) ;; *) continue ;; esac
    if [ -n "$k" ] && [ -n "$v" ] && [ "$v" != "null" ]; then
      settings put "$ns" "$k" "$v" 2>/dev/null && echo "已恢复 $ns/$k = $v"
    fi
  done < "$ORIG"
  rm -f "$ORIG"
fi
rm -f "$STATE_KEYS" "$PAUSE"
echo "模块已停用并解除锁定（$DISABLED）。重新启用：删除 $DISABLED 与 /data/local/tmp/flashlight_max/disabled 后重启，重新提权后执行 tools/autoroot.sh；若档位已被还原为低档，需再手动调到最高档一次"
