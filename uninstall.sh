#!/system/bin/sh
# uninstall.sh —— 模块卸载时执行：停止 watcher/guard 并清理状态目录
# 故意不调用 restore.sh、不还原 pref、不删除锁定标记：
#   避免覆盖安装/升级模块时把已经锁定的最高档解除或被系统默认档覆盖。
#   如需还原原始档位，请在卸载前手动执行：sh <模块目录>/tools/restore.sh
MODDIR=${0%/*}
if [ -f "$MODDIR/tools/oplus16.sh" ]; then
  sh "$MODDIR/tools/oplus16.sh" stop >/dev/null 2>&1
fi
rm -rf /data/adb/flashlight_max_default /data/local/tmp/flashlight_max
# /data/local/tmp/.flashlight_max_locked 保留：升级/重装后仍记得已手动锁定过；restore.sh 会清除
exit 0
