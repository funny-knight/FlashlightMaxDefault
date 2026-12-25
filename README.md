# ColorOS 手电筒开灯自动最高亮度（KernelSU 模块 v1.7.1）

打开手电筒时立即切换到**最高亮度档位（ColorOS 16 = 4）**；亮灯之后手动调低亮度会正常保持，**不再持续强制拉回、无需手动锁定、不改写记忆档位**。

- 纯事件驱动：通过系统 `CameraManager.registerTorchCallback` 监听开灯事件，开灯瞬间直接调用 `turnOnTorchWithStrengthLevel` 切到 4。
- 极短开灯确认窗口：开灯后约 0.8 秒内若系统异步写回默认低档会再补拉（最多数次上限，防自激）；窗口过后完全不干预亮度，手动调低不会被拉回。
- **绝不自动打开手电筒**：只在检测到灯已亮（开灯回调或当前强度 > 0）时才调整档位。
- **不改 SystemUI 配置、不重启 SystemUI**：v1.7.0 起 ColorOS 16 分支不再强制写 `pref`、不再生成永久锁定标记；仅 `restore.sh` 用于停用并清理旧版遗留备份。

## 使用方法

1. KernelSU 安装 `FlashlightMaxDefault_v1.7.1.zip` 并重启（推荐系统电源键完整重启）。
2. 直接打开手电筒即可自动升到最高档，随后可自由调低亮度。
3. 临时 root 场景：每次重启重新提权成功后执行一次：
   `su -c 'sh /data/adb/modules/flashlight_max_default/tools/autoroot.sh'`
   该脚本幂等确保 `TorchHold`、`watcher`、`guard` 存活，不要求任何手动调档或锁定步骤。
4. 恢复/停用：执行 `sh .../tools/restore.sh`（会停止全部守护进程并清理 `disabled` 标记以外的旧状态；若存在旧版 `pref.orig` 备份则还原原 pref）。

## v1.7.1（当前版本）：行为不变的后台开销与体积优化

开灯切最高档、手动调低不拉回的行为与 v1.7.0 完全一致：

- TorchHold 命令文件（`torch.cmd`）常态不存在时先判存在再读，避免每秒约 2 次 `FileNotFoundException` 异常栈构造及随之落入的 1 秒异常休眠（兜底响应间隔稳定在 500ms）。
- `oplus16.sh` 清理确认无任何外部引用的 12 个旧版强杀/重载 SystemUI 遗留函数（文件由 754 行减至 510 行）；pid 文件读取改用 shell 内建 `read`，减少子 shell 与 `cat` 进程派生。
- 作者：`funny-knight`。

## v1.7.0：取消锁档，改为开灯快速切最高档

- 取消永久锁定标记、手动最高档前置条件、`pref` 强制写回和 3 秒档位轮询检查；watcher 只负责守护 TorchHold 进程存活（纯内建 pid 检查 + 低频关机属性检查），后台开销显著下降。
- TorchHold 精简为单 Looper + 一个低频命令检查线程（去掉 `HandlerThread` 跨线程转发、去掉 `dumpsys` 子进程确认、去掉 `System.out` 双写日志、状态文件仅在内容变化时写一次）。
- 开灯路径直接执行目标档位下发，无中间 `dumpsys`、无跨线程跳转，降低开灯到最高档的延迟。
- 作者：`funny-knight`。

## v1.6.3（当前版本）：修复偶发 2–3 秒拉回延迟

v1.6.1 引入的 700ms 时间防抖（`lastBoostAt`）本意是防止硬件把档位钳制在 <4 时自激；但它会把**刚 boost 之后 0.7 秒内用户再次调低**的 `onTorchStrengthLevelChanged` 回调误判为“自身回调”而直接忽略。被忽略后只能等 watcher 每 3 秒轮询兜底（再经令牌+确认），表现为“偶尔要等 2–3 秒才拉回最高档”。

