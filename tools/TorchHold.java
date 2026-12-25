import android.content.Context;
import android.hardware.camera2.CameraManager;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.util.Log;
import java.io.File;
import java.io.FileOutputStream;
import java.io.RandomAccessFile;

/**
 * TorchHold v1.7.0（开灯自动切最高档，不持续锁档）：
 *  1) 主路径：CameraManager.registerTorchCallback（回调投递到主线程 Looper，零跨线程转发）。
 *     - onTorchModeChanged(cam, true) → 立即在主线程调用一次 turnOnTorchWithStrengthLevel(TARGET)。
 *     - onTorchStrengthLevelChanged(cam, 1..3)：仅在开灯后 OPEN_WINDOW_MS（默认 800ms）的极短窗口内、
 *       且未超过 MAX_OPEN_ATTEMPTS 次时才补拉一次（防止 SystemUI 开灯后异步写回默认 2 档）。
 *       窗口结束（或灯关闭）后不再干预任何强度变化，用户手动调低会保持。
 *  2) 兜底：torch.cmd 令牌（默认每 500ms 检查一次，仅用于兼容旧 watcher/手动通知与 quit 退出）。
 *     令牌路径用 SystemUI mFlashlightEnabled 判断灯已亮（单进程 dumpsys 提前退出，仅兜底调用），绝不自动开灯。
 *  3) 状态文件 torch.state 仅在内容变化时写一次，不阻塞硬件调用。
 *
 * 本进程只注册 TorchCallback，不打开相机；不再持有持续锁档逻辑。
 */
public class TorchHold {
    static final String T = "TorchHold";
    static String CAM = "0";
    static int TARGET = 4;
    static long OPEN_WINDOW_MS = 800L;
    static final int MAX_OPEN_ATTEMPTS = 5;
    static final long CMD_POLL_MS = 500L;

    static File CMD = new File("/data/local/tmp/flashlight_max/torch.cmd");
    static File ACK = new File("/data/local/tmp/flashlight_max/torch.ack");
    static File STATE = new File("/data/local/tmp/flashlight_max/torch.state");
    static File STATE_TMP;
    static Handler MAIN;
    static CameraManager CM;

    static volatile boolean torchOn = false;
    // 以下两个字段只在主线程 Looper（TorchCallback 线程）访问，无需锁
    static long openWindowEnd = 0L;
    static int openAttempts = 0;
    static String lastState = "";

    static void log(String s) { Log.i(T, s); }

    static void lowOom() {
        try {
            FileOutputStream f = new FileOutputStream("/proc/self/oom_score_adj");
            f.write("-1000\n".getBytes("UTF-8"));
            f.close();
        } catch (Throwable t) {}
    }

    static void writeState(String st) {
        if (STATE == null || st.equals(lastState)) return;
        try {
            FileOutputStream o = new FileOutputStream(STATE_TMP, false);
            o.write(st.getBytes("UTF-8"));
            o.close();
            if (STATE_TMP.renameTo(STATE)) lastState = st;
        } catch (Throwable t) {}
    }

    static void ack(String token, String res) {
        if (ACK != null) {
            try {
                FileOutputStream o = new FileOutputStream(ACK, false);
                o.write((token + " " + res).getBytes("UTF-8"));
                o.close();
            } catch (Throwable t) {}
        }
    }

    /** 当前强度值（注意：ColorOS 在灯关闭时也可能返回非零历史档位，不能单独用来判断灯亮） */
    static int queryLevel() {
        try { return CM.getTorchStrengthLevel(CAM); } catch (Throwable t) { return -1; }
    }

    /**
     * 以 SystemUI 的 mFlashlightEnabled=true 作为“灯确实点亮”的权威判断。
     * 只起一个 dumpsys 进程（不经过 sh / grep），读到第一条 mFlashlightEnabled 立即退出并销毁进程。
     * 仅在守护启动时和极少触发的命令令牌兜底里调用，主路径事件回调零 dumpsys。
     */
    static boolean sysuiEnabled() {
        Process p = null;
        java.io.BufferedReader br = null;
        try {
            p = new ProcessBuilder("/system/bin/dumpsys", "activity", "service",
                    "com.android.systemui/.SystemUIService").redirectErrorStream(true).start();
            br = new java.io.BufferedReader(new java.io.InputStreamReader(p.getInputStream(), "UTF-8"), 32768);
            String line;
            while ((line = br.readLine()) != null) {
                int i = line.indexOf("mFlashlightEnabled=");
                if (i >= 0) {
                    boolean en = line.startsWith("true", i + 19);
                    try { br.close(); } catch (Throwable ignored) {}
                    try { p.getInputStream().close(); } catch (Throwable ignored) {}
                    p.destroy();
                    return en;
                }
            }
        } catch (Throwable t) {
            return false;
        } finally {
            try { if (br != null) br.close(); } catch (Throwable ignored) {}
            try { if (p != null) p.destroy(); } catch (Throwable ignored) {}
        }
        return false;
    }

    static void boostNow(String reason) {
        try {
            CM.turnOnTorchWithStrengthLevel(CAM, TARGET);
            log(reason + " -> boost " + TARGET);
        } catch (Throwable t) {
            log(reason + " boost err " + t);
        }
    }

