"""发行包离线自检。只导入设备模块，不进行任何 USB 操作。"""
import json
from pathlib import Path
import subprocess
import sys

root = Path(__file__).resolve().parent
if sys.platform == "win32":
    import win32security
    from pymobiledevice3.remote import userspace_tunnel
    from pymobiledevice3.services.dvt.instruments.location_simulation import LocationSimulation

from vrun import android, device, session

for name in ("VRun.exe", "WebView2Loader.dll", "web/index.html", "dist/VRunHelper.apk"):
    if not (root / name).is_file():
        raise FileNotFoundError(name)
data = '{"command":"estimate","speed":10,"distance":3000}\n{"command":"未知指令"}\n'
result = subprocess.run([sys.executable, "-X", "utf8", "-B", "-u", "-m", "vrun", "serve"],
                        input=data, text=True, encoding="utf-8", stdout=subprocess.PIPE,
                        check=True, timeout=45)
estimate, error = map(json.loads, result.stdout.splitlines())
if not (estimate["event"] == "estimate.result" and round(estimate["eta_s"]) == 1089
        and error["event"] == "error" and "未知指令" in error["message"]):
    raise RuntimeError(result.stdout)
if sys.platform == "win32":
    # 首次启动前完成宿主 → 本地页面 → Python → 界面更新全链路检查。
    subprocess.run([str(root / "VRun.exe"), "--self-test"], check=True, timeout=60)
print("依赖、设备库导入、计算、中文消息和管道退出检查通过。未连接手机。")
try:
    print("ADB", android.adb_path())
except device.DeviceError:
    print("未发现 ADB，Android 测试需要 Android SDK Platform-Tools。")
