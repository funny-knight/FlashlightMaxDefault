#!/system/bin/sh
# customize.sh —— 安装阶段执行（KernelSU 安装器环境）
command -v ui_print >/dev/null 2>&1 || ui_print() { echo "$@"; }
command -v abort    >/dev/null 2>&1 || abort()    { echo "$@"; exit 1; }

ui_print "- 检测设备"
rom="$(getprop ro.build.version.oplusrom)"
[ -z "$rom" ] && rom="$(getprop ro.build.version.opporom)"
if [ -z "$rom" ]; then
  abort "! 未找到 ColorOS 版本属性 (ro.build.version.oplusrom)，本模块仅面向 ColorOS，终止安装"
fi

sdk="$(getprop ro.build.version.sdk)"
rel="$(getprop ro.build.version.release)"
case "$sdk" in ''|*[!0-9]*) sdk=0 ;; esac
ui_print "- 机型: $(getprop ro.product.model)"
ui_print "- ColorOS: $rom   Android $rel (SDK $sdk)   版本号: $(getprop ro.build.display.id)"

if [ "$sdk" -lt 33 ]; then
  abort "! Android SDK $sdk < 33：ColorOS 13 以下没有手电筒分档亮度，本模块无作用，终止安装"
fi

# 版本分支判定：SDK 36 = Android 16 = ColorOS 16（16.0.x，含 16.0.9.402）
if [ "$sdk" -ge 36 ]; then
  ui_print "- 版本分支: ColorOS 16 / Android 16（已适配 16.0.x，含 16.0.9.402）"
elif [ "$sdk" -ge 35 ]; then
  ui_print "- 版本分支: ColorOS 15 / Android 15"
else
  ui_print "- 版本分支: ColorOS 13-14 / Android 13-14"
fi
if [ "$sdk" -gt 36 ]; then
  ui_print "! 警告: SDK $sdk 高于已适配的 Android 16，机制可能变化，安装后必须用 probe.sh 重新确认"
fi

DATA=/data/adb/flashlight_max_default
mkdir -p "$DATA"
chmod 700 "$DATA"
if [ ! -f "$DATA/flashlight.conf" ]; then
  cp -f "$MODPATH/flashlight.conf" "$DATA/flashlight.conf"
  chmod 600 "$DATA/flashlight.conf"
  ui_print "- 已写入默认配置: $DATA/flashlight.conf"
else
  ui_print "- 保留已有配置: $DATA/flashlight.conf"
fi

missing=""
for f in module.prop service.sh action.sh uninstall.sh tools/common.sh tools/oplus16.sh tools/autoroot.sh tools/TorchHold.dex; do
  [ -f "$MODPATH/$f" ] || missing="$missing $f"
done
if [ -n "$missing" ]; then
  abort "! 模块包结构不完整，缺少:$missing（zip 内路径分隔符必须为 /，请用正确方式重新打包）"
fi

chmod 755 "$MODPATH/service.sh" "$MODPATH/action.sh" "$MODPATH/tools/"*.sh 2>/dev/null
chmod 644 "$MODPATH/tools/TorchHold.dex" "$MODPATH/tools/TorchHold.java" 2>/dev/null
ui_print "- 文件校验通过: 核心脚本与 TorchHold.dex 均存在"
ui_print "- 行为: 打开手电筒自动切到最高亮度档；亮灯后手动调低不会被拉回（无需手动锁定）"
ui_print "- 安装完成。重启后执行探测：sh /data/adb/modules/flashlight_max_default/tools/probe.sh info"
