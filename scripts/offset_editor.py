#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""offset_editor.py —— 生成「轨迹点拖拽编辑器」的离线 HTML。

用途
    把一份轨迹日志（``vrun`` 写出的 CSV）变成一个**自包含**的 HTML 页面：
    在浏览器里用鼠标拖动采样点，实时看到每个点相对原始位置、相对理想路径的偏移，
    满意之后导出成新的 CSV。

    原文件**永远不会被修改** —— 页面只在浏览器内存里改，导出走「下载」。

参考路径（理想路径）是什么
    引擎注入的每个点 = 「沿路线推进到弧长 s 处的理想位置」+「米制 GPS 噪声」。
    所以只要知道这条轨迹对应哪条路线，就能把理想位置算出来，
    每个点相对它的距离就是**真实的 GPS 噪声**（而不是靠猜）。

    拟合方式
        ① 路线按弧长等比缩放到日志的总里程（``s_m`` 末值）；
        ② 在 ±1.5% 区间内扫描缩放系数，取残差最小者
           —— 日志里的路线未必正好缩放到目标距离，不能假设；
        ③ 整体平移用**最小二乘**解出（平移量 = 平均残差）；
        ④ 残差 RMS 太大（> 25 m）就判定「这不是那条路线」，不挂参考路径。

    为什么要最小二乘平移而不是「按起点对齐」
        路线缩放的**锚点**在不同版本里不一致（早期按质心，后来改成按起点），
        同一份路线按不同锚点缩放会整体平移几十米（实测 31 m）。
        最小二乘平移把「锚点差异」和「真实噪声」彻底分开：
        平移吃掉前者，剩下的残差才是后者。

依赖
    仅标准库 + 本仓库的 :mod:`vrun.geo` / :mod:`vrun.route`（纯计算层）。
    复用它们是为了**与注入端同一套投影口径** —— 自己抄一遍投影公式，
    早晚会和注入端漂移，偏移量就成了两套坐标系相减的假数。

用法
    python scripts/offset_editor.py                      # 默认 logs/s2.csv
    python scripts/offset_editor.py --csv logs/run400.csv
    python scripts/offset_editor.py --csv logs/s2.csv --route logs/s2_3k2.json
