#!/system/bin/sh
# oplus16.sh —— ColorOS 16 手电筒最高档永久锁定引擎（Android 16 / SDK 36）
#
# 机制：SystemUI 用 SharedPreferences 文件
#   /data/user_de/0/com.android.systemui/shared_prefs/memory_flashlight_level.xml
#   的 key_memory_flashlight_level 记忆档位（默认 2，最高 4），只在初始化时读入内存，
#   开灯优先使用它。SystemUI 自身在手电筒开启一段时间（约 5 分钟）后会把内存记忆档位复位，
#   随后滑块/界面可能把默认档 2 写回 pref，因此必须由外部持续守护。
#
# 永久锁定策略（不设重启次数上限、不会自动解除）：
# v1.7.0 行为：不再要求手动锁定、不再改写或守护磁盘 pref，也不再持续锁档；
# 由 TorchHold 监听 CameraManager 开灯事件，开灯瞬间立即切到最高档 4，之后手动调低保持不动。
# watcher/guard 仅负责 TorchHold 与 watcher 的存活守护；restore.sh 用于停用并还原旧版遗留 pref.orig。
#
# 用法：sh oplus16.sh {apply|watch|ensure-watch|guard|status|restore|stop}

if [ -z "${MODDIR:-}" ]; then
  MODDIR=$(cd "${0%/*}/.." && pwd)
fi
[ -n "${DATA:-}" ] || . "$MODDIR/tools/common.sh"
load_conf

O16_PREF_DIR=/data/user_de/0/com.android.systemui/shared_prefs
O16_PREF=$O16_PREF_DIR/memory_flashlight_level.xml
O16_KEY=key_memory_flashlight_level
O16_MAX=${OPLUS16_MAX_LEVEL:-4}
O16_STATE=/data/local/tmp/flashlight_max
O16_LOCKED=$O16_STATE/locked
O16_LOCKED2=$DATA/locked
O16_LOCKED3=/data/local/tmp/.flashlight_max_locked
O16_PENDING=$O16_STATE/pending_reload
O16_FAIL=$O16_STATE/fail.count
O16_LAST=$O16_STATE/last_reload
# 安全护栏（v1.5.1）：防止在开机关键期/关机重启期/异常高频时结束 SystemUI
BOOT_SETTLE_SECONDS=${BOOT_SETTLE_SECONDS:-120}
KILL_WINDOW=${KILL_WINDOW:-600}
MAX_KILLS_PER_WINDOW=${MAX_KILLS_PER_WINDOW:-4}
O16_SEEN=$O16_STATE/seen.boot
O16_KILLS=$O16_STATE/kills
O16_WATCH_LOCK=$O16_STATE/watch.lock.d
O16_GUARD_LOCK=$O16_STATE/guard.lock.d
# v1.6.1：TorchHold 守护（事件驱动：CameraManager.registerTorchCallback 回调即时拉回 + torch.cmd 令牌兜底）
O16_HELPER_DEX=${MODDIR:-}/tools/TorchHold.dex
O16_TORCH_CMD=$O16_STATE/torch.cmd
O16_TORCH_ACK=$O16_STATE/torch.ack
O16_TORCH_PID=$O16_STATE/torch.pid
O16_TORCH_TOKEN=$O16_STATE/torch.token
O16_TORCH_STATE=$O16_STATE/torch.state
O16_TORCH_CAM=${TORCH_CAMERA_ID:-0}

boot_id() {
  tr -d '-' < /proc/sys/kernel/random/boot_id 2>/dev/null
}

now_epoch() {
  _t=$(date +%s 2>/dev/null)
  case "$_t" in ''|*[!0-9]*) _t=$(cut -d. -f1 /proc/uptime 2>/dev/null) ;; esac
  case "$_t" in ''|*[!0-9]*) _t=0 ;; esac
  echo "$_t"
}

