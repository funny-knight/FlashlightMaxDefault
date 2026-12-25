#!/system/bin/sh
# action.sh —— KernelSU 模块"操作"按钮：打印状态并确保开灯拉高守护运行
MODDIR=${0%/*}
. "$MODDIR/tools/common.sh"
load_conf

sdk=$(getprop ro.build.version.sdk)
case "$sdk" in ''|*[!0-9]*) sdk=0 ;; esac
echo "机型: $(getprop ro.product.model)   ColorOS: $(getprop ro.build.version.oplusrom)   Android SDK: $sdk"
echo "MODE=$MODE  LOCK=$LOCK  POLL_INTERVAL=${POLL_INTERVAL}s"

if [ "$(detect_engine)" = oplus16 ]; then
  . "$MODDIR/tools/oplus16.sh"
  status_oplus16
  if [ -e "$DATA/disabled" ] || [ -e "$O16_STATE/disabled" ]; then
    echo "模块已停用；重新启用：删除 disabled 标记后重启并重新执行 tools/autoroot.sh"
  else
    apply_once "action"
    ensure_watch
    ensure_guard
    echo "已启用：打开手电筒会自动切到最高档（${O16_MAX:-4}）；亮灯后手动调低不会被拉回。"
    echo "如需停止自动拉高，执行 tools/restore.sh（临时 root 重新启用请执行 tools/autoroot.sh）"
  fi
else
  echo "状态: $([ -e "$DISABLED" ] && echo 已停用 || echo 启用)   固定最高档=$TARGET_VALUE   AUTO_DISCOVER=$AUTO_DISCOVER"
  echo "--- 候选键与当前值 ---"
  if [ -f "$STATE_KEYS" ] && [ -s "$STATE_KEYS" ]; then
    while IFS=: read -r ns key mode; do
      [ -n "$ns" ] || continue
      cur=$(settings get "$ns" "$key" 2>/dev/null)
      [ "$cur" = "$TARGET_VALUE" ] && echo "$ns/$key ($mode) = $cur  [OK]" || echo "$ns/$key ($mode) = $cur  [!=最高档]"
    done < "$STATE_KEYS"
  else
    echo "尚未解析到任何键"
  fi
  [ -e "$DISABLED" ] || apply_all "action"
fi
echo "--- 最近日志 ---"
tail -n 12 "$LOG" 2>/dev/null