"""

from __future__ import annotations

import argparse
import csv
import json
import math
import os
import sys
from typing import Optional

_REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
_SRC = os.path.join(_REPO, "src")
if _SRC not in sys.path:
    sys.path.insert(0, _SRC)

from vrun.geo import ENUProjector  # noqa: E402
from vrun.route import Route  # noqa: E402

TEMPLATE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "offset_editor_template.html")

#: 日志的列名。与 :data:`vrun.recorder.CSV_COLUMNS` 一致。
COLUMNS = ("t_s", "lat", "lon", "s_m", "v_target_kmh", "v_actual_kmh")

#: 残差 RMS 超过这个值就认为「这条路线不是该轨迹的路线」，不挂参考路径。
RMS_ACCEPT_M = 25.0

#: 缩放系数的扫描范围（相对「总里程 / 路线长度」的比例）。
SCAN_LO, SCAN_HI, SCAN_STEPS = 0.985, 1.015, 61


# ══════════════════════════════════════════════════════════════
#  读日志
# ══════════════════════════════════════════════════════════════

def read_log(path: str) -> list[dict]:
    """读 CSV 日志，返回原始字段 + 解析后的数值。

    保留原始字符串是为了让导出时**未改动的行逐字节不变** ——
    重新格式化的浮点数理论上等价，但「理论上」不够稳。
    """
    with open(path, "r", encoding="utf-8-sig", newline="") as fh:
        reader = csv.DictReader(fh)
        if reader.fieldnames is None:
            raise ValueError(f"{path} 是空文件")
        missing = [c for c in ("lat", "lon") if c not in reader.fieldnames]
        if missing:
            raise ValueError(f"{path} 缺少必需的列：{missing}")

        out = []
        for i, row in enumerate(reader):
            try:
                lat = float(row["lat"])
                lon = float(row["lon"])
            except (TypeError, ValueError):
                continue
            out.append({
                "t": _num(row.get("t_s"), float(i + 1)),
                "lat": lat,
                "lon": lon,
                "s": _num(row.get("s_m"), 0.0),
                "vt": _num(row.get("v_target_kmh"), 0.0),
                "va": _num(row.get("v_actual_kmh"), 0.0),
                "raw_lat": (row.get("lat") or "").strip(),
                "raw_lon": (row.get("lon") or "").strip(),
            })
    if len(out) < 2:
        raise ValueError(f"{path} 有效数据行不足 2 行")
    return out


def _num(text: Optional[str], default: float) -> float:
    try:
        v = float(text)  # type: ignore[arg-type]
    except (TypeError, ValueError):
        return default
    return v


# ══════════════════════════════════════════════════════════════
#  参考路径拟合
# ══════════════════════════════════════════════════════════════

def load_route_points(path: str) -> list[tuple[float, float]]:
    """从路线 JSON 读顶点。兼容 ``{"points": [[lat,lon],...]}`` 与裸数组。"""
    with open(path, "r", encoding="utf-8") as fh:
        data = json.load(fh)
    pts = data.get("points") if isinstance(data, dict) else data
    if not isinstance(pts, list) or len(pts) < 2:
        raise ValueError(f"{path} 不是合法的路线 JSON（需要至少 2 个顶点）")
    out = []
    for p in pts:
        if len(p) < 2:
            raise ValueError(f"{path} 顶点格式错误：{p!r}")
        out.append((float(p[0]), float(p[1])))
    return out


def fit_reference(
    route_pts: list[tuple[float, float]],
    samples: list[dict],
    actual: list[tuple[float, float]],
    projector: ENUProjector,
) -> Optional[dict]:
    """把路线拟合成这条轨迹的理想路径。

    返回 ``None`` 表示拟合不可信（残差太大）。否则返回
    ``{scale, dx, dy, rms, polyline, sigma_e, sigma_n, ideal}``，
    其中 ``ideal[i]`` 是第 i 个采样点的理想 ENU 坐标。
    """
    route = Route(route_pts)
    length = route.length()
    if length <= 0:
        return None

    total_s = samples[-1]["s"]
    if total_s <= 0:
        total_s = length
    k0 = total_s / length

    # 路线自身的 ENU 原点取路线首点 —— 与采样点用的投影原点可以不同，
    # 差值会被后面的平移量整体吸收。
    route_org = ENUProjector(route_pts[0][0], route_pts[0][1])

    best = None
    for i in range(SCAN_STEPS):
        k = k0 * (SCAN_LO + (SCAN_HI - SCAN_LO) * i / (SCAN_STEPS - 1))
        # ⚠️ 弧长缩放 k ⇒ 几何也缩放 k。
        #   缩放后路线在弧长 s 处的位置 = 原路线在弧长 s/k 处的位置 **乘以 k**。
        #   漏掉这个 k，残差会差出一个量级（实测 3.45 m → 30+ m），
        #   而且看起来只是「这条路对不上」，不会报任何错。
        ideal = []
        for sm in samples:
            e, n = _route_enu(route, route_org, sm["s"] / k)
            ideal.append((e * k, n * k))
        dx, dy = 0.0, 0.0
        for (ae, an), (ie, ine) in zip(actual, ideal):
            dx += ae - ie
            dy += an - ine
        dx /= len(samples)
        dy /= len(samples)
        ss = 0.0
        for (ae, an), (ie, ine) in zip(actual, ideal):
            ss += (ae - ie - dx) ** 2 + (an - ine - dy) ** 2
        rms = math.sqrt(ss / len(samples))
        if best is None or rms < best["rms"]:
            best = {"scale": k, "dx": dx, "dy": dy, "rms": rms,
                    "ideal": [(ie + dx, ine + dy) for ie, ine in ideal]}

    if best["rms"] > RMS_ACCEPT_M:
        return None

    # 噪声 σ：残差在东/北两个方向上的标准差。
    de = [actual[i][0] - best["ideal"][i][0] for i in range(len(samples))]
    dn = [actual[i][1] - best["ideal"][i][1] for i in range(len(samples))]
    best["sigma_e"] = _stdev(de)
    best["sigma_n"] = _stdev(dn)

    # 对齐后的路线折线（ENU），用于页面上的虚线参考。
    poly = []
    for lat, lon in route_pts:
        e, n = route_org.to_enu(lat, lon)
        poly.append((e * best["scale"] + best["dx"], n * best["scale"] + best["dy"]))
    best["polyline"] = poly
    return best


def _route_enu(route: Route, projector: ENUProjector, s: float) -> tuple[float, float]:
    """路线在自身弧长 ``s`` 处的坐标（未缩放），转到路线原点的 ENU。

    注意：``route.point_at`` 吃的是**路线自身**的弧长，所以调用方要先除以缩放系数。
    """
    lat, lon, _ = route.point_at(s)
    return projector.to_enu(lat, lon)


def _stdev(values: list[float]) -> float:
    n = len(values)
    if n < 2:
        return 0.0
    mean = sum(values) / n
    return math.sqrt(sum((v - mean) ** 2 for v in values) / (n - 1))


# ══════════════════════════════════════════════════════════════
#  装配
# ══════════════════════════════════════════════════════════════

def build_payload(csv_path: str, route_paths: list[str]) -> dict:
    samples = read_log(csv_path)

    # 投影原点取首个采样点 —— 与引擎一致（引擎用路线首点，
    # 差值只是一个整体平移，不影响偏移量本身）。
    origin_lat = samples[0]["lat"]
    origin_lon = samples[0]["lon"]
    projector = ENUProjector(origin_lat, origin_lon)
    actual = [projector.to_enu(s["lat"], s["lon"]) for s in samples]

    reference = None
    fits: list[tuple[str, dict]] = []
    for rp in route_paths:
        try:
            pts = load_route_points(rp)
        except Exception as exc:  # noqa: BLE001 —— 单个候选失败不该中断整体
            print(f"跳过路线 {os.path.basename(rp)}：{exc}", file=sys.stderr)
            continue
        fit = fit_reference(pts, samples, actual, projector)
        if fit is None:
            print(f"跳过路线 {os.path.basename(rp)}：拟合残差过大，不是该轨迹的路线", file=sys.stderr)
            continue
        fits.append((os.path.basename(rp), fit))

    if fits:
        # ★ 择优规则：先按残差过滤，再按「缩放系数接近 1」排序。
        #
        #   为什么需要第二把尺子 —— 实测踩过的坑：
        #   ``near_me.json``（165 m 的小矩形）和 ``s2_3k2.json``（2980 m 的大矩形）
        #   **是同一个形状**（都是等边长的经纬度正方形），缩放到同一条轨迹后
        #   残差完全一样（2.22 m），光看残差分不出谁对谁。
        #
        #   但「跑 3.2 km 的那次轨迹，路线不该是 165 m 那个」——
        #   一条 165 m 的路线要缩放 19 倍才凑得出 3.2 km，另一条只放 1.07 倍。
        #   后者才是那条轨迹真正的来源。
        best_rms = min(f["rms"] for _, f in fits)
        pool = [(name, f) for name, f in fits if f["rms"] <= best_rms * 1.05 + 0.5]
        name, fit = min(pool, key=lambda nf: abs(math.log(nf[1]["scale"])))
        for other, of in fits:
            if other != name:
                print(f"候选 {other}：残差 {of['rms']:.2f} m（缩放 ×{of['scale']:.2f}）—— 与最优接近但长度差太多，落选")
        reference = {
            "source": name,
            "scale": round(fit["scale"], 6),
            "rms": round(fit["rms"], 4),
            "sigmaE": round(fit["sigma_e"], 4),
            "sigmaN": round(fit["sigma_n"], 4),
            "polyline": [[round(e, 4), round(n, 4)] for e, n in fit["polyline"]],
        }
        ideal = fit["ideal"]

    points = []
    for i, sm in enumerate(samples):
        e, n = actual[i]
        if reference is not None:
            ie, ine = ideal[i]
        else:
            ie = ine = None
        points.append({
            "t": round(sm["t"], 3),
            "lat": sm["lat"],
            "lon": sm["lon"],
            "s": round(sm["s"], 3),
            "vt": round(sm["vt"], 3),
            "va": round(sm["va"], 3),
            "e": round(e, 4),
            "n": round(n, 4),
            "ie": None if ie is None else round(ie, 4),
            "ine": None if ine is None else round(ine, 4),
        })

    meta = {
        "name": os.path.basename(csv_path),
        "origin": {"lat": origin_lat, "lon": origin_lon},
        "mPerDegLat": projector._m_per_deg_lat,   # noqa: SLF001 —— 与注入端同一套换算
        "mPerDegLon": projector._m_per_deg_lon,   # noqa: SLF001
        "count": len(points),
    }

    return {"meta": meta, "points": points, "reference": reference}


def render(template: str, payload: dict) -> str:
    blob = json.dumps(payload, ensure_ascii=False, separators=(",", ":"))
    # 防止 JSON 里的内容意外截断 <script>（本页数据是纯数字，理论上不会，
    # 但「理论上」这种话在模板注入场景里不值当）。
    blob = blob.replace("</", "<\\/")
    return template.replace("__PAYLOAD__", blob)


def main(argv: Optional[list[str]] = None) -> int:
    ap = argparse.ArgumentParser(
        description="生成轨迹点拖拽编辑器的离线 HTML",
    )
    ap.add_argument("--csv", default=os.path.join(_REPO, "logs", "s2.csv"),
                    help="轨迹日志 CSV（默认 logs/s2.csv）")
    ap.add_argument("--out", default=None,
                    help="输出 HTML（默认与 CSV 同目录，文件名加 _editor）")
    ap.add_argument("--route", action="append", default=[],
                    help="路线 JSON（可重复）。不给则自动在 CSV 同目录找 *.json")
    ap.add_argument("--no-ref", action="store_true",
                    help="不挂参考路径，只显示实际点")
    args = ap.parse_args(argv)

    csv_path = os.path.abspath(args.csv)
    if not os.path.isfile(csv_path):
        print(f"找不到 CSV：{csv_path}", file=sys.stderr)
        return 1

    routes = list(args.route)
    if not routes and not args.no_ref:
        log_dir = os.path.dirname(csv_path)
        routes = sorted(
            os.path.join(log_dir, f) for f in os.listdir(log_dir)
            if f.lower().endswith(".json")
        )
    if args.no_ref:
        routes = []

    payload = build_payload(csv_path, routes)
    ref = payload["reference"]
    if ref:
        print(f"参考路径：{ref['source']}  缩放 ×{ref['scale']:.4f}  "
              f"残差 RMS {ref['rms']:.2f} m  "
              f"σ(东) {ref['sigmaE']:.2f} / σ(北) {ref['sigmaN']:.2f} m")
    else:
        print("未挂参考路径（没有匹配的路线 JSON，或拟合残差过大）")

    with open(TEMPLATE, "r", encoding="utf-8") as fh:
        template = fh.read()

    out = args.out
    if out is None:
        stem = os.path.splitext(os.path.basename(csv_path))[0]
        out = os.path.join(os.path.dirname(csv_path), f"{stem}_editor.html")
    out = os.path.abspath(out)
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with open(out, "w", encoding="utf-8") as fh:
        fh.write(render(template, payload))

    size_kb = os.path.getsize(out) / 1024
    print(f"已生成 {out}（{payload['meta']['count']} 点，{size_kb:.0f} KB）")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