find_pref() {
  if [ -f "$O16_PREF" ]; then
    echo "$O16_PREF"; return 0
  fi
  for c in \
    /data/user_de/0/com.android.systemui/files/UserFileManager/memory_flashlight_level.xml \
    /data/system/users/0/shared_prefs/memory_flashlight_level.xml; do
    [ -f "$c" ] && { echo "$c"; return 0; }
  done
  p=$(find /data/user_de/0/com.android.systemui /data/system/users -maxdepth 4 \
        -name 'memory_flashlight_level.xml' 2>/dev/null | head -n 1)
  [ -n "$p" ] && echo "$p"
  return 0
}

pref_value() {
  [ -f "$1" ] || return 0
  _pv_found=""
  while IFS= read -r _pv_line || [ -n "$_pv_line" ]; do
    case "$_pv_line" in
      *"name=\"$O16_KEY\""*)
        _pv_rest=${_pv_line#*value=\"}
        [ "$_pv_rest" = "$_pv_line" ] && continue
        _pv_v=${_pv_rest%%\"*}
        case "$_pv_v" in ''|*[!0-9]*) continue ;; esac
        _pv_found=$_pv_v
        break
        ;;
    esac
  done < "$1" 2>/dev/null
  [ -n "$_pv_found" ] && printf '%s\n' "$_pv_found"
  return 0
}

# ---------- 锁定标记（三处互为备份，任一存在即视为已锁定；不会自动清除） ----------
is_locked_oplus16() {
  [ -f "$O16_LOCKED" ] || [ -f "$O16_LOCKED2" ] || [ -f "$O16_LOCKED3" ]
}

mark_locked_oplus16() {
  mkdir -p "$O16_STATE" 2>/dev/null
  : > "$O16_LOCKED" 2>/dev/null
  if [ -d "${O16_LOCKED2%/*}" ] || mkdir -p "${O16_LOCKED2%/*}" 2>/dev/null; then
    : > "$O16_LOCKED2" 2>/dev/null
  fi
  : > "$O16_LOCKED3" 2>/dev/null
}

clear_locked_oplus16() {
  rm -f "$O16_LOCKED" "$O16_LOCKED2" "$O16_LOCKED3"
}

# 任一锁定标记存在即视为已锁定；若三处备份缺了某个则自动补齐（v1.5.3）
ensure_locked_oplus16() {
  if is_locked_oplus16; then
    if [ ! -f "$O16_LOCKED" ] || [ ! -f "$O16_LOCKED2" ] || [ ! -f "$O16_LOCKED3" ]; then
      mark_locked_oplus16
    fi
  fi
}

sysui_pids() {
  pidof com.android.systemui 2>/dev/null
}




# ---------- v1.6.0：不重启 SystemUI 的原地拉回（TorchHold） ----------
# 一次 dumpsys 同时读取：_TD_EN=mFlashlightEnabled(true/false)、_TD_LEVEL=mFlashlightLevel、
# _TD_MEM=memoryFlashLightLevel（内存记忆档位）。
torch_read_state() {
  # 单次 dumpsys 流式解析并“找齐 3 个字段就提前退出”：dumpsys 约 4.7MB，字段在 ~51KB 处，
  # 提前退出可避免读完/正则处理后面几 MB（实测 0.05s，旧写法 2.0s）。
  _td_parsed=$(dumpsys activity service com.android.systemui/.SystemUIService 2>/dev/null | awk '
    function fv(s, key,   p, t, i, c, n) {
      p = index(s, key);
      if (p == 0) return "?";
      t = substr(s, p + length(key));
      n = length(t);
      for (i = 1; i <= n; i++) {
        c = substr(t, i, 1);
        if (c != "0" && c != "1" && c != "2" && c != "3" && c != "4" && c != "5" && c != "6" && c != "7" && c != "8" && c != "9" && c != "t" && c != "r" && c != "u" && c != "e" && c != "f" && c != "a" && c != "l" && c != "s") break;
      }
      return substr(t, 1, i - 1);
    }
    {
      if (e == "") { v = fv($0, "mFlashlightEnabled="); if (v != "?") e = v }
      if (l == "") { v = fv($0, "mFlashlightLevel="); if (v != "?") l = v }
      if (m == "") { v = fv($0, "memoryFlashLightLevel="); if (v != "?") m = v }
      if (e != "" && l != "" && m != "") exit
    }
    END { printf "%s %s %s", (e == "" ? "-" : e), (l == "" ? "-" : l), (m == "" ? "-" : m) }')
  set -- $_td_parsed
  _TD_EN=${1:-}; _TD_LEVEL=${2:-}; _TD_MEM=${3:-}
  [ "$_TD_EN" = "-" ] && _TD_EN=""
  [ "$_TD_LEVEL" = "-" ] && _TD_LEVEL=""
  [ "$_TD_MEM" = "-" ] && _TD_MEM=""
}

torch_helper_pid() {
  { IFS= read -r _thp < "$O16_TORCH_PID"; } 2>/dev/null || _thp=""
  case "$_thp" in ''|*[!0-9]*)
    _thp=$(pgrep -f "app_process /system/bin TorchHold" 2>/dev/null | head -n 1) ;;
  esac
  [ -n "$_thp" ] || return 1
  kill -0 "$_thp" 2>/dev/null || return 1
  tr '\0' ' ' < "/proc/$_thp/cmdline" 2>/dev/null | grep -q "app_process /system/bin TorchHold" || return 1
  echo "$_thp"
  return 0
}

