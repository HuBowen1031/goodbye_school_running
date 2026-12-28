"""Android 的本地协议和清理边界，测试不会接触真实 USB 设备。"""
import asyncio
from types import SimpleNamespace
from unittest.mock import AsyncMock, Mock

import pytest

from vrun import android, ipc
from vrun.device import DeviceError, InjectionError
from vrun.safety import SafetyGuard


def test_usb_selection(monkeypatch):
    monkeypatch.delenv("VRUN_ANDROID_SERIAL", raising=False)
    adb = Mock(side_effect=["usb1", "device"])
    monkeypatch.setattr(android, "adb", adb)
    assert android.usb_serial() == "usb1"
    assert adb.call_args_list[0].args == ("-d", "get-serialno")
    assert adb.call_args_list[1].args == ("-s", "usb1", "get-state")


@pytest.mark.parametrize("error,detail", [("unauthorized", "允许"), ("more than one device", "多台"),
                                         ("no devices", "USB")])
def test_usb_errors(monkeypatch, error, detail):
    monkeypatch.setattr(android, "adb_path", lambda: "adb")
    monkeypatch.setattr(android.subprocess, "run", lambda *a, **kw:
                        SimpleNamespace(returncode=1, stdout="", stderr=error))
    with pytest.raises(DeviceError, match=detail):
        android.usb_serial()


async def test_android_transport(monkeypatch):
    commands = []

    async def phone(reader, writer):
        try:
            while line := await reader.readline():
                commands.append(line.decode().strip())
                writer.write(b"OK\n")
                await writer.drain()
        finally:
            writer.close()

    server = await asyncio.start_server(phone, "127.0.0.1", 0)
    port = str(server.sockets[0].getsockname()[1])
    adb = Mock(side_effect=["测试手机", port, ""])
    monkeypatch.setattr(android, "adb", adb)
    monkeypatch.setattr(android, "usb_serial", lambda: "serial")
    b = android.AndroidBridge()
    async with server:
        try:
            assert (await b.connect()).connected
            assert adb.call_args_list[-1].args == ("-s", "serial", "forward", "--remove", "tcp:" + port)
            await b.set_location(30.5, 104.1)
            assert b.status().lat == 30.5 and b.status().injected == 1
            with pytest.raises(InjectionError):
                await b.set_location(float("nan"), 104)
            assert await b.clear()
            assert b.status().lat is None
            assert commands == ["PING", "SET 30.500000000 104.100000000", "CLEAR"]
        finally:
            await b.aclose()
        assert not b.status().connected
        assert not await b.clear()


async def test_android_refusal_and_disconnect():
    b = android.AndroidBridge()
    b._writer = Mock(drain=AsyncMock())
    b._reader = Mock(readline=AsyncMock(side_effect=["拒绝模拟位置\n".encode(), b""]))
    with pytest.raises(InjectionError, match="拒绝模拟位置"):
        await b.set_location(30, 104)
    assert b.status().lat is None and b.status().dropped == 1
    assert not await b.clear()
    assert b._writer is None
    assert "USB" in b.status().error
    b._writer = Mock(drain=AsyncMock())
    b._reader = Mock(readline=AsyncMock(side_effect=TimeoutError))
    assert not await b.clear()
    assert "超时" in b.status().error


async def test_platform_switch(monkeypatch):
    monkeypatch.setattr(ipc, "_SESSION", SimpleNamespace(needs_cleanup=True))
    bridge = SimpleNamespace(aclose=AsyncMock())
    monkeypatch.setattr(ipc, "_BRIDGE", bridge)
    with pytest.raises(ipc.ProtocolError, match="清理"):
        await ipc.dispatch({"command": "device.status", "platform": "android"})
    bridge.aclose.assert_not_called()
    ipc._SESSION.needs_cleanup = False
    await ipc._select_platform("android")
    bridge.aclose.assert_awaited_once()
    assert ipc._SESSION is None and isinstance(ipc._BRIDGE, android.AndroidBridge)
    with pytest.raises(ipc.ProtocolError):
        await ipc._select_platform("bad")
    await ipc._select_platform("ios")
    assert ipc._BRIDGE is None


def test_android_never_clears_iphone(monkeypatch):
    guard = SafetyGuard(android.AndroidBridge())
    fallback = Mock()
    monkeypatch.setattr(guard, "_cleanup_via_subprocess", fallback)
    assert not guard._cleanup_without_loop()
    fallback.assert_not_called()
