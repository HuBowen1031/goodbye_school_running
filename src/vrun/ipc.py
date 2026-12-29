"""ipc.py —— JSON Lines 协议（GUI ⇄ 侧车）★

职责
    works.md §4.2 协议的一行一条编解码、命令分发表、以及侧车的 stdio 服务循环。
    **纯编排，不含业务公式** —— 任何数值都来自 :mod:`vrun.estimate` 等 ① 纯计算层。

为什么用 stdio 管道而不是 UNIX socket
    GUI 用 ``Process`` 启动侧车，生命周期天然绑定：
    **GUI 退出 → 管道断开 → 侧车读到 EOF → 自动清理**。
    少一个 socket 文件、少一层权限问题。

命令参数均为顶层字段。预置异步静置，期间仍接受停止和紧急清理。
会话引擎在单独线程运行，读管道也不能阻塞处理注入和进度的事件循环。

三条容易踩的坑（都来自 file-manifest §4.3.1）
    ① **每行必须 flush。** 缓冲会让 ``tick`` 在管道里攒够 4 KB 才吐出来，
       GUI 上的表现是「按了开始以后两分钟才开始动」——极难排查。
    ② **中文必须 ``ensure_ascii=False``。** 否则日志里全是 ``\\uXXXX``，出问题时没法读。
    ③ **事件不带 id 配对。** 因为同一时刻只可能有一个会话
       （works.md §5.7 运行中锁定滑块），天然串行，不需要请求-响应配对。
"""

from __future__ import annotations

import asyncio
import io
import json
import os
import stat
import sys
from typing import Any, Awaitable, Callable, Optional, TextIO

from .estimate import estimate as _estimate, profile_for_speed
from .profile import SpeedProfile

# ══════════════════════════════════════════════════════════════
#  协议常量
# ══════════════════════════════════════════════════════════════

# GUI → 侧车 的命令名（works.md §4.2）
CMD_ROUTE_SET = "route.set"
CMD_RUN_PREPARE = "run.prepare"
CMD_RUN_START = "run.start"
CMD_RUN_PAUSE = "run.pause"
CMD_RUN_RESUME = "run.resume"
CMD_RUN_STOP = "run.stop"
CMD_DEVICE_CLEANUP = "device.cleanup"
CMD_DEVICE_STATUS = "device.status"
CMD_DEVICE_INSTALL = "device.install"
CMD_ESTIMATE = "estimate"

# 实测 macOS 回落到用户态隧道需要 10.39 秒。首次清理和刷新共用建连预算。
DEVICE_CONNECT_TIMEOUT_S = 20

COMMANDS: tuple[str, ...] = (
    CMD_ROUTE_SET, CMD_RUN_PREPARE, CMD_RUN_START,
    CMD_RUN_PAUSE, CMD_RUN_RESUME, CMD_RUN_STOP,
    CMD_DEVICE_CLEANUP, CMD_DEVICE_STATUS, CMD_DEVICE_INSTALL, CMD_ESTIMATE,
)

# 侧车 → GUI 的事件名
EV_TICK = "tick"
EV_PROGRESS = "progress"
EV_DEVICE = "device"
EV_ERROR = "error"
EV_ESTIMATE_RESULT = "estimate.result"

EVENTS: tuple[str, ...] = (
    EV_TICK, EV_PROGRESS, EV_DEVICE, EV_ERROR, EV_ESTIMATE_RESULT,
)

# 错误码
ERR_BAD_JSON = "bad_json"
ERR_BAD_COMMAND = "bad_command"
ERR_BAD_ARGS = "bad_args"
ERR_NOT_IMPLEMENTED = "not_implemented"


class ProtocolError(Exception):
    """协议层错误。**一定**要带上 ``hint`` —— 报错要能指导下一步动作。"""

    def __init__(self, code: str, message: str, hint: str = "") -> None:
        super().__init__(message)
        self.code = code
        self.message = message
        self.hint = hint

    def to_event(self) -> dict:
        return {"event": EV_ERROR, "code": self.code,
                "message": self.message, "hint": self.hint}