torch_helper_ensure() {
  _the=$(torch_helper_pid 2>/dev/null)
  [ -n "$_the" ] && return 0
  [ -f "$O16_HELPER_DEX" ] || { log "oplus16: 缺少 $O16_HELPER_DEX，无法无刷新拉回"; return 1; }
  mkdir -p "$O16_STATE" 2>/dev/null
  chmod 700 "$O16_STATE" 2>/dev/null
  rm -f "$O16_TORCH_PID" "$O16_TORCH_CMD" "$O16_TORCH_ACK" "$O16_TORCH_TOKEN" "$O16_TORCH_STATE"
  if command -v setsid >/dev/null 2>&1; then
    CLASSPATH="$O16_HELPER_DEX" setsid /system/bin/app_process /system/bin TorchHold "$O16_TORCH_CAM" "$O16_MAX" "$O16_TORCH_CMD" "$O16_TORCH_ACK" "$O16_TORCH_STATE" </dev/null >>"$O16_STATE/watch.log" 2>&1 8>&- 9>&- &
  else
    CLASSPATH="$O16_HELPER_DEX" nohup /system/bin/app_process /system/bin TorchHold "$O16_TORCH_CAM" "$O16_MAX" "$O16_TORCH_CMD" "$O16_TORCH_ACK" "$O16_TORCH_STATE" </dev/null >>"$O16_STATE/watch.log" 2>&1 8>&- 9>&- &
  fi
  _thi=0
  while [ "$_thi" -lt 30 ]; do
    sleep 0.1; _thi=$((_thi + 1))
    _the=$(torch_helper_pid 2>/dev/null)
    [ -n "$_the" ] && break
  done
  if [ -n "$_the" ]; then
    echo "$_the" > "$O16_TORCH_PID" 2>/dev/null
    log "oplus16: TorchHold 开灯守护已启动 pid=$_the（开灯切最高档，不持续锁档）"
    return 0
  fi
  log "oplus16: TorchHold 启动失败（app_process / CLASSPATH 不可用）"
  return 1
}

# 通知 TorchHold 把当前已点亮的手电拉回目标档位（helper 会再用 dumpsys 确认已点亮，不会自动开灯）
torch_helper_boost() {
  torch_helper_ensure || return 1
  _thk=$(cat "$O16_TORCH_TOKEN" 2>/dev/null)
  case "$_thk" in ''|*[!0-9]*) _thk=0 ;; esac
  _thk=$((_thk + 1))
  echo "$_thk" > "$O16_TORCH_TOKEN" 2>/dev/null
  echo "$_thk" > "$O16_TORCH_CMD" 2>/dev/null
  log "oplus16: 通知 TorchHold 拉回最高档 $O16_MAX（token=$_thk，不重启 SystemUI）"
  return 0
}

