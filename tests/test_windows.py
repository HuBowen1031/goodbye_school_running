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