# ══════════════════════════════════════════════════════════════
#  编解码
# ══════════════════════════════════════════════════════════════

def read_message(stream: TextIO) -> Optional[dict]:
    """读一行 → dict。

    - **EOF** 返回 ``None``（调用方据此退出服务循环）
    - **空行**跳过 —— GUI 调试时容易多敲回车，不该因此崩掉
    - **JSON 非法**抛 :class:`ProtocolError`，由上层转成 ``error`` 事件

    ⚠️ 必须是**单行**读取。JSON Lines 的全部约定就压在这一行上，
    换成 ``readline()`` 之外的任何方式都会破坏流式语义。
    """
    while True:
        line = stream.readline()
        if line == "":                       # EOF
            return None
        line = line.strip()
        if not line:                          # 空行，跳过
            continue
        try:
            obj = json.loads(line)
        except json.JSONDecodeError as exc:
            raise ProtocolError(
                ERR_BAD_JSON,
                f"收到非法 JSON：{exc}",
                "协议是一行一条 JSON。检查 GUI 是否把多个对象写进了同一行。",
            ) from exc
        if not isinstance(obj, dict):
            raise ProtocolError(
                ERR_BAD_JSON,
                f"期望 JSON 对象，收到 {type(obj).__name__}",
                "每行必须是一个对象，如 {\"command\": \"estimate\", ...}",
            )
        return obj


def write_message(stream: TextIO, obj: dict) -> None:
    """写一行 JSON + ``\\n`` 并 **flush**。

    flush 不是优化，是**正确性要求**（见模块 docstring 坑 ①）。
    """
    stream.write(json.dumps(obj, ensure_ascii=False) + "\n")
    stream.flush()


def event(name: str, **payload: Any) -> dict:
    """构造事件包：``{"event": 名字, ...}``。"""
    return {"event": name, **payload}


# ══════════════════════════════════════════════════════════════
#  分发
# ══════════════════════════════════════════════════════════════

Handler = Callable[[dict], Awaitable[Optional[dict]]]


async def _handle_estimate(payload: dict) -> Optional[dict]:
    """``estimate`` —— ★ 面板的唯一数据源，**纯计算，不碰设备**。

    载荷（works.md §4.2）：``{speed, distance, noise, sample_rate, profile, seed}``

    为什么要做成同步可测的一条分支：
    works.md §5.6 要求「拖动时用 GUI 的闭式解，松手 250 ms 后用这里的精确值」，
    而 §5.7 要求「没连 iPhone 时面板完全可用」。
    两者的技术前提就是这条分支**不 import 设备层**。
    """
    try:
        speed = float(payload.get("speed", 10.0))
        distance = float(payload.get("distance", 3000.0))
        noise = str(payload.get("noise", "realistic"))
        rate = float(payload.get("sample_rate", 1.0))
        seed = int(payload.get("seed", 0))
        raw_profile = payload.get("profile")
        profile = SpeedProfile(**raw_profile) if isinstance(raw_profile, dict) else None
        result = _estimate(speed_kmh=speed, distance_m=distance,
                           noise_level=noise, sample_rate=rate,
                           profile=profile, seed=seed)
    except (ValueError, TypeError, OverflowError) as exc:
        # ⚠️ 必须在**这里**转成协议错误。若放任 ValueError 逃逸，
        # serve() 的兜底会把它标成 "internal / 这是侧车的 bug，请反馈" ——
        # 但传错参数是**调用方**的问题，标错方向会让人白忙一场。
        raise ProtocolError(
            ERR_BAD_ARGS,
            f"参数不合法：{exc}",
            "speed > 0、distance > 0、sample_rate > 0；"
            "noise 只能是 off / realistic / harsh。",
        ) from exc

    return event(
        EV_ESTIMATE_RESULT,
        speed_kmh=result.speed_kmh,
        distance_m=result.distance_m,
        noise_level=result.noise_level,
        sample_rate=result.sample_rate,
        pace_s_per_km=result.pace_s_per_km,
        pace_str=result.pace_str,
        eta_naive_s=result.eta_naive_s,
        eta_s=result.eta_s,
        eta_closed_form_s=result.eta_closed_form_s,
        eta_str=result.eta_str,
        sigma_v=result.sigma_v,
        band_1sigma=list(result.band_1sigma) if result.band_1sigma else None,
        band_2sigma=list(result.band_2sigma) if result.band_2sigma else None,
        safety=result.safety,
        v_lo=result.v_lo,
        v_hi=result.v_hi,
        clamp_enabled=result.clamp_enabled,
        verdict=result.verdict,
    )