# 仅在手电关闭后（或停用/还原时）调用；若灯还亮着结束 helper 会连带熄灯
torch_helper_stop() {
  _ths=$(torch_helper_pid 2>/dev/null)
  if [ -n "$_ths" ]; then
    echo "quit" > "$O16_TORCH_CMD" 2>/dev/null
    _thsi=0
    while kill -0 "$_ths" 2>/dev/null && [ "$_thsi" -lt 12 ]; do
      sleep 0.1; _thsi=$((_thsi + 1))
    done
    kill -9 "$_ths" 2>/dev/null
    log "oplus16: 已停止 TorchHold pid=$_ths"
  fi
  rm -f "$O16_TORCH_STATE" 2>/dev/null
  rm -f "$O16_TORCH_PID" "$O16_TORCH_CMD" "$O16_TORCH_ACK" "$O16_TORCH_TOKEN"
  return 0
}

_kill_sysui() {
  for _kp in $(sysui_pids); do
    kill -9 "$_kp" 2>/dev/null
  done
}





# ---------- 安全护栏（v1.5.1）：以下情况绝不结束 SystemUI ----------
# 记录本模块在本 boot_id 下首次介入的时间（用于开机冷却判断）
ensure_boot_seen() {
  _eb_bid=$(boot_id)
  _eb_s=$(cat "$O16_SEEN" 2>/dev/null)
  case "$_eb_s" in "$_eb_bid":*) return 0 ;; esac
  echo "$_eb_bid:$(now_epoch)" > "$O16_SEEN" 2>/dev/null
}

# 是否处于关机 / 重启流程中
shutdown_pending() {
  [ -n "$(getprop sys.shutdown.requested 2>/dev/null)" ] && return 0
  [ -n "$(getprop sys.powerctl 2>/dev/null)" ] && return 0
  [ -n "$(getprop sys.poweroff.requested 2>/dev/null)" ] && return 0
  [ -n "$(getprop sys.reboot.requested 2>/dev/null)" ] && return 0
  return 1
}






# 幂等应用：开机 / 提权 / 操作按钮（v1.7.0：不再改 pref、不强制锁档，只确保开灯守护存活）
apply_once() {
  _ap_src=$1
  mkdir -p "$O16_STATE" 2>/dev/null
  chmod 700 "$O16_STATE" 2>/dev/null
  ensure_boot_seen
  rm -f "$O16_PENDING" "$O16_FAIL" 2>/dev/null
  clear_locked_oplus16
  if [ "${LOCK:-1}" != 1 ] || [ -e "$DATA/disabled" ] || [ -e "$O16_STATE/disabled" ]; then
    log "oplus16[$_ap_src]: LOCK=${LOCK:-1} 或已停用，停止开灯拉高守护"
    torch_helper_stop
    return 0
  fi
  if torch_helper_ensure >/dev/null 2>&1; then
    log "oplus16[$_ap_src]: 开灯自动切最高档守护已就绪（手动调低不再拉回，不改磁盘 pref）"
    return 0
  fi
  log "oplus16[$_ap_src]: TorchHold 启动失败"
  return 1
}

_watch_cleanup() {
  torch_helper_stop
  lock_release "$O16_WATCH_LOCK"
  rm -f "$O16_STATE/watch.pid"
}

_guard_cleanup() {
  lock_release "$O16_GUARD_LOCK"
  rm -f "$O16_STATE/guard.pid"
}

