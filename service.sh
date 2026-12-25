#!/system/bin/sh
# service.sh —— 持久 KernelSU 下的开机入口（临时 root 场景不会执行，由 tools/autoroot.sh 负责）
MODDIR=${0%/*}
. "$MODDIR/tools/common.sh"
load_conf

[ -e "$DISABLED" ] && exit 0

mkdir -p "$DATA"
chmod 700 "$DATA"
sdk=$(getprop ro.build.version.sdk)
case "$sdk" in ''|*[!0-9]*) sdk=0 ;; esac
log "service 启动: model=$(getprop ro.product.model) rom=$(getprop ro.build.version.oplusrom) sdk=$sdk build=$(getprop ro.build.display.id) mode=$MODE lock=$LOCK"

# 1) 等待系统启动完成
i=0
while [ "$(getprop sys.boot_completed)" != "1" ] && [ "$i" -lt 300 ]; do
  sleep 1
  i=$((i + 1))
done
if [ "$(getprop sys.boot_completed)" != "1" ]; then
  log "等待 boot_completed 超时，放弃本次执行"
  exit 0
fi
sleep 8

# 2) 分支：ColorOS 16 (SDK >= 36) 走 SystemUI 记忆档位引擎；13-15 走原 Settings 路径
mode=$(detect_engine)

if [ "$mode" = oplus16 ]; then
  . "$MODDIR/tools/oplus16.sh"
  apply_once "boot"
  ensure_watch
  ensure_guard
  _p=$(find_pref)
  log "oplus16 分支完成: 开灯目标档=$O16_MAX（不持续锁档） watcher=$(cat "$O16_STATE/watch.pid" 2>/dev/null || echo 无) guard=$(cat "$O16_STATE/guard.pid" 2>/dev/null || echo 无)"
  exit 0
fi

try=0
resolve_keys
while [ "$try" -lt 6 ]; do
  ready=0
  if [ -s "$STATE_KEYS" ]; then
    while IFS=: read -r ns key mode; do
      [ -n "$ns" ] || continue
      v=$(settings get "$ns" "$key" 2>/dev/null)
      [ -n "$v" ] && [ "$v" != "null" ] && { ready=1; break; }
    done < "$STATE_KEYS"
  fi
  [ "$ready" = 1 ] && break
  try=$((try + 1))
  sleep 5
  [ "$AUTO_DISCOVER" = 1 ] && resolve_keys
done
log "解析到候选键 $(grep -c . "$STATE_KEYS" 2>/dev/null) 个（就绪重试 $try 次）"
apply_all "boot"
if [ "$LOCK" = 1 ]; then
  watch_loop
fi
exit 0