async def _handle_device_status(payload: dict) -> Optional[dict]:  # noqa: ARG001
    """``device.status`` —— M2 已实装：真实探测并回报。

    ⚠️ 分层纪律的关键动作在这里：设备层的 import 放在**函数体内**，
    不是模块顶层。这样 ``import vrun.ipc``（进而 ``vrun serve``）
    **不会**把 pymobiledevice3 拖进来 —— 没插手机时侧车照样能起，
    面板的数学仍然完全可用（works.md §5.7）。
    ``tests/test_device.py::test_pure_layer_never_imports_pymobiledevice3``
    是这条纪律的回归护栏。
    """
    try:
        from .device import DeviceBridge
    except ImportError as exc:
        return event(EV_DEVICE, connected=False, ddi_mounted=False,
                     tunnel_up=False, phase="disconnected",
                     error=f"设备层不可用：{exc}")

    bridge = _shared_bridge()
    try:
        await asyncio.wait_for(bridge.refresh(), timeout=DEVICE_CONNECT_TIMEOUT_S)
    except Exception as exc:
        # ★ 探测失败**不算协议错误**：GUI 需要看到「没连 + 为什么」，
        #   而不是收到一个 exception 事件。状态查询失败是常态，不是故障。
        return event(EV_DEVICE, connected=False, ddi_mounted=False,
                     tunnel_up=False, phase=bridge.status().phase,
                     device_name=bridge.status().device_name,
                     injected=bridge.status().injected,
                     dropped=bridge.status().dropped,
                     error=str(exc) or "设备状态查询超时")
    return event(EV_DEVICE, **bridge.status().as_event())


async def _handle_device_cleanup(payload: dict) -> Optional[dict]:  # noqa: ARG001
    """有会话时先停引擎，再清位置。启动清理和失败重试也需要真实回执。"""
    bridge = _shared_bridge()
    if _SESSION is not None and _SESSION.needs_cleanup:
        result = await _SESSION.cleanup(close=False)
        cleared = result["cleared"]
    else:
        try:
            await asyncio.wait_for(bridge.connect(), timeout=DEVICE_CONNECT_TIMEOUT_S)
        except Exception as exc:
            return event(EV_DEVICE, connected=False, tunnel_up=False,
                         phase=bridge.status().phase, cleared=False,
                         error=f"连不上设备，未执行清除：{exc or '连接超时'}")
        cleared = await bridge.clear()
        if not cleared:
            await bridge.aclose()
    return event(EV_DEVICE, cleared=cleared, **bridge.status().as_event())


#: 侧车进程内的**单一**设备桥与**单一**会话。
#:
#: 为什么必须是单例：
#:   ① 隧道是**进程级单例**（PyTCP 网络栈全局唯一），第二次建隧道会直接失败。
#:   ② works.md §5.7 已锁定 —— 同一时刻只可能有一个会话，天然串行。
_BRIDGE = None
_SESSION = None


