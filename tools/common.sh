#!/system/bin/sh
# common.sh —— 公共函数，由 service.sh / action.sh / tools/*.sh 引用，不单独执行

# 数据目录解析（临时 root 支持）：
#   1) 正常：/data/adb/flashlight_max_default（KernelSU 模块目录旁，可写）
#   2) 纯临时 root 且 /data/adb 不可写：回落到模块自身目录（解压目录/模块目录）
#   3) 再不行：/data/local/tmp/flashlight_max_default
_data_writable() {
  [ -d "$1" ] || return 1
  touch "$1/.wtest.$$" 2>/dev/null || return 1
  rm -f "$1/.wtest.$$" 2>/dev/null
  return 0
}

resolve_data_dir() {
  _d=/data/adb/flashlight_max_default
  if [ ! -d "$_d" ] && [ -d /data/adb ] && [ -w /data/adb ]; then
    mkdir -p "$_d" 2>/dev/null
  fi
  if _data_writable "$_d"; then echo "$_d"; return 0; fi
  if [ -n "${MODDIR:-}" ] && _data_writable "$MODDIR"; then echo "$MODDIR"; return 0; fi
  _d=/data/local/tmp/flashlight_max_default
  mkdir -p "$_d" 2>/dev/null
  echo "$_d"
}

DATA=$(resolve_data_dir)
CONF=$DATA/flashlight.conf
STATE_KEYS=$DATA/keys.state
ORIG=$DATA/orig.values
LOG=$DATA/run.log
DISABLED=$DATA/disabled
PAUSE=$DATA/pause

# ---------- 固定目标：最高档（本模块不提供档位调整，也不修改其他任何设置） ----------
TARGET_VALUE=4           # ColorOS 13-15 旧 Settings 路径：最高档
OPLUS16_MAX_LEVEL=4      # ColorOS 16 记忆档位最高档（FlashlightBarLevel L4 / getCurrentMaxLevel()=4）
KEYS_SYSTEM=""
KEYS_SECURE=""
KEYS_GLOBAL=""
AUTO_DISCOVER=1
LOCK=1
POLL_INTERVAL=3
MODE=auto                # auto | oplus16 | settings
RELOAD_SYSTEMUI=1        # 拉回最高档后是否重启 SystemUI 使其重新加载
MIN_RELOAD_INTERVAL=5    # 两次重启 SystemUI 的最小间隔（秒）
MAX_RELOAD_BACKOFF=60    # 连续恢复未确认时的最大退避（秒）；只放慢重试，不停止、永不解除锁定

log() {
  mkdir -p "$DATA" 2>/dev/null
  [ -f "$LOG" ] || : > "$LOG" 2>/dev/null
  sz=$(wc -c < "$LOG" 2>/dev/null)
  sz=${sz:-0}
  if [ "$sz" -gt 262144 ]; then
    tail -n 200 "$LOG" > "$LOG.tmp" 2>/dev/null && mv -f "$LOG.tmp" "$LOG"
  fi
  echo "$(date '+%m-%d %H:%M:%S') $*" >> "$LOG" 2>/dev/null
}

# ---------- 原子锁（v1.5.2：不再依赖 flock） ----------
# 部分设备（如 ColorOS 16 / toybox 0.8.12）的 flock 对 `flock -n <fd>` 返回 EBADF，
# 会导致 watcher/guard 一启动就退出。改用 mkdir 的原子性实现互斥：
#   lock_try_acquire <锁目录> [cmdline 关键字]
#     返回 0 = 已获得锁（锁目录内写入持有者 pid）；1 = 正被存活进程持有
#   持有者已死（含 kill -9 遗留）或 pid 被无关进程复用时，自动回收陈旧锁。
lock_try_acquire() {
  _lk_dir=$1
  _lk_match=${2:-}
  _lk_try=0
  while [ "$_lk_try" -lt 2 ]; do
    _lk_try=$((_lk_try + 1))
    if mkdir "$_lk_dir" 2>/dev/null; then
      echo $$ > "$_lk_dir/pid" 2>/dev/null
      return 0
    fi
    _lk_pid=$(cat "$_lk_dir/pid" 2>/dev/null)
    case "$_lk_pid" in ''|*[!0-9]*) _lk_pid=0 ;; esac
    if [ "$_lk_pid" -gt 0 ] && [ "$_lk_pid" != "$$" ] && kill -0 "$_lk_pid" 2>/dev/null; then
      if [ -z "$_lk_match" ] || tr '\0' ' ' < "/proc/$_lk_pid/cmdline" 2>/dev/null | grep -q "$_lk_match"; then
        return 1
      fi
    fi
    # 持有者已不存在，或 pid 已被其他无关进程复用：回收陈旧锁后重试
    rm -rf "$_lk_dir" 2>/dev/null
  done
  return 1
}

# 只有锁的持有者才能释放（按 pid 校验）
lock_release() {
  _lr_dir=$1
  [ -d "$_lr_dir" ] || return 0
  _lr_pid=$(cat "$_lr_dir/pid" 2>/dev/null)
  if [ "$_lr_pid" = "$$" ] || [ -z "$_lr_pid" ]; then
    rm -rf "$_lr_dir" 2>/dev/null
  fi
  return 0
}