watch_loop_oplus16() {
  trap '' HUP TERM INT PIPE 2>/dev/null
  # 提高 oom 抗杀优先级，避免后台 watcher 被 LMK 回收（失败则忽略）
  echo -1000 > /proc/$$/oom_score_adj 2>/dev/null || echo -900 > /proc/$$/oom_score_adj 2>/dev/null

  mkdir -p "$O16_STATE" 2>/dev/null
  chmod 700 "$O16_STATE" 2>/dev/null
  # v1.5.2：mkdir 原子锁替代 flock fd
  if ! lock_try_acquire "$O16_WATCH_LOCK" "oplus16.sh watch"; then
    log "oplus16: watcher 已在运行，退出"
    return 0
  fi
  trap '_watch_cleanup' 0 2>/dev/null
  echo $$ > "$O16_STATE/watch.pid.tmp" 2>/dev/null && mv -f "$O16_STATE/watch.pid.tmp" "$O16_STATE/watch.pid" 2>/dev/null
  ensure_boot_seen

  _wl_tick=0
  log "oplus16: watcher 启动 pid=$$ interval=${POLL_INTERVAL}s（仅守护 TorchHold 存活，不改 pref 不锁档）"
  [ "${LOCK:-1}" = 1 ] && { torch_helper_ensure >/dev/null 2>&1 || true; }

  while :; do
    sleep "$POLL_INTERVAL"
    if [ -e "$DATA/disabled" ] || [ -e "$O16_STATE/disabled" ]; then
      log "oplus16: 检测到 disabled，watcher 退出"
      exit 0
    fi
    _wl_tick=$((_wl_tick + 1))
    # 关机/重启检查无需每 3 秒跑 4 次 getprop，每 5 个 tick 检查一次即可
    if [ $((_wl_tick % 5)) -eq 0 ] && shutdown_pending; then
      log "oplus16: 检测到关机/重启请求，watcher 退出"
      exit 0
    fi
    # v1.7.0：watcher 只做 TorchHold 存活守护，不改 pref、不发拉回令牌、不跑 dumpsys
    [ "${LOCK:-1}" = 1 ] || continue
    { IFS= read -r _wl_hp < "$O16_TORCH_PID"; } 2>/dev/null || _wl_hp=""
    case "$_wl_hp" in ''|*[!0-9]*) _wl_hp="" ;; esac
    if [ -n "$_wl_hp" ] && kill -0 "$_wl_hp" 2>/dev/null && [ -r "/proc/$_wl_hp/cmdline" ]; then
      continue
    fi
    torch_helper_ensure >/dev/null 2>&1 || true
  done
}

# 守护进程：每 15s 确认 watcher 存活，被杀则重新派生（watcher 自己也可能被系统回收）
guard_loop_oplus16() {
  trap '' HUP TERM INT PIPE 2>/dev/null
  echo -1000 > /proc/$$/oom_score_adj 2>/dev/null || echo -900 > /proc/$$/oom_score_adj 2>/dev/null
  mkdir -p "$O16_STATE" 2>/dev/null
  chmod 700 "$O16_STATE" 2>/dev/null
  # v1.5.2：mkdir 原子锁替代 flock fd
  if ! lock_try_acquire "$O16_GUARD_LOCK" "oplus16.sh guard"; then
    log "oplus16: guard 已在运行，退出"
    return 0
  fi
  trap '_guard_cleanup' 0 2>/dev/null
  echo $$ > "$O16_STATE/guard.pid.tmp" 2>/dev/null && mv -f "$O16_STATE/guard.pid.tmp" "$O16_STATE/guard.pid" 2>/dev/null
  log "oplus16: guard 启动 pid=$$（每 15s 确认 watcher 存活）"
  while :; do
    sleep 15
    if [ -e "$DATA/disabled" ] || [ -e "$O16_STATE/disabled" ]; then
      exit 0
    fi
    if shutdown_pending; then
      log "oplus16[guard]: 检测到关机/重启请求，guard 退出"
      exit 0
    fi
    { IFS= read -r _gd_wp < "$O16_STATE/watch.pid"; } 2>/dev/null || _gd_wp=""
    if [ -z "$_gd_wp" ] || ! kill -0 "$_gd_wp" 2>/dev/null || \
       ! tr '\0' ' ' < "/proc/$_gd_wp/cmdline" 2>/dev/null | grep -q "oplus16.sh watch"; then
      log "oplus16[guard]: watcher 不在，重新派生"
      ensure_watch
    fi
  done
}