v1.6.3 修复：
- **去掉 700ms 时间防抖**，改为按“是否见过目标档确认回调”判断自激：刚 boost 后若连续 3 次都只收到 `<4` 回调才暂停（硬件钳制保护）；其余低档回调（包括拖动亮度条过程中的连续回调）一律立即拉回，不再被忽略。
- **事件路径不再跑 `dumpsys`**：TorchCallback 本身就是“灯已亮”的证据，直接用回调维护的 `torchOn` 判断（并在主线程动手前再校验一次，已熄灭则跳过）；令牌兜底路径仍用 `dumpsys` 确认，保持“绝不自动开灯”。事件拉回再省约 0.1–0.3 秒，且不再受 dumpsys 偶发抖动影响。
- 实测（PLQ110）：开灯 → 档位 4 约 0.1 秒内完成；亮灯时快速连续调低 2→1→3 每次都即时拉回，`run.log` 不再出现 watcher 兜底记录。

## v1.6.2：性能与后台资源占用优化

功能、用法、拉回速度与 v1.6.1 保持一致，仅降低后台开销：

- **watcher 不再每 3 秒跑 dumpsys**：TorchHold 把手电开/关与当前档位原子写入 `torch.state`（形如 `off 0` / `on 4`），watcher 每个 tick 只读这个小文件；只有 TorchHold 不在、状态文件不可用，或每 10 个 tick（约 30s）时才用 `dumpsys` 兜底校验。手电关闭时 watcher 的常驻 CPU 开销从每 3 秒一次 dumpsys 降到约每 30 秒一次。
- **解析开销下降**：`pref_value` 改为纯 shell 读取（不再每次派生 `sed` + `head`）；`torch_read_state` 的 3 条 `grep|cut` 管道合并为一次 `awk`。
- **TorchHold 兜底轮询**：`torch.cmd` 令牌轮询间隔由 120ms 放宽到 250ms（主路径是事件回调，不受影响；事件回调仍约 0.1–0.3s 完成拉回）。
- 版本作者：`funny-knight`。

## v1.6.1：事件驱动，开灯/调低后约 0.1–0.3 秒拉回

v1.6.0 的 TorchHold 只靠 watcher 每 3 秒轮询 + `torch.cmd` 令牌触发，开灯后要 2–4 秒才升到 4（实测）。v1.6.1 改为事件驱动：

- TorchHold 通过 `CameraManager.registerTorchCallback` 注册回调（`Looper.prepareMainLooper()` + 主 Handler）：
  - `onTorchModeChanged(cam, true)` → 触发“确认并拉回 4”；
  - `onTorchStrengthLevelChanged(cam, 1..3)`（灯亮着被调低）→ 立即拉回 4；带 700ms 防抖，避免硬件钳制在低档时自激忙循环。
- 回调只负责“触发”；真正动手前仍在子线程 `dumpsys` 确认 `mFlashlightEnabled=true`（事件路径若首次读到 false，隔 120ms 复查一次，规避刚开灯时 SystemUI 状态尚未写完的竞态），**仍绝不自动开灯**。
- `torch.cmd` 令牌 + watcher 3 秒轮询保留为兜底；`quit` 退出语义不变。
- 实机实测（PLQ110 / 16.0.9.402，2026-12-25）：
  - 开灯（SystemUI 默认 2 档）→ **0.22s** 后 `mFlashlightLevel=4`，`SystemUI pid` 全程不变；
  - 亮灯时外部把档位改回 2 → 回调触发后 **100ms** 已回到 4；
  - 手电关闭时启动/收到令牌均不动作（不会自动开灯）；`quit` 可正常退出。
- 局限：ColorOS 点亮手电瞬间固定先给默认 2 档，这一“最初一帧 2 档”在不注入 SystemUI / 不改 APK 的前提下无法消除，只能 <0.3s 内纠正。

## v1.6.0：不重启 SystemUI，原地拉回最高档

v1.5.0–v1.5.3 通过“结束并拉起 SystemUI”来重载档位。实机验证发现两个问题：① ColorOS 16 亮度滑块调低时经常只改 SystemUI 内存档位、不写回磁盘 pref，原逻辑看不到；② 即使写回 pref，重启 SystemUI 后 `memoryFlashLightLevel`/`mFlashlightLevel` 并不会自动变成 4，第一次开灯仍是 2，必须再手动拖到最高档才能锁定（用户反馈的“刷新界面后又需手动调至最高档”）。

