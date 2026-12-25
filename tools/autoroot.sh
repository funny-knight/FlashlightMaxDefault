#!/system/bin/sh
# autoroot.sh —— 临时 root 提权成功后的唯一幂等入口
# 用法（root）: sh <模块目录>/tools/autoroot.sh
# 作用：幂等确保开灯拉高守护（TorchHold）与 watcher/guard 存活；不改写 pref、不持续锁档。
# 行为：开灯瞬间切到最高档 4；亮灯后手动调低保持不动。
MODDIR=$(cd "${0%/*}/.." && pwd)
. "$MODDIR/tools/common.sh"
. "$MODDIR/tools/oplus16.sh"

if [ "$(id -u)" != "0" ]; then
  echo "! 需要 root (uid 0) 执行，当前 uid=$(id -u)"
  exit 1
fi
if [ -e "$DATA/disabled" ] || [ -e "$O16_STATE/disabled" ]; then
  echo "模块已停用（disabled）。启用：删除 $O16_STATE/disabled 与 $DATA/disabled 后重新执行本脚本"
  exit 0
fi
mkdir -p "$O16_STATE" 2>/dev/null
chmod 700 "$O16_STATE" 2>/dev/null

# 并发保护：mkdir 原子锁（v1.5.2 起不依赖 flock；部分 ColorOS/toybox 的 flock fd 报 EBADF）
_ar_cleanup() {
  lock_release "$O16_STATE/apply.lock.d"
}
rm -f "$O16_STATE/apply.lock" 2>/dev/null    # 清理旧版 flock 残留文件
if ! lock_try_acquire "$O16_STATE/apply.lock.d" "autoroot.sh"; then
  echo "另一个实例正在应用，watcher/guard 会继续守护锁定档位"
  exit 0
fi
trap '_ar_cleanup' 0 2>/dev/null

apply_once "autoroot"
ensure_watch
ensure_guard

# 等 watcher/guard 写出 pid（最多 2 秒），使输出里的状态准确
_i=0
while { [ ! -s "$O16_STATE/watch.pid" ] || [ ! -s "$O16_STATE/guard.pid" ]; } && [ "$_i" -lt 20 ]; do
  sleep 0.1
  _i=$((_i + 1))
done

_p=$(find_pref); [ -n "$_p" ] || _p=$O16_PREF
_cur=$(pref_value "$_p")
_wpid=$(cat "$O16_STATE/watch.pid" 2>/dev/null || echo 无)
_gpid=$(cat "$O16_STATE/guard.pid" 2>/dev/null || echo 无)
_hp=$(torch_helper_pid 2>/dev/null || echo 无)
echo "done: 开灯自动切最高档已就绪（目标=$O16_MAX TorchHold=$_hp watcher=$_wpid guard=$_gpid）；手动调低不会被拉回，当前磁盘 pref=$_cur（不强制改写）"
exit 0
