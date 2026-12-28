package org.vrun.helper;

import android.app.*;
import android.content.Intent;
import android.os.*;
import android.provider.Settings;
import android.view.View;
import android.widget.*;

public final class MainActivity extends Activity {
    private TextView status;
    private final Handler handler = new Handler(Looper.getMainLooper());
    private final Runnable render = new Runnable() {
        @Override public void run() {
            if (!BridgeService.status.contentEquals(status.getText())) status.setText(BridgeService.status);
            handler.postDelayed(this, 500);
        }
    };

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        LinearLayout body = new LinearLayout(this);
        body.setOrientation(LinearLayout.VERTICAL);
        int pad = Math.round(24 * getResources().getDisplayMetrics().density);
        body.setPadding(pad, 3 * pad, pad, 2 * pad);
        TextView title = new TextView(this);
        title.setText("VRun 助手");
        title.setTextSize(28);
        body.addView(title);
        TextView instructions = new TextView(this);
        instructions.setText("打开系统定位和 USB 调试，在开发者选项的「选择模拟位置信息应用」中选择 VRun 助手。\n\n启动后在 Mac 选择 Android 并刷新。测试会影响设备 GPS，请在结束后清理。");
        instructions.setTextSize(16);
        instructions.setPadding(0, pad, 0, pad);
        body.addView(instructions);
        button(body, "打开开发者选项", v -> {
            try { startActivity(new Intent(Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS)); }
            catch (android.content.ActivityNotFoundException e) { startActivity(new Intent(Settings.ACTION_SETTINGS)); }
        });
        button(body, "启动 USB 服务", v -> startForegroundService(new Intent(this, BridgeService.class)));
        button(body, "停止并清理", v -> {
            stopService(new Intent(this, BridgeService.class));
            BridgeService.clearResidual(this);
        });
        status = new TextView(this);
        status.setPadding(0, pad, 0, 0);
        status.setTextSize(17);
        status.setTextColor(0xff146353);
        body.addView(status);
        ScrollView scroll = new ScrollView(this);
        scroll.addView(body);
        setContentView(scroll);
    }

    private void button(LinearLayout body, String label, View.OnClickListener action) {
        Button b = new Button(this);
        b.setText(label);
        b.setOnClickListener(action);
        body.addView(b);
    }

    @Override public void onResume() {
        super.onResume();
        // 系统暂时撤销权限或杀掉进程后，再次回到助手时尝试清除残留。
        if (!BridgeService.running) BridgeService.clearResidual(this);
        handler.post(render);
    }
    @Override public void onPause() { handler.removeCallbacks(render); super.onPause(); }
}