v1.6.0 **彻底不再重启 SystemUI**，改为运行时原地拉回：

| 场景 | 行为 |
|---|---|
| 磁盘 pref 被改成 1/2/3（或任何非 4 值）且已锁定 | watcher 直接把 pref 写回 4，**不结束 SystemUI** |
| 手电已点亮（`mFlashlightEnabled=true`）且 `mFlashlightLevel < 4` | watcher 通知内置 **TorchHold** 调 `CameraManager.turnOnTorchWithStrengthLevel(cameraId, 4)`，硬件亮度立即到最高；SystemUI 的 `TorchCallback.onTorchStrengthLevelChanged` 会把 `mFlashlightLevel` 及亮度条 UI 同步成 4，**界面不刷新、无需手动重调** |
| 手电关闭时内存档位为 2/0 | 不刷新界面也不强改内存；watcher 记录一次，**下次点亮后 3–5 秒内自动拉回 4**（点亮瞬间可能先是默认 2，随后自动跳到最高） |
| 未锁定 / `LOCK=0` / 关机重启流程 | 不动作；关机/重启请求时 watcher/guard 照旧退出，TorchHold 仅由 watcher 停止 |

**TorchHold（`tools/TorchHold.dex` + 源码 `TorchHold.java`）**
- 通过 `/system/bin/app_process` 运行（root，KernelSU 域；`oom_score_adj=-1000`），启动时用 `ActivityThread.systemMain()` 拿系统 Context 与 `CameraManager`。
- 不轮询手电状态、不主动开灯：只监听 `torch.cmd` 令牌；每次收到新令牌先用 `dumpsys` 确认 `mFlashlightEnabled=true`，才调用 `turnOnTorchWithStrengthLevel`，否则回 `skip`。
- 由 watcher 启动并常驻（`torch.pid`/`torch.cmd`/`torch.ack`/`torch.token` 位于 `/data/local/tmp/flashlight_max/`）；watcher/guard 停止、`restore.sh`、卸载时会发 `quit` 并结束它。
- ⚠ 注意：TorchHold 是相机 torch 的客户端，**在手电点亮期间强杀/停止它会立即熄灯**；模块只在手电关闭后停止它（`restore.sh`/停用/卸载时也接受这一副作用）。
- 默认相机 id `0`（PLQ110 主摄 torch）；如需改动可在环境变量 `TORCH_CAMERA_ID` 指定（当前未写入 conf）。

**保留的旧能力**：`tools/restore.sh` 仍是唯一解锁入口（还原 `pref.orig`、清锁定标记、停用并结束 watcher/guard/TorchHold；若原档位已恢复且 `RELOAD_SYSTEMUI=1`，仍会结束一次 SystemUI 让界面按原档位刷新）。`uninstall.sh` 不解锁。`lock` 原子锁（v1.5.2）、guard 守护、锁定标记三处备份与自动补齐继续保留。

v1.5.0–v1.5.3 以下章节保留为历史根因与验证记录；其中“结束 SystemUI → 写 pref → 回读”的重载路径已被 v1.6.0 取代。

## v1.5.0 修复“锁定只维持一小段时间就失效”

定位到三个根因，本次全部修复：

1. **旧版每 boot 最多重启 SystemUI 3 次（`MAX_RELOADS_PER_BOOT=3`）**：SystemUI 自带的 `FlavorOneFlashLightControllerExImpl.resetDelayed` 在手电筒开启约 5 分钟后会把内存记忆档位复位，随后滑块/界面会把默认档 2 写回 `memory_flashlight_level.xml`；旧版拉回 3 次后达到上限就永久停手，表现为“维持一会儿就失效”。
   → **已删除该上限**，改为“指数退避 + 无限重试”：`MIN_RELOAD_INTERVAL`（默认 5 秒）起步，连续未确认成功时按 `5s→10s→…→MAX_RELOAD_BACKOFF`（默认 60 秒）放慢节奏，**永不停手、永不解除锁定**；恢复成功后计数清零。