async def _select_platform(platform: str):
    """只在设备命令中选平台。运行或保留末点期间不得更换清理对象。"""
    global _BRIDGE, _SESSION
    if platform not in ("ios", "android"):
        raise ProtocolError(ERR_BAD_ARGS, "未知设备平台")
    if platform == getattr(_BRIDGE, "platform", "ios"):
        return
    if _SESSION is not None and _SESSION.needs_cleanup:
        raise ProtocolError(ERR_BAD_ARGS, "切换设备前请清理模拟位置")
    if _BRIDGE is not None:
        await _BRIDGE.aclose()
    reset_shared_state()
    if platform == "android":
        from .android import AndroidBridge
        _BRIDGE = AndroidBridge(on_disconnect=lambda snapshot: _emit_event(EV_DEVICE, snapshot))


async def _handle_device_install(payload: dict):
    if payload.get("platform") != "android":
        raise ProtocolError(ERR_BAD_ARGS, "仅 Android 支持安装助手")
    if (_SESSION is not None and _SESSION.needs_cleanup) or _shared_bridge().status().connected:
        raise ProtocolError(ERR_BAD_ARGS, "请在未连接助手且已清理时安装")
    from .android import install_helper
    from .device import DeviceError
    try:
        await asyncio.to_thread(install_helper)
    except DeviceError as exc:
        return event(EV_DEVICE, connected=False, error=str(exc))
    return event(EV_DEVICE, connected=False, message="助手已安装，请在手机选择模拟位置应用，启动 USB 服务后刷新")


def _shared_bridge():
    global _BRIDGE
    if _BRIDGE is None:
        from .device import DeviceBridge

        _BRIDGE = DeviceBridge()
    return _BRIDGE


def reset_shared_state() -> None:
    """清空进程内的单例桥与单例会话。**测试专用。**

    为什么需要它
        隧道是**进程级单例**（PyTCP 网络栈全局唯一）。测试里若让
        ``device.status`` 真的去连真机，会① 依赖「手机在不在」，
        ② 建完隧道又被下一条用例抢走，表现为**随机卡死**。

        所以设备层的单测一律先注入假 bridge（``_BRIDGE = FakeBridge()``），
        跑完调本函数还原 —— 测试之间彻底不共享设备状态。
    """
    global _BRIDGE, _SESSION
    _BRIDGE = None
    _SESSION = None


def _shared_session(emit):
    global _SESSION
    if _SESSION is None:
        from .session import RunSession

        _SESSION = RunSession(bridge=_shared_bridge(), emit=emit)
    return _SESSION


# ── run.* —— M2 实装 ──────────────────────────────────────
#
# emit 由 serve() 注入：把事件写成一行 JSON 推给 GUI。
# 「每行 flush」是硬要求（§4.3）—— 不 flush 会让 tick 在管道里攒满 4 KB
# 才吐出来，GUI 上的表现是「按了开始以后两分钟才开始动」。

async def _emit_event(name: str, payload: dict, out=None) -> None:
    stream = out if out is not None else _OUT_STREAM[0]
    if stream is None:
        return
    write_message(stream, event(name, **payload))


#: serve() 把输出流挂在这里。模块级单槽位，不是全局可变状态满天飞。
_OUT_STREAM: list = [None]


async def _handle_route_set(payload: dict) -> Optional[dict]:
    points = payload.get("points")
    if not isinstance(points, list):
        raise ProtocolError(ERR_BAD_ARGS, "route.set 需要 `points` 数组",
                            "格式：{\"command\":\"route.set\",\"points\":[[lat,lon],…]}")
    try:
        sess = _shared_session(_make_emitter())
        sess.set_route(points)
    except Exception as exc:
        raise ProtocolError(ERR_BAD_ARGS, str(exc),
                            "路线至少 2 个点，且必须先 stop/cleanup。") from exc
    return event(EV_PROGRESS, route_points=len(points))


async def _handle_run_prepare(payload: dict) -> Optional[dict]:
    sess = _shared_session(_make_emitter())
    try:
        sess.configure(**_run_config(payload))
        return event(EV_PROGRESS, **(await sess.prepare()))
    except Exception as exc:
        raise ProtocolError(ERR_BAD_ARGS, str(exc),
                            "先发 route.set 再发 run.prepare。") from exc


