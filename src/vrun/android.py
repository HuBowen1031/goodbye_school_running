"""Android USB 设备桥。只与显式授权的 VRun 助手通信，设备端保留模拟位置标记。"""
import asyncio
import math
import os
from pathlib import Path
import shutil
import subprocess
import sys

from .device import DeviceError, DeviceStatus, InjectionError, Phase


def adb_path() -> str:
    name = "adb.exe" if sys.platform == "win32" else "adb"
    candidates = [os.getenv("VRUN_ADB")]
    if sys.platform == "win32":
        candidates.append(str(Path(__file__).resolve().parents[2] / "platform-tools" / name))
    for root in [os.getenv("ANDROID_HOME"), os.getenv("ANDROID_SDK_ROOT"),
                 Path(os.environ.get("LOCALAPPDATA", Path.home())) / "Android/Sdk"
                 if sys.platform == "win32" else Path.home() / "Library/Android/sdk"]:
        if root:
            candidates.append(str(Path(root) / "platform-tools" / name))
    candidates.append(shutil.which(name))
    for path in candidates:
        if path and os.path.isfile(path) and os.access(path, os.X_OK):
            return path
    raise DeviceError("找不到 adb，请安装 Android SDK Platform-Tools")


def adb(*args: str, timeout: int = 5) -> str:
    try:
        result = subprocess.run([adb_path(), *args], capture_output=True,
                                encoding="utf-8", errors="replace", timeout=timeout,
                                creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
    except (OSError, subprocess.TimeoutExpired) as e:
        raise DeviceError("ADB 无响应，请检查 USB 连接") from e
    if result.returncode:
        error = result.stderr + result.stdout
        if "unauthorized" in error:
            raise DeviceError("请解锁手机，允许这台 Mac 进行 USB 调试")
        if "more than one" in error:
            raise DeviceError("检测到多台 Android 设备，请只连接一台")
        if "INSTALL_FAILED_ABORTED" in error or "INSTALL_FAILED_USER_RESTRICTED" in error:
            raise DeviceError("手机未确认安装，解锁后请在系统提示中允许安装")
        if "INSTALL_FAILED" in error:
            raise DeviceError("安装失败，请检查手机安装提示和助手签名")
        raise DeviceError("请通过 USB 连接 Android 手机并开启 USB 调试")
    return result.stdout.strip()


def usb_serial() -> str:
    # -d 排除无线设备和模拟器。自动化测试显式指定模拟器序列号。
    serial = os.getenv("VRUN_ANDROID_SERIAL") or adb("-d", "get-serialno")
    if not serial or serial == "unknown" or adb("-s", serial, "get-state") != "device":
        raise DeviceError("Android 离线，请重新连接 USB")
    return serial


def install_helper() -> None:
    apk = Path(__file__).resolve().parents[2] / "dist/VRunHelper.apk"
    if not apk.is_file():
        raise DeviceError("缺少助手安装包，请先运行 scripts/build_android.sh")
    target = ("-s", usb_serial())
    if "Success" not in adb(*target, "install", "-r", str(apk), timeout=60):
        raise DeviceError("安装未确认，请查看手机提示")
    adb(*target, "shell", "am", "start", "-n", "org.vrun.helper/.MainActivity")


class AndroidBridge:
    platform = "android"
    set_timeout = 3
    set_retries = 0

    def __init__(self, on_disconnect=None):
        self._on_disconnect = on_disconnect
        self._status = DeviceStatus()
        self._lock = asyncio.Lock()
        self._writer = self._reader = self._heartbeat = None

    def status(self):
        return self._status

    async def _request(self, line: str):
        async with self._lock:
            if not self._writer:
                raise DeviceError(self._status.error or "Android 未连接，请启动 VRun 助手并刷新")
            try:
                async with asyncio.timeout(self.set_timeout):
                    self._writer.write((line + "\n").encode())
                    await self._writer.drain()
                    reply = await self._reader.readline()
                if not reply:
                    raise EOFError
                if reply != b"OK\n":
                    raise DeviceError(reply.decode(errors="replace").strip())
            except (OSError, EOFError, TimeoutError, ValueError) as e:
                self._status.error = (
                    "助手响应超时，请回到手机助手前台确认清理并刷新"
                    if isinstance(e, TimeoutError)
                    else "USB 通道断开，请检查数据线并启动 VRun 助手后刷新"
                )
                self._disconnect()
                raise DeviceError(self._status.error) from e
            except asyncio.CancelledError:
                self._disconnect()
                raise

    def _disconnect(self):
        if self._writer:
            self._writer.close()
        self._writer = self._reader = None
        self._status.connected = False
        self._status.phase = Phase.DISCONNECTED
        self._status.lat = self._status.lon = None

    async def _keep_alive(self):
        try:
            while True:
                await asyncio.sleep(4)
                await self._request("PING")
        except DeviceError as exc:
            self._status.error = str(exc)
            self._disconnect()
            if self._on_disconnect is not None:
                await self._on_disconnect(self._status.as_event())

    async def connect(self):
        try:
            if self._writer is None:
                serial = await asyncio.to_thread(usb_serial)
                target = ("-s", serial)
                model = await asyncio.to_thread(adb, *target, "shell", "getprop", "ro.product.model")
                self._status.device_name = model or "Android"
                port = await asyncio.to_thread(adb, *target, "forward", "tcp:0", "localabstract:org.vrun.helper.v1")
                try:
                    self._reader, self._writer = await asyncio.open_connection("127.0.0.1", int(port), limit=512)
                finally:
                    # 已建立的连接保持有效，立即移除转发，避免留下可供其他进程使用的端口。
                    await asyncio.to_thread(adb, *target, "forward", "--remove", "tcp:" + port)
            await self._request("PING")
        except (Exception, asyncio.CancelledError):
            await self.aclose()
            raise
        self._status.connected = True
        self._status.phase = Phase.READY
        self._status.error = None
        if self._heartbeat is None or self._heartbeat.done():
            self._heartbeat = asyncio.create_task(self._keep_alive())
        return self._status

    async def refresh(self):
        return await self.connect()

    async def set_location(self, lat: float, lon: float):
        if not (math.isfinite(lat) and math.isfinite(lon) and abs(lat) <= 90 and abs(lon) <= 180):
            raise InjectionError("坐标超出范围")
        try:
            await self._request(f"SET {lat:.9f} {lon:.9f}")
        except DeviceError as exc:
            self._status.error = str(exc)
            self._status.dropped += 1
            raise InjectionError(str(exc)) from exc
        self._status.lat, self._status.lon = lat, lon
        self._status.injected += 1

    async def clear(self):
        try:
            await self._request("CLEAR")
        except DeviceError as exc:
            self._status.error = str(exc)
            return False
        self._status.lat = self._status.lon = self._status.error = None
        return True

    async def aclose(self):
        if self._heartbeat:
            self._heartbeat.cancel()
            await asyncio.gather(self._heartbeat, return_exceptions=True)
            self._heartbeat = None
        self._disconnect()