ensure_watch() {
  [ "${LOCK:-1}" = 1 ] || return 0
  { IFS= read -r _ew_wp < "$O16_STATE/watch.pid"; } 2>/dev/null || _ew_wp=""
  if [ -n "$_ew_wp" ] && kill -0 "$_ew_wp" 2>/dev/null && \
     tr '\0' ' ' < "/proc/$_ew_wp/cmdline" 2>/dev/null | grep -q "oplus16.sh watch"; then
    return 0
  fi
  mkdir -p "$O16_STATE" 2>/dev/null
  chmod 700 "$O16_STATE" 2>/dev/null
  rm -f "$O16_STATE/watch.pid" "$O16_STATE/watch.lock"     # 清掉旧/失效 pid 文件与旧版 flock 文件，便于准确等待新 watcher 就绪
  if command -v setsid >/dev/null 2>&1; then
    setsid sh "$MODDIR/tools/oplus16.sh" watch </dev/null >>"$O16_STATE/watch.log" 2>&1 8>&- 9>&- &
  else
    nohup sh "$MODDIR/tools/oplus16.sh" watch </dev/null >>"$O16_STATE/watch.log" 2>&1 8>&- 9>&- &
  fi
  _ew_i=0
  while [ ! -s "$O16_STATE/watch.pid" ] && [ "$_ew_i" -lt 30 ]; do
    sleep 0.1
    _ew_i=$((_ew_i + 1))
  done
  log "oplus16: 已派生 watcher pid=$(cat "$O16_STATE/watch.pid" 2>/dev/null || echo 未就绪)"
  return 0
}

ensure_guard() {
  [ "${LOCK:-1}" = 1 ] || return 0
  { IFS= read -r _eg_gp < "$O16_STATE/guard.pid"; } 2>/dev/null || _eg_gp=""
  if [ -n "$_eg_gp" ] && kill -0 "$_eg_gp" 2>/dev/null && \
     tr '\0' ' ' < "/proc/$_eg_gp/cmdline" 2>/dev/null | grep -q "oplus16.sh guard"; then
    return 0
  fi
  mkdir -p "$O16_STATE" 2>/dev/null
  chmod 700 "$O16_STATE" 2>/dev/null
  rm -f "$O16_STATE/guard.pid" "$O16_STATE/guard.lock"
  if command -v setsid >/dev/null 2>&1; then
    setsid sh "$MODDIR/tools/oplus16.sh" guard </dev/null >>"$O16_STATE/watch.log" 2>&1 8>&- 9>&- &
  else
    nohup sh "$MODDIR/tools/oplus16.sh" guard </dev/null >>"$O16_STATE/watch.log" 2>&1 8>&- 9>&- &
  fi
  _eg_i=0
  while [ ! -s "$O16_STATE/guard.pid" ] && [ "$_eg_i" -lt 30 ]; do
    sleep 0.1
    _eg_i=$((_eg_i + 1))
  done
  log "oplus16: 已派生 guard pid=$(cat "$O16_STATE/guard.pid" 2>/dev/null || echo 未就绪)"
  return 0
}

status_oplus16() {
  _st_p=$(find_pref); [ -n "$_st_p" ] || _st_p=$O16_PREF
  _st_wp=$(cat "$O16_STATE/watch.pid" 2>/dev/null)
  _st_gp=$(cat "$O16_STATE/guard.pid" 2>/dev/null)
  _st_hp=$(torch_helper_pid 2>/dev/null)
  torch_read_state
  echo "== ColorOS 16 手电筒开灯自动切最高档 =="
  echo "磁盘 pref : $(pref_value "$_st_p")（仅显示，模块不再强制改写）   开灯目标档 : $O16_MAX"
  echo "SystemUI : enabled=${_TD_EN:-未知} level=${_TD_LEVEL:-未知} memory=${_TD_MEM:-未知} pid=$(sysui_pids | tr '\n' ' ')"
  if [ -e "$DATA/disabled" ] || [ -e "$O16_STATE/disabled" ]; then
    echo "运行模式 : 已停用（disabled）"
  elif [ "${LOCK:-1}" = 1 ]; then
    echo "运行模式 : 开启手电筒时自动切到 $O16_MAX（不持续锁档；之后手动调低保持用户选择）"
  else
    echo "运行模式 : 已暂停自动拉高（配置 LOCK=0）"
  fi
  if [ -n "$_st_wp" ] && kill -0 "$_st_wp" 2>/dev/null; then
    echo "watcher  : 运行中 pid=$_st_wp"
  else
    echo "watcher  : 未运行"
  fi
  if [ -n "$_st_gp" ] && kill -0 "$_st_gp" 2>/dev/null; then
    echo "guard    : 运行中 pid=$_st_gp"
  else
    echo "guard    : 未运行"
  fi
  if [ -n "$_st_hp" ]; then
    echo "TorchHold: 运行中 pid=$_st_hp（CameraManager 开灯事件驱动，不重启 SystemUI）"
  else
    echo "TorchHold: 未运行（watcher 或 autoroot.sh 会自动拉起）"
  fi
  return 0
}

