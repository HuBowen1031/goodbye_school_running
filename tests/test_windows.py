"""Windows 平台边界。可在任意开发主机运行，不访问真实设备。"""

import asyncio
import io
from pathlib import Path
from types import SimpleNamespace

import pytest

from vrun import android, ipc


async def test_windows_pipe_round_trip(monkeypatch):
    # 在无 fileno 的管道上模拟 Windows 标准输入，Selector 不应尝试注册句柄。
    stream = io.StringIO('{"command":"estimate","distance":3000,"speed":10}\n'
                         '{"command":"不存在"}\n')
    monkeypatch.setattr(ipc, "sys", SimpleNamespace(platform="win32", stdin=stream))
    out = io.StringIO()
    assert await asyncio.wait_for(ipc.serve(stream, out), 5) == 0
    out.seek(0)
    assert round(ipc.read_message(out)["eta_s"]) == 1089
    assert "不存在" in ipc.read_message(out)["message"]
    assert ipc.read_message(out) is None


@pytest.mark.parametrize("source", ["ANDROID_HOME", "ANDROID_SDK_ROOT", "LOCALAPPDATA"])
def test_windows_sdk_paths(monkeypatch, tmp_path, source):
    monkeypatch.setattr(android, "sys", SimpleNamespace(platform="win32"))
    for name in ("ANDROID_HOME", "ANDROID_SDK_ROOT", "LOCALAPPDATA", "VRUN_ADB"):
        monkeypatch.delenv(name, raising=False)
    base = tmp_path / "测试 用户"
    monkeypatch.setenv(source, str(base))
    sdk = base / "Android" / "Sdk" if source == "LOCALAPPDATA" else base
    adb = sdk / "platform-tools" / "adb.exe"
    adb.parent.mkdir(parents=True)
    adb.touch(mode=0o755)
    assert Path(android.adb_path()) == adb


@pytest.fixture
def wizard(monkeypatch):
    monkeypatch.syspath_prepend(str(Path(__file__).resolve().parents[1] / "app/VRun.Windows"))
    import iphone_setup
    return iphone_setup


def test_existing_itunes_service_needs_no_install(monkeypatch, wizard):
    monkeypatch.setattr(wizard, "service_state", lambda: "running")
    monkeypatch.setattr(wizard, "webview_available", lambda: True)
    monkeypatch.setattr(wizard, "install", lambda *_: pytest.fail("unexpected install"))
    assert wizard.prepare_pc()


def test_missing_components_rechecked(monkeypatch, wizard):
    installed = []
    monkeypatch.setattr(wizard, "webview_available", lambda: wizard.WEBVIEW in installed)
    monkeypatch.setattr(wizard, "service_state", lambda: "running" if wizard.APPLE in installed else "missing")

    def install(component, detected):
        assert not detected()
        installed.append(component)
        return detected()

    monkeypatch.setattr(wizard, "install", install)
    assert wizard.prepare_pc()
    assert installed == [wizard.WEBVIEW, wizard.APPLE]


def test_stopped_service_does_not_reinstall(monkeypatch, wizard):
    monkeypatch.setattr(wizard, "service_state", lambda: "inactive")
    monkeypatch.setattr(wizard, "webview_available", lambda: True)
    monkeypatch.setattr(wizard, "install", lambda *_: pytest.fail("unexpected install"))
    monkeypatch.setattr(wizard, "confirm", lambda _: False)
    assert not wizard.prepare_pc()


def test_winget_requires_consent_and_recheck(monkeypatch, wizard, tmp_path):
    from unittest.mock import Mock
    alias = tmp_path / "Microsoft/WindowsApps/winget.exe"
    alias.parent.mkdir(parents=True)
    alias.touch()
    monkeypatch.setenv("LOCALAPPDATA", str(tmp_path))
    run = Mock(return_value=SimpleNamespace(returncode=1))
    monkeypatch.setattr(wizard.subprocess, "run", run)
    answers = iter([False, False, True, False])
    monkeypatch.setattr(wizard, "confirm", lambda _: next(answers))
    assert not wizard.install(wizard.APPLE, lambda: False)
    run.assert_not_called()
    assert not wizard.install(wizard.APPLE, lambda: False)
    run.assert_called_once_with([str(alias), "install", "--id", "9NP83LWLPZ9K", "--exact",
                                 "--source", "msstore", "--no-upgrade"], check=False)


@pytest.fixture
def mock_phone(monkeypatch):
    from unittest.mock import AsyncMock, MagicMock
    from pymobiledevice3 import lockdown, usbmux
    from pymobiledevice3.services import amfi
    client = MagicMock(product_type="iPhone17,1", product_version="17.4")
    client.get_developer_mode_status = AsyncMock(return_value=True)
    phone = SimpleNamespace(is_usb=True, serial="usb")
    wifi = SimpleNamespace(is_usb=False, serial="wifi")
    ls = AsyncMock(return_value=[wifi, phone])
    create = AsyncMock(return_value=client)
    reveal = AsyncMock()
    monkeypatch.setattr(usbmux, "list_devices", ls)
    monkeypatch.setattr(lockdown, "create_using_usbmux", create)
    monkeypatch.setattr(amfi, "AmfiService", lambda _: SimpleNamespace(reveal_developer_mode_option_in_ui=reveal))
    return SimpleNamespace(ls=ls, create=create, client=client, reveal=reveal, phone=phone, wifi=wifi)


async def test_iphone_usb_only_and_single_device(mock_phone):
    from vrun.device import check_iphone_usb, DeviceNotFound
    for devices in ([mock_phone.wifi], [mock_phone.phone, mock_phone.phone]):
        mock_phone.ls.return_value = devices
        with pytest.raises(DeviceNotFound):
            await check_iphone_usb(lambda _: True)
    mock_phone.create.assert_not_called()


async def test_iphone_wizard_checks_and_closes(mock_phone):
    from vrun.device import check_iphone_usb, DeviceError
    assert await check_iphone_usb(lambda _: False) == "17.4"
    mock_phone.create.assert_awaited_once_with(serial="usb", connection_type="USB", autopair=True, pair_timeout=60)
    mock_phone.client.__aexit__.assert_awaited_once()
    mock_phone.client.product_version = "17.3.1"
    with pytest.raises(DeviceError, match="17.4"):
        await check_iphone_usb(lambda _: True)
    mock_phone.client.product_version = "26.1"
    mock_phone.client.get_developer_mode_status.return_value = False
    for consent in [False, True]:
        with pytest.raises(DeviceError, match="开发者模式"):
            await check_iphone_usb(lambda _: consent)
        assert mock_phone.reveal.await_count == int(consent)
    assert mock_phone.client.__aexit__.await_count == 4


async def test_iphone_tunnel_reopens_with_same_usb_identity(monkeypatch):
    from unittest.mock import MagicMock, AsyncMock
    from pymobiledevice3.remote import userspace_tunnel
    from vrun import device
    monkeypatch.setattr(device, "platform", SimpleNamespace(system=lambda: "Windows"))
    factory = MagicMock(side_effect=[MagicMock(), MagicMock()])
    monkeypatch.setattr(userspace_tunnel, "UserspaceRsdTunnel", factory)
    bridge = device.DeviceBridge()
    for _ in range(2):
        bridge._lockdown = SimpleNamespace(udid="usb", close=AsyncMock())
        await bridge._ensure_tunnel()
        tunnel = bridge._userspace
        factory.assert_called_with(serial="usb", remotepairing_fallback=False)
        await bridge.aclose()
        tunnel.__aexit__.assert_awaited_once()
        assert bridge._userspace is None
    assert factory.call_count == 2