2. **写入竞态**：旧版先写 pref 再杀 SystemUI，运行中的 SystemUI 可能用内存旧值把磁盘上的 4 覆写回 2，导致拉回失败。
   → 改为：**先结束 SystemUI → 确认进程已退出 → 在无 SystemUI 进程的窗口内写入 pref=4 → 等系统拉起新 SystemUI 读取 → 回读校验**；若校验仍被改写则本轮重来，仍不行则按退避下轮继续。另引入 `pending_reload` 标记，确保“写了 pref 但没确认 SystemUI 读到”不会被误判为成功。
3. **watcher 生命周期与锁定标记脆弱**：旧版只有单个后台进程，adb/root 会话断开、被 LMK 回收后无人恢复；锁定标记只存一处。
   → watcher 用 `setsid` 脱离会话、忽略 HUP/TERM/PIPE、`oom_score_adj=-1000` 抗 LMK；新增 **guard 守护进程**每 15 秒确认 watcher 存活并自动重建；锁定标记写三处互为备份：
   `/data/local/tmp/flashlight_max/locked`、数据目录 `locked`（`/data/adb/flashlight_max_default/locked` 或临时 root 回落目录）、`/data/local/tmp/.flashlight_max_locked`。
4. **升级/卸载不再解除锁定**：旧版 `uninstall.sh` 会调用 `restore.sh` 还原 pref 并删除锁定标记，覆盖安装或重装会把锁定清掉。→ 现在 `uninstall.sh` 只停止进程、清理工作目录，不还原 pref、保留 `.flashlight_max_locked`；**只有手动执行 `tools/restore.sh` 才会解除锁定并还原原始档位**。

## v1.5.1 安全加固（开机 / 重启关键期不动 SystemUI）

v1.5.0 采用“结束 SystemUI → 写 pref → 回读”的机制。为排除在系统开机、关机、重启等关键阶段结束 SystemUI 可能带来的风险，v1.5.1 新增三道护栏（逻辑都在 `tools/oplus16.sh`，不改变锁定行为本身）：

| 护栏 | 默认 | 行为 |
|---|---|---|
| 开机冷却 `BOOT_SETTLE_SECONDS` | 120 秒 | 距本模块本次介入（`seen.boot` 记录，按 `boot_id` 区分）不足 120 秒时，**只写 pref，不结束 SystemUI**；等冷却结束由 watcher 再拉回 |
| 关机 / 重启检测 | — | `sys.shutdown.requested` / `sys.powerctl` / `sys.poweroff.requested` / `sys.reboot.requested` 任一非空时：停止结束 SystemUI，watcher 与 guard **自行退出**；`sys.boot_completed != 1` 时同样不结束 SystemUI |
| 强杀配额 `KILL_WINDOW` / `MAX_KILLS_PER_WINDOW` | 600 秒内最多 4 次 | 10 分钟内结束 SystemUI 达到 4 次后暂停强杀，只写 pref 并退避等待配额恢复，**避免异常场景下变成 SystemUI 强杀循环** |

- 被护栏延后时不会清除锁定标记、不会丢失 `pending_reload`，也不会计入失败次数；条件满足后自动继续。
- 若手机出现异常重启/卡死需要隔离模块：重新提权后执行 `touch /data/adb/modules/flashlight_max_default/disable` 并重启（或 KernelSU 管理器关闭模块），确认后再排查。

## v1.5.2 修复：watcher/guard 无法启动（flock → mkdir 原子锁）

实机排查发现：ColorOS 16 / Android 16（toybox 0.8.12）下 `flock -n 9` 返回 `Bad file descriptor`（rc=1），`exec 9>lock; flock -n 9` 这种 fd 加锁方式在本机不可用，导致 watcher / guard 启动后立即退出（`watch.log` 只有 `flock: flock: Bad file descriptor`，`run.log` 显示 `watcher=无 guard=无`），锁定守护实际没有运行。

v1.5.2 改为不依赖 `flock` 的 **mkdir 原子锁**（`tools/common.sh` 的 `lock_try_acquire` / `lock_release`）：