stop_watch() {
  # 先停 guard，避免它又把 watcher 拉起来
  _sw_p=$(cat "$O16_STATE/guard.pid" 2>/dev/null)
  [ -n "$_sw_p" ] && kill -9 "$_sw_p" 2>/dev/null
  rm -f "$O16_STATE/guard.pid"
  sleep 0.2
  _sw_p=$(cat "$O16_STATE/watch.pid" 2>/dev/null)
  [ -n "$_sw_p" ] && kill -9 "$_sw_p" 2>/dev/null
  rm -f "$O16_STATE/watch.pid"
  # 双保险：按 cmdline 清理可能遗留的本模块进程
  if command -v pgrep >/dev/null 2>&1; then
    for _sw_p in $(pgrep -f "oplus16.sh watch" 2>/dev/null) $(pgrep -f "oplus16.sh guard" 2>/dev/null); do
      kill -9 "$_sw_p" 2>/dev/null
    done
  fi
  # 清理锁目录与旧版 flock 文件（kill -9 不会触发 EXIT trap；残留锁目录由下次启动自动回收）
  rm -rf "$O16_WATCH_LOCK" "$O16_GUARD_LOCK" 2>/dev/null
  rm -f "$O16_STATE/watch.lock" "$O16_STATE/guard.lock" 2>/dev/null
  torch_helper_stop
  log "oplus16: 已停止 watcher/guard"
  return 0
}

restore_oplus16() {
  mkdir -p "$O16_STATE" 2>/dev/null
  touch "$O16_STATE/disabled"
  stop_watch
  _rs_p=$(find_pref); [ -n "$_rs_p" ] || _rs_p=$O16_PREF
  _rs_done=0
  if [ -f "$O16_STATE/pref.orig" ] && [ -f "$_rs_p" ]; then
    cat "$O16_STATE/pref.orig" > "$_rs_p"
    rm -f "$O16_STATE/pref.orig"
    echo "已恢复原档位: $(pref_value "$_rs_p")"
    _rs_done=1
  else
    echo "无可恢复的档位备份"
  fi
  rm -f "$O16_PENDING" "$O16_FAIL" "$O16_LAST"
  clear_locked_oplus16
  if [ "$_rs_done" = 1 ] && [ "${RELOAD_SYSTEMUI:-1}" = 1 ] && [ -n "$(sysui_pids)" ]; then
    _kill_sysui
    log "oplus16: 已结束 SystemUI，使其按还原后的档位重新加载"
  fi
  return 0
}

if [ "${0##*/}" = "oplus16.sh" ]; then
  case "$1" in
    apply)        apply_once "${2:-manual}" ;;
    watch)        watch_loop_oplus16 ;;
    guard)        guard_loop_oplus16 ;;
    ensure-watch) ensure_watch ;;
    ensure-guard) ensure_guard ;;
    status)       status_oplus16 ;;
    restore)      restore_oplus16 ;;
    stop)         stop_watch ;;
    *) echo "用法: sh $0 {apply|watch|guard|ensure-watch|ensure-guard|status|restore|stop}" ;;
  esac
fi