async def _handle_run_start(payload: dict) -> Optional[dict]:
    sess = _shared_session(_make_emitter())
    try:
        params = _run_config(payload, sess) if len(payload) > 1 else {}
        return event(EV_PROGRESS, **(await sess.start(**params)))
    except Exception as exc:
        raise ProtocolError(ERR_BAD_ARGS, str(exc),
                            "必须先 run.prepare 再 run.start。") from exc


async def _handle_run_pause(payload: dict) -> Optional[dict]:  # noqa: ARG001
    sess = _shared_session(_make_emitter())
    try:
        return event(EV_PROGRESS, **(await sess.pause()))
    except Exception as exc:
        raise ProtocolError(ERR_BAD_ARGS, str(exc)) from exc


async def _handle_run_resume(payload: dict) -> Optional[dict]:  # noqa: ARG001
    sess = _shared_session(_make_emitter())
    try:
        return event(EV_PROGRESS, **(await sess.resume()))
    except Exception as exc:
        raise ProtocolError(ERR_BAD_ARGS, str(exc)) from exc


async def _handle_run_stop(payload: dict) -> Optional[dict]:  # noqa: ARG001
    sess = _shared_session(_make_emitter())
    try:
        return event(EV_PROGRESS, **(await sess.stop()))
    except Exception as exc:
        raise ProtocolError(ERR_BAD_ARGS, str(exc)) from exc


def _make_emitter():
    async def emit(name: str, payload: dict) -> None:
        await _emit_event(name, payload)
    return emit


def _run_config(payload: dict, session=None) -> dict:
    """预置时给出完整默认值，兼容开始时才提交参数的旧客户端。"""
    from .noise import GPSNoise

    base = session.profile if session else SpeedProfile()
    if "profile" in payload:
        base = SpeedProfile(**payload["profile"])
    speed = float(payload.get("speed", base.v_bar))
    rate = float(payload.get("sample_rate", session.sample_rate if session else 1))
    noise = session.noise if session else None
    level = payload.get("noise", noise.level if noise else "realistic")
    seed = int(payload.get("seed", noise.seed if noise else 0))
    return dict(profile=profile_for_speed(speed, base), sample_rate=rate,
                noise=GPSNoise(level=level, sample_rate=rate, seed=seed))


HANDLERS: dict[str, Handler] = {
    CMD_ESTIMATE: _handle_estimate,
    CMD_DEVICE_STATUS: _handle_device_status,
    CMD_DEVICE_INSTALL: _handle_device_install,
    CMD_ROUTE_SET: _handle_route_set,
    CMD_RUN_PREPARE: _handle_run_prepare,
    CMD_RUN_START: _handle_run_start,
    CMD_RUN_PAUSE: _handle_run_pause,
    CMD_RUN_RESUME: _handle_run_resume,
    CMD_RUN_STOP: _handle_run_stop,
    CMD_DEVICE_CLEANUP: _handle_device_cleanup,
}


async def dispatch(message: dict) -> Optional[dict]:
    """把一条命令派发给对应处理器。

    返回 ``None`` 表示**这条命令没有响应**（合法：``run.pause`` 之类只需回 ack）。
    抛 :class:`ProtocolError` 表示**出错** —— 由 :func:`serve` 转成 ``error`` 事件。
    """
    name = message.get("command")
    if not isinstance(name, str):
        raise ProtocolError(
            ERR_BAD_COMMAND,
            "消息里没有 `command` 字段。",
            "命令格式：{\"command\": \"estimate\", \"speed\": 10.0, ...}",
        )
    handler = HANDLERS.get(name)
    if handler is None:
        raise ProtocolError(
            ERR_BAD_COMMAND,
            f"未知命令 {name!r}。",
            f"可选命令：{', '.join(COMMANDS)}",
        )
    if name in (CMD_DEVICE_STATUS, CMD_DEVICE_CLEANUP, CMD_DEVICE_INSTALL) and "platform" in message:
        await _select_platform(message["platform"])
    return await handler(message)


