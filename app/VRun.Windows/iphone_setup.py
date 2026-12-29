"""Windows 发行包的 iPhone 启动向导。使用内置 Python，WebView2 未装时也可运行。"""
import asyncio
import ctypes
import os
from pathlib import Path
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parent
SERVICE = "Apple Mobile Device Service"
APPLE = ("Apple 设备", "msstore", "9NP83LWLPZ9K", "https://apps.microsoft.com/detail/9np83lwlpz9k")
WEBVIEW = ("Microsoft Edge WebView2 Runtime", "winget", "Microsoft.EdgeWebView2Runtime",
           "https://developer.microsoft.com/microsoft-edge/webview2/#download-section")


def webview_available():
    # 使用与 WPF 相同的加载器，同时支持单用户和全机安装。
    loader = ctypes.WinDLL(str(ROOT / "WebView2Loader.dll"))
    version = ctypes.c_void_p()
    detect = loader.GetAvailableCoreWebView2BrowserVersionString
    detect.argtypes = (ctypes.c_wchar_p, ctypes.POINTER(ctypes.c_void_p))
    detect.restype = ctypes.c_long
    result = detect(None, ctypes.byref(version))
    try:
        return result == 0 and bool(version.value and ctypes.wstring_at(version))
    finally:
        if version.value:
            ctypes.windll.ole32.CoTaskMemFree(version)


def service_state():
    import win32service as scm
    import pywintypes

    manager = scm.OpenSCManager(None, None, scm.SC_MANAGER_CONNECT)
    try:
        try:
            service = scm.OpenService(manager, SERVICE, scm.SERVICE_QUERY_STATUS)
        except pywintypes.error as exc:
            if exc.winerror == 1060:  # ERROR_SERVICE_DOES_NOT_EXIST
                return "missing"
            raise
        try:
            return "running" if scm.QueryServiceStatus(service)[1] == scm.SERVICE_RUNNING else "inactive"
        finally:
            scm.CloseServiceHandle(service)
    finally:
        scm.CloseServiceHandle(manager)


def confirm(question):
    return input(question + " [y/N] ").strip().lower() in ("y", "yes", "是")


def install(component, detected):
    name, source, package, url = component
    print(f"缺少 {name}。安装需要联网，可能弹出系统授权或许可提示。")
    # 只调用系统的应用执行别名，不从解压目录或当前目录搜索同名程序。
    winget = Path(os.environ["LOCALAPPDATA"]) / "Microsoft/WindowsApps/winget.exe"
    if winget.exists() and confirm(f"通过 WinGet 从 {source} 安装 {name}？"):
        try:
            result = subprocess.run([str(winget), "install", "--id", package, "--exact",
                                     "--source", source, "--no-upgrade"], check=False)
            if result.returncode == 0:
                for _ in range(15):
                    if detected():
                        return True
                    time.sleep(1)
            else:
                print(f"WinGet 返回 0x{result.returncode & 0xffffffff:08X}。")
        except OSError as exc:
            print(exc)
    if detected():
        return True
    print(f"官方下载地址  {url}")
    if not confirm(f"打开 {name} 官方页面手动安装？"):
        return False
    os.startfile(url)
    input("安装完成后按回车重新检测。如需重启，请重启后重新运行本向导。")
    return detected()


def prepare_pc():
    if not webview_available() and not install(WEBVIEW, webview_available):
        print("未检测到 WebView2。请安装 Evergreen 运行时后重试。")
        return False
    print("✓ WebView2 可用")
    if service_state() == "missing" and not install(APPLE, lambda: service_state() != "missing"):
        print("未检测到 Apple 移动设备服务。请安装或修复「Apple 设备」，打开一次后重试。")
        return False
    if service_state() != "running":
        print(f"{SERVICE} 已安装，当前未运行。请在 Windows 服务中启动它。")
        if not confirm("打开 Windows 服务管理器？"):
            return False
        os.startfile(str(Path(os.environ["SystemRoot"]) / "System32/services.msc"))
        input("服务启动后按回车重新检测。")
        if service_state() != "running":
            print("服务仍未运行。请重启电脑或修复 Apple 设备支持组件。")
            return False
    print("✓ Apple 移动设备服务正在运行")
    return True


async def prepare_phone():
    from vrun.device import DeviceError, check_iphone_usb
    print("\n请只连接一台 iPhone，保持解锁，在手机上确认「信任此电脑」。")
    while True:
        try:
            version = await check_iphone_usb(confirm)
            print(f"✓ 已配对 iOS {version}，开发者模式已开启。正在打开 VRun 并检查开发通道…")
            return True
        except DeviceError as exc:
            print(exc)
            if not confirm("准备好后重新检测？"):
                return False


def main():
    print("VRun  ·  iPhone USB 连接检查\n")
    if sys.argv[1:] == ["--check"]:
        # 可在没有 iPhone、没有 Apple 软件的 Windows CI 主机上验证原生依赖。
        from pymobiledevice3.services.amfi import AmfiService
        from pymobiledevice3.remote.userspace_tunnel import UserspaceRsdTunnel
        from vrun.device import check_iphone_usb
        print("Apple service", service_state())
        print("WebView2", webview_available())
        return 0
    if not prepare_pc():
        return 1
    asyncio.set_event_loop_policy(asyncio.WindowsSelectorEventLoopPolicy())
    return 0 if asyncio.run(prepare_phone()) else 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (KeyboardInterrupt, EOFError):
        sys.exit(1)
    except Exception as exc:
        print(f"启动检查失败（{type(exc).__name__}）{exc}")
        sys.exit(1)
