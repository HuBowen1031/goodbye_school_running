"""跨语言集成测试。保留真实协议、管道和引擎，只替换设备与静置时长。"""

import asyncio
import sys
from pathlib import Path

from vrun import ipc
from vrun.device import DeviceStatus
from vrun.safety import SafetyGuard
from vrun.session import RunSession


class StubDevice:
    set_timeout = 1
    set_retries = 0

    def __init__(self, audit):
        self.audit = audit
        self.snapshot = DeviceStatus(connected=True, phase="ready", device_name="测试设备")

    def status(self):
        return self.snapshot

    def record(self, line):
        if self.audit:
            with Path(self.audit).open("a", encoding="utf-8") as f:
                print(line, file=f)

    async def connect(self):
        self.snapshot.connected = True

    refresh = connect

    async def set_location(self, lat, lon):
        self.snapshot.lat, self.snapshot.lon = lat, lon
        self.record(f"set {lat} {lon}")

    async def clear(self):
        self.snapshot.lat = self.snapshot.lon = None
        self.record("clear")
        return True

    async def aclose(self):
        self.snapshot.connected = False
        self.record("close")


if __name__ == "__main__":
    # 后备清理也绝不允许访问 USB。
    SafetyGuard._cleanup_via_subprocess = lambda self: False
    from vrun import android, device

    audit = sys.argv[1] if len(sys.argv) > 1 else None

    class AndroidStub(StubDevice):
        platform = "android"

        def __init__(self, **kwargs):
            super().__init__(audit)
            self.snapshot.device_name = "Android 测试机"

    android.AndroidBridge = AndroidStub
    android.install_helper = lambda: None
    device.DeviceBridge = lambda: StubDevice(audit)
    bridge = StubDevice(audit)
    from vrun import session
    session.RunSession = lambda bridge, emit: RunSession(bridge, emit, settle_s=0.05)
    ipc._BRIDGE = bridge
    ipc._SESSION = RunSession(bridge, ipc._make_emitter(),
                              settle_s=float(sys.argv[2]) if len(sys.argv) > 2 else 0.05)
    try:
        asyncio.run(ipc.serve())
    except asyncio.CancelledError:
        sys.exit(130)
