"""``scripts/offset_editor.py`` 的纯逻辑测试。

这个脚本干的事说��只有一句：**从一份轨迹日志反推出「理想路径」**，
好让编辑器能显示「每个点相对理想路径偏了多少」。

听起来简单，但里面有三个**不写测试就会静默出错**的地方 ——
本文件就是给它们上锁的：

1. **缩放系数必须同时作用于几何**（不是只作用于弧长）。
   漏掉这一步，残差会从 2.2 m 变成 30+ m，
   结果是「参考路径看起来完全对不上」，而代码**一声不吭**。
2. **整体平移要用最小二乘解**，不能按起点对齐。
   路线缩放的锚点在不同版本里不一致（早期按质心、后来按起点），
   同一份路线两种锚点差 31 m。按起点对齐会把锚点差异算进噪声里。
3. **同形状的路线要靠长度择优**。
   ``near_me.json``（165 m）与 ``s2_3k2.json``（2980 m）是同一个矩形，
   缩放后残差完全一样，只能靠「谁的长度更像这条轨迹」来区分。

依赖
    只用标准库 + 本仓库的 :mod:`vrun.geo` / :mod:`vrun.route`。
"""

from __future__ import annotations

import csv
import importlib.util
import json
import math
from pathlib import Path

import pytest

from vrun.geo import ENUProjector
from vrun.route import Route

REPO_ROOT = Path(__file__).resolve().parents[1]
SCRIPT = REPO_ROOT / "scripts" / "offset_editor.py"
TEMPLATE = REPO_ROOT / "scripts" / "offset_editor_template.html"

LAT0, LON0 = 30.5550, 103.9900
#: 合成方形环的边长（米）。
SIDE_M = 800.0
#: 合成噪声的幅度（米）—— 东 / 北。
NOISE_E, NOISE_N = 2.0, 1.5


def _load_module():
    spec = importlib.util.spec_from_file_location("offset_editor_under_test", SCRIPT)
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


oe = _load_module()


# ══════════════════════════════════════════════════════════════
#  合成数据
# ══════════════════════════════════════════════════════════════

def _square_route() -> Route:
    """边长约 800 m 的方形环。

    成都一带 1° 纬度 ≈ 111195 m，1° 经度 ≈ 95755 m（乘 cos(30.6°)）。
    """
    dlat = SIDE_M / 111195.0
    dlon = SIDE_M / 95755.0
    return Route([
        (LAT0, LON0),
        (LAT0 + dlat, LON0),
        (LAT0 + dlat, LON0 + dlon),
        (LAT0, LON0 + dlon),
        (LAT0, LON0),
    ])


def _make_log(tmp_path: Path, route: Route | None = None, n: int = 0,
              step_m: float = 2.4, cover: float = 1.0):
    """按路线生成一份带**确定性噪声**的日志，返回 (csv 路径, 路线)。

    噪声是解析式的（正弦），不用随机数 —— 随机数会让「残差 RMS 应该等于噪声幅度」
    这条断言变成统计命题；解析式则让它是恒等式。

    ``cover`` 是「走了整条路线的百分之多少」。
    默认 1.0 —— **这正是拟合算法的前提**：日志的 ``s_m`` 末值 = 路线的总长，
    缩放系数才能由「总长匹配」唯一确定。走了一半的日志匹配不上，会被拒绝
    （见 ``test_部分行程不挂参考路径``）。
    """
    route = route or _square_route()
    if n <= 0:
        n = int(route.length() * cover / step_m) + 1
    projector = ENUProjector(route.points[0][0], route.points[0][1])
    rows = []
    for i in range(n):
        s = min(i * step_m, route.length() * cover)
        lat, lon, _ = route.point_at(s)
        e, n_ = projector.to_enu(lat, lon)
        e += NOISE_E * math.sin(i * 0.05)
        n_ += NOISE_N * math.cos(i * 0.037)
        lat2, lon2 = projector.to_latlon(e, n_)
        rows.append({
            "t_s": f"{i + 1:.3f}", "lat": f"{lat2:.7f}", "lon": f"{lon2:.7f}",
            "s_m": f"{s:.2f}", "v_target_kmh": "10.000", "v_actual_kmh": "10.000",
        })
    path = tmp_path / "log.csv"
    with open(path, "w", encoding="utf-8", newline="") as fh:
        w = csv.DictWriter(fh, fieldnames=list(oe.COLUMNS))
        w.writeheader()
        w.writerows(rows)
    return path, route


def _write_route_json(path: Path, route: Route, name: str = "route.json") -> Path:
    p = path.parent / name
    p.write_text(json.dumps({"version": 1, "points": [list(pt) for pt in route.points]}),
                 encoding="utf-8")
    return p


# ══════════════════════════════════════════════════════════════
#  读日志
# ══════════════════════════════════════════════════════════════