load_conf() {
  _cf=$CONF
  [ -f "$_cf" ] || _cf="${MODDIR:-}/flashlight.conf"     # 临时 root 未装模块时的回退
  [ -f "$_cf" ] || return 0
  while IFS= read -r line; do
    case "$line" in ''|'#'*) continue ;; esac
    k=${line%%=*}
    v=${line#*=}
    case "$v" in \"*\") v=${v#\"}; v=${v%\"} ;; esac
    case "$k" in
      KEYS_SYSTEM|KEYS_SECURE|KEYS_GLOBAL|AUTO_DISCOVER|LOCK|POLL_INTERVAL|\
      MODE|RELOAD_SYSTEMUI|MIN_RELOAD_INTERVAL|MAX_RELOAD_BACKOFF)
        eval "$k=\$v" ;;
    esac
  done < "$_cf"
  # 配置校验，非法值回落到默认（TARGET_VALUE / OPLUS16_MAX_LEVEL 固定为最高档，不从配置读取）
  case "$POLL_INTERVAL" in ''|*[!0-9]*) POLL_INTERVAL=3 ;; esac
  [ "$POLL_INTERVAL" -lt 1 ] && POLL_INTERVAL=1
  case "$AUTO_DISCOVER" in 0|1) ;; *) AUTO_DISCOVER=1 ;; esac
  case "$LOCK" in 0|1) ;; *) LOCK=1 ;; esac
  case "$MODE" in auto|oplus16|settings) ;; *) MODE=auto ;; esac
  case "$RELOAD_SYSTEMUI" in 0|1) ;; *) RELOAD_SYSTEMUI=1 ;; esac
  case "$MIN_RELOAD_INTERVAL" in ''|*[!0-9]*) MIN_RELOAD_INTERVAL=5 ;; esac
  [ "$MIN_RELOAD_INTERVAL" -lt 1 ] && MIN_RELOAD_INTERVAL=1
  case "$MAX_RELOAD_BACKOFF" in ''|*[!0-9]*) MAX_RELOAD_BACKOFF=60 ;; esac
  [ "$MAX_RELOAD_BACKOFF" -lt "$MIN_RELOAD_INTERVAL" ] && MAX_RELOAD_BACKOFF=$MIN_RELOAD_INTERVAL
  return 0
}

# 引擎判定（全脚本统一入口）：MODE 显式指定优先；auto 时 SDK>=36 (ColorOS 16 / Android 16) 用 oplus16，否则 settings
detect_engine() {
  case "$MODE" in
    oplus16) echo oplus16; return 0 ;;
    settings) echo settings; return 0 ;;
  esac
  _sdk=$(getprop ro.build.version.sdk 2>/dev/null)
  case "$_sdk" in ''|*[!0-9]*) _sdk=0 ;; esac
  if [ "$_sdk" -ge 36 ]; then echo oplus16; else echo settings; fi
}

# ---------- 以下为 ColorOS 13-15 旧 Settings 路径 ----------

# 自动发现：名称明确指向手电筒亮度/档位，且当前值为 0-100 整数的键
discover_keys() {
  settings list "$1" 2>/dev/null | awk -F= '
    {
      n = tolower($1)
      if (n ~ /(flash|torch).*(bright|level|strength|gear)/ || n ~ /(bright|level).*(flash|torch)/) {
        if ($2 ~ /^[0-9]+$/ && ($2 + 0) <= 100) print $1
      }
    }'
}

record_orig() {
  [ -f "$ORIG" ] || : > "$ORIG"
  grep -q "^$1|$2|" "$ORIG" 2>/dev/null || echo "$1|$2|$3" >> "$ORIG"
}

resolve_keys() {
  : > "$STATE_KEYS"
  for ns in system secure global; do
    case "$ns" in
      system) explicit="$KEYS_SYSTEM" ;;
      secure) explicit="$KEYS_SECURE" ;;
      global) explicit="$KEYS_GLOBAL" ;;
    esac
    for k in $explicit; do
      echo "$ns:$k:explicit" >> "$STATE_KEYS"
    done
    [ "$AUTO_DISCOVER" = 1 ] || continue
    for k in $(discover_keys "$ns"); do
      grep -q "^$ns:$k:" "$STATE_KEYS" || echo "$ns:$k:auto" >> "$STATE_KEYS"
    done
  done
}

merge_auto_keys() {
  [ "$AUTO_DISCOVER" = 1 ] || return 0
  [ -f "$STATE_KEYS" ] || return 0
  for ns in system secure global; do
    for k in $(discover_keys "$ns"); do
      grep -q "^$ns:$k:" "$STATE_KEYS" 2>/dev/null || echo "$ns:$k:auto" >> "$STATE_KEYS"
    done
  done
}

apply_all() {
  src=$1
  [ -f "$STATE_KEYS" ] || return 0
  while IFS=: read -r ns key mode; do
    [ -n "$ns" ] || continue
    case "$ns" in system|secure|global) ;; *) continue ;; esac
    cur=$(settings get "$ns" "$key" 2>/dev/null)
    case "$cur" in
      '') continue ;;
      *[!0-9]*)
        if [ "$cur" = "null" ] && [ "$mode" = "explicit" ]; then
          :
        else
          continue
        fi
        ;;
    esac
    [ "$cur" != "null" ] && record_orig "$ns" "$key" "$cur"
    if [ "$cur" != "$TARGET_VALUE" ]; then
      settings put "$ns" "$key" "$TARGET_VALUE" 2>/dev/null
      new=$(settings get "$ns" "$key" 2>/dev/null)
      log "[$src] $ns/$key: $cur -> $new (target=$TARGET_VALUE)"
    fi
  done < "$STATE_KEYS"
}

watch_loop() {
  tick=0
  log "watch 启动 interval=${POLL_INTERVAL}s target=$TARGET_VALUE"
  while :; do
    sleep "$POLL_INTERVAL"
    if [ -e "$DISABLED" ]; then
      log "watch 检测到 disabled，退出"
      exit 0
    fi
    [ -e "$PAUSE" ] && continue
    tick=$((tick + 1))
    [ $((tick % 10)) -eq 0 ] && merge_auto_keys
    apply_all "watch"
  done
}