| 项目 | 说明 |
|---|---|
| 互斥方式 | `mkdir "$O16_STATE/watch.lock.d"` 成功者持有锁，锁目录内写持有者 `pid` |
| 存活判断 | 锁内 pid 存活且 `/proc/<pid>/cmdline` 含对应关键字（`oplus16.sh watch` / `oplus16.sh guard` / `autoroot.sh`）才视为“已在运行” |
| 陈旧锁回收 | 持有者已死（包括被 `kill -9`、断电）或 pid 被无关进程复用时，自动 `rm -rf` 锁目录后重试一次 |
| 释放 | 正常退出（disabled / 检测到关机重启请求）由 `EXIT` trap 释放并删 pid 文件；`stop_watch` 杀进程后也会清理锁目录与旧版 `*.lock` 文件 |
| 迁移 | 自动删除 v1.5.0/v1.5.1 遗留的普通文件 `watch.lock` / `guard.lock` / `apply.lock`；旧锁目录不存在则直接创建 |

`tools/autoroot.sh` 的并发锁同步由 `flock -n 8` 改为 `apply.lock.d` 原子锁，避免同样问题。

## v1.5.3 修复：调低亮度后不拉回（只改内存、不写回 pref）

实机复现：`watcher`/`guard` 已运行、磁盘 pref 一直为 4，但手动把亮度调低后不恢复，`status`/操作页仍显示“pref 正确”。抓 `dumpsys activity service com.android.systemui/.SystemUIService` 看到 `memoryFlashLightLevel=2`（磁盘 pref 仍为 4，mtime 没变）——**ColorOS 16 用亮度滑块/面板调低时只改 SystemUI 内存档位，不立刻写回 `memory_flashlight_level.xml`**；原逻辑只轮询磁盘 pref，因此永远发现不了这次降档。

v1.5.3 改为**磁盘 pref + SystemUI 内存档位双监测**：

| 内存档位 `memoryFlashLightLevel` | 判定 |
|---|---|
| `1` / `2` / `3` | 明确被调低 → 连续 2 个 tick 确认且过开机冷却/配额后拉回（结束 SystemUI → 写 pref=4 → 等新的 SystemUI） |
| `4` | 正常；记住当前 SystemUI pid（`_wl_mem_seen_pid`） |
| `0` 且同一 pid 之前读到过 `4` | 曾被初始化后又归零（如 5 分钟 reset）→ 视为复位并拉回 |
| `0` 且是新 pid、从未读到过 `4` | SystemUI 尚未初始化记忆档位（懒加载），**不算漂移**，避免误杀/循环重启（实测冷重启或结束 SystemUI 后该字段为 0，首次用灯才从 pref 读取） |
| 空（dumpsys 失败） | 跳过本次判定，退回只按磁盘 pref |

配套改动：
- `reload_and_write_oplus16` 校验阶段除回读磁盘 pref=4 外，再等新 SystemUI 的 `memoryFlashLightLevel`：读到 `1|2|3` 判为未拉回继续重试；`0`（尚未初始化）/`4`/读不到 算通过。
- `apply_once`（开机/`autoroot`/操作按钮）同样会检查内存档位，`1|2|3` 会直接触发拉回；文案不再无条件说“pref 正确”。
- `status`/操作页新增“档位一致性 / ⚠ 档位不一致”提示；内存为 `0` 时注明未初始化或已复位，不再被磁盘 pref=4 误导。
- 锁定标记三处备份缺失时自动补齐（`ensure_locked_oplus16`）。

成本：`dumpsys` 一次约 60–140ms，watcher 轮询 `POLL_INTERVAL=3s`（仅已锁定且磁盘 pref=4 时调用），单核占用约 2–5%。

## 适配矩阵

| ColorOS | Android / SDK | 生效机制 | 状态 |
|---|---|---|---|
| 16.0.x（**16.0.9.402 / 一加 Ace 6 PLQ110 实测**） | Android 16 / SDK 36 | `oplus16`：pref=4 + watcher/guard + TorchHold 事件驱动即时拉回（不重启 SystemUI） | v1.6.0/v1.6.1 真机实测通过（事件驱动 0.22s 拉回） |
| 15.x | Android 15 / SDK 35 | `settings`：Settings 键值固定 4 | 沿用旧路径 |
| 13.x / 14.x | Android 13/14 / SDK 33-34 | `settings`：Settings 键值固定 4 | 沿用旧路径 |
| ≤ ColorOS 12 或 SDK < 33 | — | — | 不支持，安装时拒绝 |
| 非 ColorOS | — | — | 不支持，安装时拒绝 |
| SDK > 36（ColorOS 17+） | — | — | 未适配，安装后必须重跑探测 |