    static final CameraManager.TorchCallback CB = new CameraManager.TorchCallback() {
        @Override public void onTorchModeUnavailable(String cameraId) {
            if (!CAM.equals(cameraId)) return;
            torchOn = false; openWindowEnd = 0L; openAttempts = 0;
            writeState("off 0");
        }

        @Override public void onTorchModeChanged(String cameraId, boolean enabled) {
            if (!CAM.equals(cameraId)) return;
            if (enabled) {
                torchOn = true;
                openAttempts = 1;
                openWindowEnd = SystemClock.uptimeMillis() + OPEN_WINDOW_MS;
                // 开灯即直接下发最高档，不先查强度（省一次 Binder 往返，最低延迟）
                boostNow("open");
                writeState("on " + TARGET);
            } else {
                torchOn = false;
                openWindowEnd = 0L;
                openAttempts = 0;
                writeState("off 0");
            }
        }

        @Override public void onTorchStrengthLevelChanged(String cameraId, int newStrengthLevel) {
            if (!CAM.equals(cameraId)) return;
            if (newStrengthLevel <= 0) {
                torchOn = false;
                openWindowEnd = 0L;
                openAttempts = 0;
                writeState("off 0");
                return;
            }
            torchOn = true;
            if (newStrengthLevel >= TARGET) {
                writeState("on " + newStrengthLevel);
                return;
            }
            // 仅处理开灯瞬间窗口内的低档回调；窗口外视为用户手动调低，保持不动
            if (SystemClock.uptimeMillis() < openWindowEnd && openAttempts < MAX_OPEN_ATTEMPTS) {
                openAttempts++;
                boostNow("open-settle(" + newStrengthLevel + ")");
                writeState("on " + TARGET);
            } else {
                openWindowEnd = 0L;
                writeState("on " + newStrengthLevel);
            }
        }
    };

    public static void main(String[] a) throws Exception {
        if (a.length > 0) CAM = a[0];
        if (a.length > 1) TARGET = Integer.parseInt(a[1]);
        if (a.length > 2) CMD = new File(a[2]);
        if (a.length > 3) ACK = new File(a[3]);
        if (a.length > 4) STATE = new File(a[4]);
        STATE_TMP = new File(STATE.getPath() + ".tmp");
        lowOom();
        log("daemon start (open-only boost) cam=" + CAM + " target=" + TARGET);

        Looper.prepareMainLooper();
        MAIN = new Handler(Looper.getMainLooper());

        Class<?> at = Class.forName("android.app.ActivityThread");
        Object thread = at.getMethod("systemMain").invoke(null);
        Context ctx = (Context) at.getMethod("getSystemContext").invoke(thread);
        CM = (CameraManager) ctx.getSystemService(Context.CAMERA_SERVICE);

        CM.registerTorchCallback(CB, MAIN);
        log("TorchCallback registered");

        // 启动时若手电已经亮着（经 SystemUI enabled 确认），只补拉一次；灯灭绝不自动开灯
        Thread startupCheck = new Thread(new Runnable() {
            @Override public void run() {
                final boolean en = sysuiEnabled();
                MAIN.post(new Runnable() {
                    @Override public void run() {
                        if (en) {
                            int cur = queryLevel();
                            torchOn = true;
                            if (cur != TARGET) boostNow("startup-already-on");
                            writeState("on " + TARGET);
                        } else {
                            torchOn = false;
                            openWindowEnd = 0L;
                            writeState("off 0");
                        }
                    }
                });
            }
        }, "TorchHold-init-check");
        startupCheck.start();

        Thread poller = new Thread(new Runnable() {
            @Override public void run() {
                String last = "";
                byte[] buf = new byte[64];
                while (true) {
                    try {
                        // 常态下 torch.cmd 不存在：先判存在再打开，避免每秒约 2 次 FileNotFoundException 栈轨迹构造
                        if (!CMD.isFile()) {
                            Thread.sleep(CMD_POLL_MS);
                            continue;
                        }
                        String cur = "";
                        RandomAccessFile r = new RandomAccessFile(CMD, "r");
                        try {
                            int n = r.read(buf);
                            if (n > 0) cur = new String(buf, 0, n, "UTF-8").trim();
                        } finally { r.close(); }
                        if (cur.equals("quit")) {
                            log("quit");
                            try { STATE.delete(); } catch (Throwable t) {}
                            MAIN.post(new Runnable() {
                                @Override public void run() { Runtime.getRuntime().halt(0); }
                            });
                            return;
                        }
                        if (cur.length() > 0 && !cur.equals(last)) {
                            last = cur;
                            // 令牌兜底：必须经 SystemUI enabled 确认灯亮才拉，绝不自动开灯
                            if (sysuiEnabled()) {
                                int lv = queryLevel();
                                if (lv != TARGET) {
                                    CM.turnOnTorchWithStrengthLevel(CAM, TARGET);
                                    writeState("on " + TARGET);
                                    ack(cur, "ok");
                                } else {
                                    ack(cur, "already");
                                }
                            } else {
                                ack(cur, "skip");
                            }
                        }
                        Thread.sleep(CMD_POLL_MS);
                    } catch (Throwable t) {
                        try { Thread.sleep(1000); } catch (Throwable t2) {}
                    }
                }
            }
        }, "TorchHold-cmd");
        poller.setDaemon(true);
        poller.start();

        Looper.loop();
    }
}