# ══════════════════════════════════════════════════════════════
#  服务循环
# ══════════════════════════════════════════════════════════════

async def _messages(stream: TextIO):
    """管道由事件循环监听。不能让阻塞的 readline 占住主线程或卡住退出。"""
    transport = None
    reader = None
    # Windows 的 Selector 事件循环不支持匿名管道，沿用下方的工作线程读取。
    if sys.platform != "win32" and stream is sys.stdin and not stat.S_ISREG(os.fstat(stream.fileno()).st_mode):
        reader = asyncio.StreamReader(limit=8 * 1024 * 1024)
        transport, _ = await asyncio.get_running_loop().connect_read_pipe(
            lambda: asyncio.StreamReaderProtocol(reader), stream.buffer)
    try:
        while True:
            try:
                if reader is not None:
                    raw = await reader.readline()
                    if not raw:
                        return
                    if not raw.strip():
                        continue
                    message = read_message(io.StringIO(raw.decode("utf-8")))
                else:
                    message = await asyncio.to_thread(read_message, stream)
            except UnicodeDecodeError:
                yield ProtocolError(ERR_BAD_JSON, "协议只接受 UTF-8 编码的 JSON")
                continue
            except ProtocolError as exc:
                yield exc
                continue
            if message is None:
                return
            yield message
    finally:
        if transport is not None:
            transport.close()


async def serve(
    stdin: Optional[TextIO] = None,
    stdout: Optional[TextIO] = None,
) -> int:
    """处理 JSON Lines。静置可中断，主管道关闭或任务取消时先清理再退出。"""
    stdin = stdin if stdin is not None else sys.stdin
    stdout = stdout if stdout is not None else sys.stdout
    _OUT_STREAM[0] = stdout
    preparing = None

    async def respond(message: dict) -> None:
        try:
            response = await dispatch(message)
        except ProtocolError as exc:
            response = exc.to_event()
        except Exception as exc:
            response = ProtocolError(
                "internal", f"处理 {message.get('command')!r} 时异常：{exc}",
                "请检查侧车日志。",
            ).to_event()
        if response is not None:
            if response["event"] == EV_ERROR:
                response["command"] = message.get("command")
            write_message(stdout, response)

    async def cancel_prepare() -> None:
        if preparing is not None:
            preparing.cancel()
            await asyncio.gather(preparing, return_exceptions=True)

    try:
        async for msg in _messages(stdin):
            if isinstance(msg, ProtocolError):
                write_message(stdout, msg.to_event())
                continue
            cmd = msg.get("command")
            if preparing is not None and preparing.done():
                await preparing
                preparing = None
            if preparing is not None:
                if cmd in (CMD_DEVICE_CLEANUP, CMD_RUN_STOP):
                    await cancel_prepare()
                    preparing = None
                elif cmd != CMD_ESTIMATE:
                    write_message(stdout, event(EV_ERROR, code=ERR_BAD_ARGS, command=cmd,
                                                message="起点正在静置，请等待预置完成"))
                    continue
            if cmd == CMD_RUN_PREPARE:
                _shared_session(_make_emitter()).owner = asyncio.current_task()
                preparing = asyncio.create_task(respond(msg))
            else:
                await respond(msg)
    except BrokenPipeError:
        pass
    finally:
        # 对端已关闭，禁止向断开的 stdout 写收尾事件。
        _OUT_STREAM[0] = None
        await cancel_prepare()
        try:
            if _SESSION is not None and _SESSION.needs_cleanup:
                await _SESSION.cleanup()
            elif _BRIDGE is not None:
                await _BRIDGE.aclose()
        finally:
            reset_shared_state()
    return 0