不承诺全机型/全版本兼容。

## 目录结构（v1.6.3）

```
FlashlightMaxDefault/
├── module.prop              模块元信息（作者 funny-knight，v1.6.3）
├── customize.sh             安装校验（文件完整性 + ColorOS/SDK）；写入初始配置；提示需手动调一次
├── service.sh               持久 KernelSU 的开机入口（按引擎分流；启动 watcher + guard）
├── action.sh                模块“操作”按钮：查看状态 / 提示手动调到最高档 / 启动 watcher + guard
├── uninstall.sh             卸载时停止 watcher/guard 并清理工作目录（不解除锁定、不还原 pref）
├── flashlight.conf          可选运行配置（无档位选项）
├── tools/
│   ├── common.sh            数据目录回退、引擎判定、配置解析、旧 Settings 路径
│   ├── oplus16.sh           ColorOS 16 引擎：锁定标记、watcher、guard、TorchHold 编排、状态、还原
│   ├── TorchHold.dex        TorchHold 的 dex（app_process 运行，TorchCallback 事件驱动即时拉回，不重启 SystemUI）
│   ├── TorchHold.java       TorchHold 源码（供审阅/复现构建，不参与运行）
│   ├── autoroot.sh          临时 root 提权后的幂等入口：应用 + 启动 watcher/guard
│   ├── restore.sh           唯一解除锁定入口：还原原始 pref、删锁定标记、停用并停止进程
│   └── probe.sh             旧路径键名探测
└── README.md
```