def test_read_log_解析列(tmp_path):
    path, route = _make_log(tmp_path)
    samples = oe.read_log(str(path))
    assert len(samples) == int(route.length() / 2.4) + 1
    assert samples[0]["t"] == 1.0
    assert samples[0]["s"] == 0.0
    assert samples[-1]["s"] == pytest.approx(route.length(), abs=2.4)


def test_read_log_缺列报错(tmp_path):
    p = tmp_path / "bad.csv"
    p.write_text("a,b\n1,2\n", encoding="utf-8")
    with pytest.raises(ValueError, match="lat"):
        oe.read_log(str(p))


def test_read_log_跳过坏行(tmp_path):
    p = tmp_path / "mixed.csv"
    p.write_text(
        "t_s,lat,lon,s_m,v_target_kmh,v_actual_kmh\n"
        "1.000,30.1,103.1,0.00,10.0,10.0\n"
        "2.000,oops,103.1,2.00,10.0,10.0\n"
        "3.000,30.1,103.1,4.00,10.0,10.0\n", encoding="utf-8")
    assert len(oe.read_log(str(p))) == 2


# ══════════════════════════════════════════════════════════════
#  参考路径拟合
# ══════════════════════════════════════════════════════════════

def test_fit_还原缩放系数与残差(tmp_path):
    """残差 RMS 必须等于注入的噪声幅度，且缩放系数还原为 1。

    这条断言同时锁住「缩放必须作用到几何」那个坑：
    漏掉时 RMS 会变成 30+ m，直接失败。
    """
    path, route = _make_log(tmp_path)
    samples = oe.read_log(str(path))
    projector = ENUProjector(samples[0]["lat"], samples[0]["lon"])
    actual = [projector.to_enu(s["lat"], s["lon"]) for s in samples]

    fit = oe.fit_reference(route.points, samples, actual, projector)
    assert fit is not None
    assert fit["scale"] == pytest.approx(1.0, abs=0.005)
    # 注入的是 sin/cos 噪声，RMS = sqrt((NOISE_E²+NOISE_N²)/2)
    expect = math.sqrt((NOISE_E ** 2 + NOISE_N ** 2) / 2)
    assert fit["rms"] == pytest.approx(expect, rel=0.08)
    assert fit["sigma_e"] == pytest.approx(NOISE_E / math.sqrt(2), rel=0.12)
    assert fit["sigma_n"] == pytest.approx(NOISE_N / math.sqrt(2), rel=0.12)


def test_fit_平移不污染残差(tmp_path):
    """整条轨迹平移 40 m 后，残差 RMS 应当**不变**。

    平移只能由最小二乘的 (dx, dy) 吸收 —— 如果残差跟着涨，
    说明锚点差异被算进了噪声里（实测这类差异是 31 m）。
    """
    path, route = _make_log(tmp_path)
    samples = oe.read_log(str(path))
    projector = ENUProjector(samples[0]["lat"], samples[0]["lon"])
    actual = [projector.to_enu(s["lat"], s["lon"]) for s in samples]

    base = oe.fit_reference(route.points, samples, actual, projector)
    shifted = [(e + 40.0, n - 25.0) for e, n in actual]
    moved = oe.fit_reference(route.points, samples, shifted, projector)
    assert base is not None and moved is not None
    assert moved["rms"] == pytest.approx(base["rms"], rel=1e-6)
    # 平移量应当被 (dx, dy) 吃掉
    assert moved["dx"] == pytest.approx(base["dx"] + 40.0, abs=0.01)
    assert moved["dy"] == pytest.approx(base["dy"] - 25.0, abs=0.01)


def test_fit_形状不符时拒绝(tmp_path):
    """给一条完全不同的路线（直线），残差远超阈值 → 判定「不是这条轨迹」。"""
    path, _ = _make_log(tmp_path)
    samples = oe.read_log(str(path))
    projector = ENUProjector(samples[0]["lat"], samples[0]["lon"])
    actual = [projector.to_enu(s["lat"], s["lon"]) for s in samples]

    diagonal = Route([(LAT0, LON0), (LAT0 + 0.02, LON0 + 0.02)])
    assert oe.fit_reference(diagonal.points, samples, actual, projector) is None


def test_fit_缩放扫描能找回真实比例(tmp_path):
    """日志只走了 99% 的路线时，缩放扫描必须把比例找回来。

    「总长匹配」给出的初值是 0.99，按它算会有一端的弧长对不上（偏差 30 m 量级）；
    真实比例是 1.0。扫描把残差压到噪声水平，才说明这一步真的在工作。
    """
    path, route = _make_log(tmp_path, cover=0.99)
    samples = oe.read_log(str(path))
    projector = ENUProjector(samples[0]["lat"], samples[0]["lon"])
    actual = [projector.to_enu(s["lat"], s["lon"]) for s in samples]

    fit = oe.fit_reference(route.points, samples, actual, projector)
    assert fit is not None
    assert fit["scale"] == pytest.approx(1.0, abs=0.005)
    expect = math.sqrt((NOISE_E ** 2 + NOISE_N ** 2) / 2)
    assert fit["rms"] == pytest.approx(expect, rel=0.1)


