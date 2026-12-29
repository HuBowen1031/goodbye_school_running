"""``python -m vrun`` 入口。

真正的实现在 :mod:`vrun.cli` —— 这里只做转发，避免把参数解析写进包根。
"""

from __future__ import annotations

import sys

from .cli import main

if __name__ == "__main__":
    if sys.platform == "win32":
        # 与 pymobiledevice3 的 Windows DTX 传输一致。标准流始终使用 UTF-8，
        # 即使父进程从中文系统的旧代码页启动。
        import asyncio
        asyncio.set_event_loop_policy(asyncio.WindowsSelectorEventLoopPolicy())
        for stream in (sys.stdin, sys.stdout, sys.stderr):
            if stream is not None:
                stream.reconfigure(encoding="utf-8")
    sys.exit(main())