> zip 内路径分隔符必须为 `/`（用 Python `zipfile` 打包；Windows 自带“压缩文件夹”会写成 `\`，在 Android 上会被解成平铺文件名）。
> `customize.sh` 安装时会校验核心文件，缺失即 `abort` 中止安装。

## 机制（ColorOS 16 / Android 16）

- 档位不在 Settings 里，而在 SystemUI 自己的 SharedPreferences：
  `/data/user_de/0/com.android.systemui/shared_prefs/memory_flashlight_level.xml`
  的键 `key_memory_flashlight_level`（默认 `2`，最高 `4`；`FlashlightBarLevel` L1..L4，`getCurrentMaxLevel()` 返回 4）。
- SystemUI 只在初始化时把该值读入内存，开灯优先使用它；运行中改文件不会立刻改变内存值，需要 SystemUI 重新加载（重启进程）。
- SystemUI 自身 `FlavorOneFlashLightControllerExImpl.resetDelayed` 会在手电筒开启约 5 分钟后复位内存记忆档位，界面可能把默认档 2 写回 pref —— 这是旧版“锁一会儿就失效”的直接诱因。
- 模块做法：首次等用户手动调到 4（此时 pref 与内存一致，无瞬态中断）→ 写永久锁定标记 → 之后只要 pref 被改低或重载未确认，就按“结束 SystemUI → 写 pref=4 → 等新进程读取 → 回读校验”恢复，失败则指数退避继续，**无次数上限**。

## 配置（`flashlight.conf`，无可调档位）

运行配置位于 `/data/adb/flashlight_max_default/flashlight.conf`（临时 root 且 `/data/adb` 不可写时回落到模块目录）。最高档位是固定常量（ColorOS 16 为 4），**配置中没有档位选项**。可选项：

| 键 | 默认 | 说明 |
|---|---|---|
| `MODE` | `auto` | `auto`（SDK≥36 用 oplus16，否则 settings）/ `oplus16` / `settings` |
| `LOCK` | `1` | `1` 已锁定后调低自动拉回；`0` 只记录锁定不拉回 |
| `POLL_INTERVAL` | `3` | watcher 轮询秒数 |
| `RELOAD_SYSTEMUI` | `1` | 拉回最高档时是否重启 SystemUI 立即生效；`0` 则只写 pref，等下次 SystemUI 重启/开机生效 |
| `MIN_RELOAD_INTERVAL` | `5` | 两次重启 SystemUI 的最小间隔（秒） |
| `MAX_RELOAD_BACKOFF` | `60` | 连续恢复未确认时的最大退避（秒）；只放慢重试，不停止、永不解除锁定 |
| `KEYS_SYSTEM` / `KEYS_SECURE` / `KEYS_GLOBAL` / `AUTO_DISCOVER` | 空 / `1` | 仅旧 Settings 路径使用 |

旧版配置里遗留的 `MAX_RELOADS_PER_BOOT`、`OPLUS16_MAX_LEVEL`、`TARGET_VALUE` 行会被忽略。

## 临时 root 使用

重启后内核 root 失效，模块的 `service.sh` 不会运行；重新提权成功后执行一次：

```sh
su -c 'sh /data/adb/modules/flashlight_max_default/tools/autoroot.sh'
```

- 未手动调到最高档：输出 `waiting: ...`，仅启动 watcher/guard，不改 pref。
- 已锁定且 pref 为 4：输出 `done: 已永久锁定最高档 4 ...`，不写文件、不重启 SystemUI。
- 已锁定但 pref 被重置为低档：输出 `locking: ...`，立即拉回；失败时后台按退避继续，不解除锁定。
- **解压即可用**：临时 root 环境没有模块目录时，把 zip 解压到 `/data/local/tmp/flashlight_max_default`（或任意目录），执行其中的 `tools/autoroot.sh`；脚本按自身路径定位。
- 状态随时可查：`sh <模块目录>/tools/oplus16.sh status` 或模块“操作”按钮（显示磁盘档位、SystemUI 记忆档位、watcher/guard、连续失败次数与当前退避、是否停用）。

## 恢复 / 停用 / 卸载

- 停用并还原（**唯一解除锁定入口**）：`sh <模块目录>/tools/restore.sh`
  - 停止 watcher/guard、写入 disabled、删除三处锁定标记与失败/挂起标记、还原模块改写前的 pref 备份（`pref.orig`；若模块从未改写过 pref 则只停用不还原），并按需结束 SystemUI 使还原生效。
- 重新启用：删除 `/data/adb/flashlight_max_default/disabled` 与 `/data/local/tmp/flashlight_max/disabled` 后重启，重新提权后执行 `tools/autoroot.sh`；若档位已被还原为低档，需再手动调到最高档一次。
- 卸载：KernelSU 管理器移除模块并重启（`uninstall.sh` 停止 watcher/guard 并清理 `/data/adb/flashlight_max_default`、`/data/local/tmp/flashlight_max`；**不会**还原 pref、不会删 `/data/local/tmp/.flashlight_max_locked`，避免升级/重装把锁定解除；需要还原请卸载前先跑 `restore.sh`）。

## 边界与风险

- 只读写 `memory_flashlight_level.xml` 的 `key_memory_flashlight_level` 一个键；不写 Settings（ColorOS 16 路径）、不写 sysfs/LED、不改系统分区、不注入进程，仅作用于机主用户（user 0）。
- 正常拉回不再结束 SystemUI；仅 `restore.sh` 还原原始档位后会按 `RELOAD_SYSTEMUI=1` 结束一次 SystemUI 让界面刷新（设 `RELOAD_SYSTEMUI=0` 可禁用）。
- 若系统频繁把 pref 改回 2，模块会按退避（最长 60 秒一次）持续纠正，日志 `/data/adb/flashlight_max_default/run.log` 会记录每次“未确认成功 / 继续重试”，但**不会解除锁定**。
- 若后续 `16.0.x` 改动了 pref 文件名或键名，`oplus16.sh status` 会显示当前档位为空 / pref 不存在，此时需重新核对机制，不要假定键名不变。
- `probe.sh` 与旧 Settings 路径保留用于 ColorOS 13-15 排查；在 `16.0.9.402` 上 Settings 中没有手电筒亮度键，属预期。