def test_部分行程不挂参考路径(tmp_path):
    """只走了 40% 的日志匹配不上完整路线 → 不挂参考路径（而不是给出错的）。

    这是刻意的保守行为：宁可没有参考线，也不要一条错位的参考线
    —— 后者会让「残差」变成一个看似有意义的假数。
    """
    path, route = _make_log(tmp_path, cover=0.4)
    samples = oe.read_log(str(path))
    projector = ENUProjector(samples[0]["lat"], samples[0]["lon"])
    actual = [projector.to_enu(s["lat"], s["lon"]) for s in samples]
    assert oe.fit_reference(route.points, samples, actual, projector) is None


# ══════════════════════════════════════════════════════════════
#  择优：同形状、不同长度的路线
# ══════════════════════════════════════════════════════════════

def test_同形状路线按长度择优(tmp_path):
    """两个**同形状**的矩形（缩放倍数不同）残差一样 → 必须选长度更接近的那个。

    这正是仓库里 ``near_me.json`` 与 ``s2_3k2.json`` 的情况：
    残差打平，只能靠「谁更像这条轨迹的路线」来分。
    """
    path, route = _make_log(tmp_path)
    big = _write_route_json(tmp_path, route, "big.json")
    small = _write_route_json(tmp_path, Route([
        (LAT0, LON0)] + [(LAT0 + (la - LAT0) / 20.0, LON0 + (lo - LON0) / 20.0)
                         for la, lo in route.points[1:]]), "small.json")

    payload = oe.build_payload(str(path), [str(small), str(big)])
    assert payload["reference"] is not None
    assert payload["reference"]["source"] == "big.json"
    assert payload["reference"]["scale"] == pytest.approx(1.0, abs=0.005)


# ══════════════════════════════════════════════════════════════
#  装配与渲染
# ══════════════════════════════════════════════════════════════

def test_payload_无参考时也给完整数据(tmp_path):
    path, _ = _make_log(tmp_path)
    payload = oe.build_payload(str(path), [])
    assert payload["reference"] is None
    assert len(payload["points"]) == len(oe.read_log(str(path)))
    assert all(p["ie"] is None and p["ine"] is None for p in payload["points"])
    assert payload["meta"]["mPerDegLat"] > 100000


def test_payload_未改动时逐字节还原原CSV(tmp_path):
    """页面的导出格式 = 原文件格式 ⇒ 未改动的行必须逐字节相同。

    这是「导出不会污染日志」的**前提**。
    """
    path, route = _make_log(tmp_path)
    payload = oe.build_payload(str(path), [])
    lines = ["t_s,lat,lon,s_m,v_target_kmh,v_actual_kmh"]
    for p in payload["points"]:
        lines.append(",".join([
            f"{p['t']:.3f}", f"{p['lat']:.7f}", f"{p['lon']:.7f}",
            f"{p['s']:.2f}", f"{p['vt']:.3f}", f"{p['va']:.3f}",
        ]))
    original = path.read_text(encoding="utf-8").splitlines()
    assert lines == original


def test_render_无残留占位符(tmp_path):
    path, route = _make_log(tmp_path)
    rp = _write_route_json(tmp_path, route)
    payload = oe.build_payload(str(path), [str(rp)])
    html = oe.render(TEMPLATE.read_text(encoding="utf-8"), payload)
    assert "__PAYLOAD__" not in html
    assert "<script>" in html and "</html>" in html
    # 抽出来的 JSON 必须可解析
    blob = html.split("const PAYLOAD = ", 1)[1].split(";\n", 1)[0]
    assert json.loads(blob)["meta"]["count"] == len(oe.read_log(str(path)))


def test_模板里的脚本块语法正确():
    """模板里的 JS 必须能被 node 解析 —— 否则生成的页面是白屏。"""
    import re
    import shutil
    import subprocess

    node = shutil.which("node")
    if node is None:
        pytest.skip("没有 node，跳过 JS 语法检查")
    src = TEMPLATE.read_text(encoding="utf-8")
    blocks = re.findall(r"<script>(.*?)</script>", src, re.S)
    assert blocks, "模板里应该有内联脚本"
    tmp = REPO_ROOT / "logs" / "_syntax_check.js"
    try:
        for i, b in enumerate(blocks):
            tmp.write_text(b.replace("__PAYLOAD__", "{}"), encoding="utf-8")
            r = subprocess.run([node, "--check", str(tmp)], capture_output=True, text=True)
            assert r.returncode == 0, f"脚本块 {i} 语法错误：\n{r.stderr}"
    finally:
        tmp.unlink(missing_ok=True)
