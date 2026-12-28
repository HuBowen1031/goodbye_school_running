package org.vrun.helper;

import android.app.*;
import android.content.*;
import android.location.*;
import android.net.*;
import android.os.*;
import java.io.*;
import java.nio.charset.StandardCharsets;

public final class BridgeService extends Service {
    private static final String GPS = LocationManager.GPS_PROVIDER;
    static volatile String status = "服务未启动";
    static volatile boolean running;
    private volatile LocalServerSocket server;
    private volatile LocalSocket client;
    private volatile boolean stopping;
    private boolean active;
    private LocationManager manager;

    @Override public IBinder onBind(Intent intent) { return null; }

    @Override public void onCreate() {
        super.onCreate();
        manager = getSystemService(LocationManager.class);
        NotificationManager nm = getSystemService(NotificationManager.class);
        nm.createNotificationChannel(new NotificationChannel("usb", "USB 测试", NotificationManager.IMPORTANCE_LOW));
        PendingIntent open = PendingIntent.getActivity(this, 0, new Intent(this, MainActivity.class), PendingIntent.FLAG_IMMUTABLE);
        startForeground(1, new Notification.Builder(this, "usb")
                .setContentTitle("VRun · USB 定位测试").setContentText("点按打开助手，可随时停止并清理")
                .setSmallIcon(android.R.drawable.ic_menu_mylocation).setContentIntent(open).setOngoing(true).build());
        if (!clearResidual(this)) {
            stopSelf();
            return;
        }
        running = true;
        new Thread(this::listen, "VRun-USB").start();
    }

    @Override public int onStartCommand(Intent i, int flags, int id) { return START_NOT_STICKY; }

    private void listen() {
        try (LocalServerSocket socket = new LocalServerSocket("org.vrun.helper.v1")) {
            server = socket;
            while (!stopping) {
                status = "等待 Mac 连接";
                try (LocalSocket peer = socket.accept()) {
                    // 只接受经 ADB 转发的 shell 进程，拒绝普通应用。
                    int uid = peer.getPeerCredentials().getUid();
                    if (stopping || (uid != 2000 && uid != 0)) continue;
                    client = peer;
                    peer.setSoTimeout(15000);
                    BufferedReader in = new BufferedReader(new InputStreamReader(peer.getInputStream(), StandardCharsets.UTF_8));
                    PrintWriter out = new PrintWriter(new OutputStreamWriter(peer.getOutputStream(), StandardCharsets.UTF_8), true);
                    status = "已连接 Mac";
                    String line;
                    while (!stopping && (line = in.readLine()) != null) {
                        try { out.println(handle(line)); }
                        catch (SecurityException e) { out.println("请在开发者选项中选择 VRun 助手作为模拟位置应用"); }
                        catch (RuntimeException e) { out.println("定位服务拒绝请求，请检查系统设置"); }
                        if (out.checkError()) break;
                    }
                } catch (IOException ignored) {
                    // USB 拔出或心跳超时，均需清理。
                } finally {
                    client = null;
                    if (!clear()) break;
                }
            }
        } catch (IOException e) {
            status = "USB 服务不可用，请重新启动";
        } finally { stopSelf(); }
    }

    private static SharedPreferences prefs(Context c) {
        return c.getSharedPreferences("provider", MODE_PRIVATE);
    }

    // 只清理由本助手创建的测试提供程序。进程中断后也能由手机按钮重试。
    static synchronized boolean clearResidual(Context c) {
        if (!prefs(c).getBoolean("owned", false)) return true;
        try {
            c.getSystemService(LocationManager.class).removeTestProvider(GPS);
            prefs(c).edit().remove("owned").commit();
            status = "已清理模拟 GPS";
            return true;
        } catch (RuntimeException e) {
            status = "清理未确认，请重新授权模拟位置并重试";
            return false;
        }
    }

    private synchronized boolean clear() {
        active = false;
        return clearResidual(this);
    }

    @SuppressWarnings("deprecation")
    private synchronized String handle(String line) {
        if (stopping) return "服务已停止";
        if (line.equals("CLEAR")) return clear() ? "OK" : status;
        if (!manager.isLocationEnabled()) return "请打开手机系统定位";
        if (getSystemService(AppOpsManager.class).checkOpNoThrow("android:mock_location",
                android.os.Process.myUid(), getPackageName()) != AppOpsManager.MODE_ALLOWED)
            return "请在开发者选项中选择 VRun 助手作为模拟位置应用";
        if (line.equals("PING")) return "OK";
        String[] parts = line.split(" ");
        if (parts.length != 3 || !parts[0].equals("SET")) return "不支持的请求";
        double lat = Double.parseDouble(parts[1]), lon = Double.parseDouble(parts[2]);
        if (!(Math.abs(lat) <= 90 && Math.abs(lon) <= 180)) return "无效坐标";
        if (!active) {
            manager.addTestProvider(GPS, false, true, false, false, true, true, true,
                    Criteria.POWER_HIGH, Criteria.ACCURACY_FINE);
            if (!prefs(this).edit().putBoolean("owned", true).commit()) {
                manager.removeTestProvider(GPS);
                return "无法记录清理状态";
            }
            manager.setTestProviderEnabled(GPS, true);
            active = true;
        }
        Location fix = new Location(GPS);
        fix.setLatitude(lat);
        fix.setLongitude(lon);
        fix.setTime(System.currentTimeMillis());
        fix.setElapsedRealtimeNanos(SystemClock.elapsedRealtimeNanos());
        fix.setAccuracy(5f);
        manager.setTestProviderLocation(GPS, fix);
        status = "正在模拟 GPS · " + lat + ", " + lon;
        return "OK";
    }

    @Override public void onDestroy() {
        stopping = true;
        LocalSocket current = client;
        try { if (current != null) current.close(); } catch (IOException ignored) {}
        try { if (server != null) server.close(); } catch (IOException ignored) {}
        if (clear()) status = "服务已停止";
        running = false;
        super.onDestroy();
    }
}
