#!/usr/bin/env python3
"""把 refs/*/ANALYSIS.md 的色彩变换烘焙成 33 格 .cube LUT。

框架（每个变换依次执行）：
  白平衡 -> HSV 分色相平滑权重带（色相偏移/饱和倍率/明度倍率）
        -> 曲线（逐通道或亮度域）-> 分离色调

分色相权重带：每个色区给中心/半宽，权重为升余弦
  w = 0.5 * (1 + cos(pi * d / 半宽))   (d 为色相圆距离，d<半宽)
各参数取权重加权平均（权重归一化），色区之间平滑过渡、无跳变。
另加饱和门控 gate = smoothstep(S/0.22)：中性/低饱和像素几乎不吃
分色相调整，避免灰色被明度倍率压暗或染色（哈苏 ANALYSIS 的
「仅彩色像素」）；选择性饱和靠 vibrance 补低饱和彩色像素。

增量缩放 scaled(f)：所有「增量」乘 f——色相偏移°、倍率向 1 靠、
白平衡向 1 靠、曲线强度/抬黑/增益/高光压缩向恒等靠、分离色调
偏移、vibrance。f=0.85 即「加强版回调 15%」。

烘焙：33^3 格点 sRGB 输入跑变换，.cube 标准顺序
for b, for g, for r（r 变化最快），共 35937 行数据。

用法：
  python3 tools/bake_luts.py           # 烘焙 12 个 .cube 到 FilmCamera/LUTs/
  python3 tools/bake_luts.py --check   # 读回 .cube，三线性套到两张标准图，
                                       # 出总对比图 + 量化报告
"""
from __future__ import annotations

import argparse
import copy
import math
import os
import re
from dataclasses import dataclass, field

import numpy as np

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
LUT_DIR = os.path.join(ROOT, "FilmCamera", "LUTs")
SIZE = 33


# ---------------------------------------------------------------- 基础工具

def smoothstep(x):
    x = np.clip(x, 0.0, 1.0)
    return x * x * (3.0 - 2.0 * x)


def rgb_to_hsv(rgb):
    """rgb: (N,3) float，可略超 [0,1]。返回 h(度 0-360), s, v。"""
    r, g, b = rgb[:, 0], rgb[:, 1], rgb[:, 2]
    mx = rgb.max(axis=1)
    mn = rgb.min(axis=1)
    diff = mx - mn
    h = np.zeros_like(mx)
    nz = diff > 1e-12
    # r 最大
    safe_diff = np.where(nz, diff, 1.0)
    m = nz & (mx == r)
    h[m] = (60.0 * ((g - b) / safe_diff) + 360.0)[m] % 360.0
    m = nz & (mx == g)
    h[m] = (60.0 * ((b - r) / safe_diff) + 120.0)[m]
    m = nz & (mx == b)
    h[m] = (60.0 * ((r - g) / safe_diff) + 240.0)[m]
    # mx<=0（矩阵串扰极端色块）时饱和定义为 0，防负饱和/
    # 除零；正常像素与旧公式一致，不改色彩。
    s = np.where(mx > 1e-12, diff / np.where(mx > 1e-12, mx, 1.0), 0.0)
    return h % 360.0, np.clip(s, 0.0, 1.0), mx


def hsv_to_rgb(h, s, v):
    # s 钳 [0,1] 防极端色块色相跳变；v 不钳（>1 交曲线/
    # 末端 clip，与旧管线一致，不改色彩）。
    s = np.clip(s, 0.0, 1.0)
    h = np.mod(h, 360.0) / 60.0
    i = np.floor(h).astype(int) % 6
    f = h - np.floor(h)
    p = v * (1.0 - s)
    q = v * (1.0 - s * f)
    t = v * (1.0 - s * (1.0 - f))
    out = np.empty((len(h), 3))
    conds = [
        (v, t, p), (q, v, p), (p, v, t),
        (p, q, v), (t, p, v), (v, p, q),
    ]
    for k, (rr, gg, bb) in enumerate(conds):
        m = i == k
        out[m, 0], out[m, 1], out[m, 2] = rr[m], gg[m], bb[m]
    return out


def luminance(rgb):
    return rgb @ np.array([0.2126, 0.7152, 0.0722])


# ---------------------------------------------------------------- 变换定义

@dataclass
class Band:
    center: float          # 色相中心（度）
    half_width: float      # 半宽（度）
    dhue: float = 0.0      # 色相偏移（度）
    sat: float = 1.0       # 饱和倍率
    val: float = 1.0       # 明度倍率


@dataclass
class Curve:
    k: float = 0.0               # S 曲线强度：y=(1-k)x+k*smoothstep(x)
    fade_lift: float = 0.0       # 褪色抬黑：y=lift+slope*x（先于 S 曲线）
    fade_slope: float = 1.0
    hi_thresh: float = 1.0       # 高光压缩阈值（>1 表示不用）
    hi_factor: float = 1.0       # 高光压缩倍率（肩部滚降）
    black_lift: float = 0.0      # 黑位微抬：y+=lift*(1-y)
    gain: float = 1.0            # 整体增益
    midhi_lift: float = 0.0      # 中高光额外抬升（CN）
    mode: str = "channel"        # channel=逐通道 / luma=亮度域等比缩放保色相

    def apply_scalar(self, x):
        y = self.fade_lift + self.fade_slope * x
        if self.k:
            y = (1.0 - self.k) * y + self.k * smoothstep(y)
        if self.midhi_lift:
            bell = smoothstep((y - 0.40) / 0.30) * (1.0 - smoothstep((y - 0.85) / 0.15))
            y = y + self.midhi_lift * bell
        if self.hi_thresh < 1.0:
            y = np.where(y > self.hi_thresh,
                         self.hi_thresh + (y - self.hi_thresh) * self.hi_factor, y)
        if self.black_lift:
            y = y + self.black_lift * (1.0 - np.clip(y, 0.0, 1.0))
        return y * self.gain

    def apply(self, rgb):
        if self.mode == "luma":
            lum = luminance(rgb)
            y = self.apply_scalar(lum)
            ratio = np.where(lum > 1e-6, y / np.where(lum > 1e-6, lum, 1.0), 1.0)
            return rgb * ratio[:, None]
        return self.apply_scalar(rgb)

    def scaled(self, f):
        c = copy.deepcopy(self)
        c.k *= f
        c.fade_lift *= f
        c.fade_slope = 1.0 + (c.fade_slope - 1.0) * f
        c.hi_factor = 1.0 + (c.hi_factor - 1.0) * f
        c.black_lift *= f
        c.gain = 1.0 + (c.gain - 1.0) * f
        c.midhi_lift *= f
        return c


@dataclass
class Transform:
    wb: tuple = (1.0, 1.0, 1.0)
    bands: list = field(default_factory=list)
    global_sat: float = 1.0
    vibrance: float = 0.0        # S += (1-S)*S*vibrance（选择性饱和）
    bright_desat: float = 0.0    # 亮部额外去饱和上限（CC）
    bright_blue_exempt: float = 0.0  # 亮部去饱和对蓝区的豁免比例
    matrix: tuple = None         # 3x3 通道串扰（染料串扰近似），None=恒等
    curve: Curve = field(default_factory=Curve)
    split_shadow: tuple = (0.0, 0.0, 0.0)
    split_highlight: tuple = (0.0, 0.0, 0.0)

    def scaled(self, f):
        """所有增量乘 f（倍率向 1 靠、偏移/强度直接乘 f）。"""
        t = copy.deepcopy(self)
        t.wb = tuple(1.0 + (m - 1.0) * f for m in t.wb)
        for b in t.bands:
            b.dhue *= f
            b.sat = 1.0 + (b.sat - 1.0) * f
            b.val = 1.0 + (b.val - 1.0) * f
        if t.matrix is not None:
            m = np.array(t.matrix, dtype=float)
            t.matrix = tuple(tuple(row) for row in
                             (np.eye(3) + (m - np.eye(3)) * f))
        t.global_sat = 1.0 + (t.global_sat - 1.0) * f
        t.vibrance *= f
        t.bright_desat *= f
        t.curve = t.curve.scaled(f)
        t.split_shadow = tuple(v * f for v in t.split_shadow)
        t.split_highlight = tuple(v * f for v in t.split_highlight)
        return t

    def apply(self, rgb):
        rgb = rgb * np.array(self.wb)[None, :]
        if self.matrix is not None:
            rgb = rgb @ np.array(self.matrix, dtype=float).T
        if self.bands:
            h, s, v = rgb_to_hsv(rgb)
            weights, dhues, sats, vals = [], [], [], []
            blue_share = np.zeros(len(h))
            for b in self.bands:
                d = np.abs((h - b.center + 180.0) % 360.0 - 180.0)
                w = np.where(d < b.half_width,
                             0.5 * (1.0 + np.cos(np.pi * d / b.half_width)), 0.0)
                weights.append(w)
                dhues.append(b.dhue)
                sats.append(b.sat)
                vals.append(b.val)
            W = np.stack(weights, axis=1)                    # (N, nbands)
            wsum = W.sum(axis=1)
            safe = np.where(wsum > 1e-9, wsum, 1.0)
            dh = (W @ np.array(dhues)) / safe
            sat_m = (W @ np.array(sats)) / safe
            val_m = (W @ np.array(vals)) / safe
            # 蓝区权重占比（CC 亮部去饱和豁免用）：中心 195-260 的带
            for j, b in enumerate(self.bands):
                if 195.0 <= b.center <= 260.0:
                    blue_share += W[:, j] / safe
            # 饱和门控：中性色不吃分色相调整
            gate = smoothstep(s / 0.22)
            # 肤色保护：色相 12-48° 且中低饱和区，偏移/饱和增量打五折，
            # 防止红橙带把脸推偏（OKLCh 研究的 HSV 误伤问题）
            skin_dist = np.abs((h - 30.0 + 180.0) % 360.0 - 180.0)
            skin_hue = 1.0 - smoothstep((skin_dist - 14.0) / 16.0)
            skin = skin_hue * (1.0 - smoothstep((s - 0.35) / 0.30))
            dh = dh * (1.0 - 0.5 * skin)
            sat_m = 1.0 + (sat_m - 1.0) * (1.0 - 0.5 * skin)
            h = h + dh * gate
            s = s * (1.0 + (sat_m - 1.0) * gate)
            v = v * (1.0 + (val_m - 1.0) * gate)
            if self.vibrance:
                s = s + (1.0 - np.clip(s, 0.0, 1.0)) * np.clip(s, 0.0, 1.0) * self.vibrance
            s = s * self.global_sat
            if self.bright_desat:
                t = smoothstep((np.clip(v, 0.0, 1.0) - 0.50) / 0.35)
                s = s * (1.0 - self.bright_desat * t *
                         (1.0 - self.bright_blue_exempt * blue_share))
            rgb = hsv_to_rgb(h, np.clip(s, 0.0, 1.0), v)
        rgb = self.curve.apply(rgb)
        if any(self.split_shadow) or any(self.split_highlight):
            lum = np.clip(luminance(rgb), 0.0, 1.0)
            # 权重只在暗/亮两端起作用，中调保持干净
            w_sh = smoothstep((0.60 - lum) / 0.60)
            w_hi = smoothstep((lum - 0.40) / 0.60)
            rgb = (rgb + w_sh[:, None] * np.array(self.split_shadow)[None, :]
                   + w_hi[:, None] * np.array(self.split_highlight)[None, :])
        return np.clip(rgb, 0.0, 1.0)


def compose(*transforms):
    """函数复合：依次套用（中间裁剪到 [0,1]，与真实图片管线一致）。"""
    def fn(rgb):
        for t in transforms:
            rgb = t.apply(rgb)
        return rgb
    return fn


# ---------------------------------------------------------------- 各款参数
# 2026-12-27 重烘（Fu：对比图挺好、相机里没差异）：根源是 LUT 本体
# 色相偏移太小 + App 强度混合（默认实际约 0.55、满格封顶 0.65）稀释，
# 且离线对比图旧版按 LUT 100% 无混合出图，与相机里对不上。
# 本轮：标志色相偏移加大到 20-30°、各机方向相反拉开（808 绿往青 vs
# 5s 绿往黄、CN 影青 vs NN 高光琥珀、P9 影蓝紫高光橙黄、CC 选择性
# 去饱和、哈苏靠明度/曲线干净不硬加色相），分离色调做性格放大器，
# 通道串扰矩阵模拟染料串扰，肤色保护 + 中性门控。
# 第二风格不再是第一风格的缩放版，各有独立轴（自然=暖净低对比、
# 人像=暖肤柔和、清透=冷净、标准=中性深沉），同机两款也要可辨。
# 验收（--check 按 App 真实管线：LUT -> 黑位锚定 -> 强度混合）：
# 任意两款平均 ΔE 尽量 >6（同机两款 3-6），满格平均饱和不过艳。

def nokia808_strong():
    """808 浓：冷、墨绿（绿 +26° 往青）、蓝蔚、强 S、暗部青绿。"""
    return Transform(
        wb=(0.96, 1.0, 1.04),
        matrix=((1.02, -0.02, 0.00), (-0.01, 1.03, -0.02), (0.00, -0.03, 1.05)),
        bands=[
            Band(0,   38, dhue=-4,  sat=1.05, val=0.84),   # 红深正
            Band(38,  38, dhue=-4,  sat=0.88, val=0.96),   # 橙去黄
            Band(62,  30, dhue=-8,  sat=0.88, val=0.98),   # 黄退
            Band(108, 46, dhue=+26, sat=1.42, val=0.62),   # 绿墨青深
            Band(185, 32, dhue=+6,  sat=1.22, val=0.96),
            Band(218, 48, dhue=+8,  sat=1.42, val=0.98),   # 蓝蔚
            Band(300, 45, dhue=-4,  sat=1.05, val=0.95),
        ],
        vibrance=0.20,
        curve=Curve(k=0.38),
        split_shadow=(-0.018, +0.014, +0.016),
        split_highlight=(-0.014, 0.0, +0.018),
    )


def nokia808_natural():
    """808 自然：中性偏暖、绿微青、对比柔（续批二十一与
    5s 清透冷净/HNCS 冷净拉开：暖白平衡+绿饱和略提）。"""
    return Transform(
        wb=(1.025, 1.0, 0.975),
        bands=[
            Band(0,   38, dhue=+2,  sat=1.02, val=0.94),
            Band(38,  38, dhue=+2,  sat=0.98, val=1.01),
            Band(62,  30, dhue=-2,  sat=0.98, val=1.02),
            Band(108, 50, dhue=+14, sat=1.26, val=0.84),
            Band(185, 36, dhue=+2,  sat=1.08, val=1.00),
            Band(218, 48, dhue=+2,  sat=1.18, val=1.02),
            Band(300, 45, dhue=0,   sat=1.00, val=1.00),
        ],
        vibrance=0.08,
        curve=Curve(k=0.16, black_lift=0.010, gain=1.02),
        split_shadow=(-0.006, +0.004, +0.006),
        split_highlight=(+0.008, +0.002, -0.006),
    )


def hasselblad_hncs():
    """哈苏 HNCS 净：色相几乎不动，靠亮净通透、软曲线、灰干净；
    橙黄退、蓝蔚蓝、绿翠但不浓。"""
    return Transform(
        wb=(0.98, 1.0, 1.03),
        bands=[
            Band(0,   40, dhue=-4,  sat=1.02, val=0.92),
            Band(30,  35, dhue=-4,  sat=0.78, val=1.04),   # 橙退（肤色净）
            Band(55,  35, dhue=-6,  sat=0.80, val=1.04),
            Band(110, 55, dhue=+10, sat=1.10, val=0.92),
            Band(185, 40, dhue=+8,  sat=1.08, val=1.00),
            Band(218, 50, dhue=-6,  sat=1.36, val=1.02),   # 蓝蔚蓝（往紫蓝）
            Band(280, 45, dhue=0,   sat=1.10, val=1.02),
        ],
        vibrance=0.06,
        curve=Curve(k=0.20, hi_thresh=0.72, hi_factor=0.80,
                    black_lift=0.032, gain=1.08),
        split_shadow=(-0.006, +0.002, +0.010),
        split_highlight=(+0.004, +0.002, -0.004),
    )


def hasselblad_portrait():
    """哈苏人像：暖肤、柔和低对比、整体降饱和，与 HNCS 冷净拉开。"""
    return Transform(
        wb=(1.045, 1.0, 0.95),
        bands=[
            Band(0,   40, dhue=+4,  sat=0.96, val=0.98),
            Band(30,  38, dhue=+2,  sat=0.86, val=1.07),   # 肤色亮润
            Band(55,  35, dhue=-2,  sat=0.82, val=1.05),
            Band(110, 55, dhue=+8,  sat=0.96, val=0.98),
            Band(185, 40, dhue=+2,  sat=0.94, val=1.02),
            Band(218, 50, dhue=+2,  sat=1.02, val=1.04),
            Band(280, 45, dhue=+4,  sat=0.94, val=1.02),
        ],
        global_sat=0.94,
        curve=Curve(k=0.12, hi_thresh=0.74, hi_factor=0.78,
                    black_lift=0.028, gain=1.03),
        split_shadow=(+0.010, +0.002, -0.008),
        split_highlight=(+0.014, +0.004, -0.012),
    )


def iphone5s_vintage():
    """5s 古早：微暖黄绿（Fu：暖黄减弱，绿 -9°）、褪色抬黑、窄动态。"""
    return Transform(
        wb=(1.03, 1.01, 0.95),
        matrix=((1.03, 0.01, -0.02), (0.01, 1.01, -0.01), (-0.02, 0.00, 0.97)),
        bands=[
            Band(0,   45, dhue=+8,  sat=0.92, val=1.08),   # 红往橙亮
            Band(30,  40, dhue=+4,  sat=1.00, val=1.05),
            Band(55,  40, dhue=-8,  sat=0.94, val=1.04),
            Band(95,  65, dhue=-9,  sat=0.82, val=1.10),   # 绿微黄绿
            Band(185, 45, dhue=-4, sat=1.06, val=0.98),   # 青微绿（续批二十一回收）
            Band(215, 60, dhue=-4, sat=1.34, val=0.86),   # 蓝微青（旧 -20° 实测过青）
            Band(280, 50, dhue=+6,  sat=0.88, val=1.02),
        ],
        global_sat=0.95,
        curve=Curve(k=0.16, fade_lift=0.055, fade_slope=0.92,
                    hi_thresh=0.76, hi_factor=0.80),
        split_shadow=(+0.010, +0.012, -0.012),             # 暗部微黄绿
        split_highlight=(+0.013, +0.007, -0.016),          # 高光微暖
    )


def iphone5s_clear():
    """5s 清透：冷净、低饱和、黑位不抬（续批二十一与
    808 自然暖/HNCS 净拉开：更冷白平衡+蓝饱和略提）。"""
    return Transform(
        wb=(0.975, 1.0, 1.055),
        bands=[
            Band(0,   45, dhue=+2,  sat=0.94, val=1.02),
            Band(30,  40, dhue=0,   sat=0.90, val=1.03),
            Band(55,  40, dhue=-4,  sat=0.90, val=1.02),
            Band(95,  60, dhue=-6,  sat=0.88, val=1.04),
            Band(185, 45, dhue=+4,  sat=1.06, val=1.00),
            Band(215, 55, dhue=-8, sat=1.34, val=0.90),
            Band(280, 50, dhue=0,   sat=0.92, val=1.00),
        ],
        global_sat=0.96,
        curve=Curve(k=0.23, black_lift=0.002, gain=1.005,
                    hi_thresh=0.80, hi_factor=0.86),
        split_shadow=(-0.008, +0.002, +0.012),
        split_highlight=(-0.004, 0.0, +0.008),
    )


def fuji_provia():
    """Provia 基准：绿翠 +18°、饱和足、中性干净、对比中。"""
    return Transform(
        wb=(1.0, 1.0, 1.0),
        bands=[
            Band(0,  38, dhue=-2,  sat=1.12, val=0.94),
            Band(30,  32, dhue=-2,  sat=0.96, val=1.00),
            Band(55,  28, dhue=-4,  sat=0.98, val=1.00),
            Band(105, 50, dhue=+20, sat=1.28, val=0.86),
            Band(185, 38, dhue=+10, sat=1.24, val=0.92),
            Band(218, 48, dhue=+4,  sat=1.32, val=0.92),
            Band(300, 42, dhue=-2,  sat=1.06, val=0.98),
        ],
        vibrance=0.10,
        curve=Curve(k=0.18),
    )


def fuji_cc_increment():
    """CC 增量（叠 Provia）：选择性去饱和保红蓝、黄绿橙退、沉稳。"""
    return Transform(
        wb=(1.01, 1.0, 0.98),
        bands=[
            Band(0,  38, dhue=+2, sat=0.98, val=0.97),
            Band(30,  32, dhue=-6, sat=0.72, val=0.98),
            Band(55,  28, dhue=-8, sat=0.66, val=1.00),
            Band(105, 50, dhue=-10, sat=0.68, val=0.96),   # 绿不往青、退橄榄
            Band(185, 38, dhue=-4, sat=0.86, val=0.97),
            Band(218, 48, dhue=-4, sat=1.00, val=0.92),    # 蓝保住
            Band(300, 42, dhue=-4, sat=0.80, val=0.98),
        ],
        bright_desat=0.14,
        bright_blue_exempt=0.85,
        curve=Curve(k=0.24, mode="luma"),
        split_shadow=(-0.004, +0.002, +0.008),
    )


def fuji_cn_increment():
    """CN 增量（叠 Provia）：绿墨青（续批二十一 +26->+13，
    实测绿 +32° 过青）、影青、高光暖、强 S。"""
    return Transform(
        bands=[
            Band(0,  38, dhue=+8, sat=1.02, val=0.94),
            Band(30,  32, dhue=-2, sat=0.80, val=1.00),
            Band(55,  28, dhue=-4, sat=0.66, val=1.02),
            Band(105, 50, dhue=+13, sat=0.90, val=0.94),
            Band(185, 38, dhue=+10, sat=1.00, val=0.96),
            Band(218, 48, dhue=+2, sat=0.96, val=0.96),
            Band(300, 42, dhue=0,  sat=0.92, val=0.97),
        ],
        curve=Curve(k=0.34, midhi_lift=0.05, mode="luma"),
        split_shadow=(-0.020, +0.014, +0.030),             # 影青（灵魂）
        split_highlight=(+0.024, +0.004, -0.018),          # 高光暖
    )


def fuji_nn_increment():
    """NN 增量（叠 Provia）：绿橄榄退、橙红保、高光琥珀、影暖褪。"""
    return Transform(
        wb=(1.05, 1.0, 0.93),
        bands=[
            Band(0,  38, dhue=+8, sat=1.10, val=1.00),
            Band(30,  32, dhue=+4, sat=1.04, val=1.02),
            Band(55,  28, dhue=-10, sat=0.98, val=1.04),
            Band(105, 50, dhue=-16, sat=0.60, val=1.05),   # 绿橄榄退
            Band(185, 38, dhue=-6, sat=0.92, val=1.02),
            Band(218, 48, dhue=-2, sat=0.98, val=1.00),
            Band(300, 42, dhue=+4, sat=0.98, val=1.00),
        ],
        curve=Curve(k=0.10, fade_lift=0.040, fade_slope=0.95),
        split_shadow=(+0.016, +0.006, -0.012),             # 影暖
        split_highlight=(+0.032, +0.012, -0.030),          # 高光琥珀
    )


def huawei_p9_leica(vivid=False):
    """P9 徕卡：红扎实、绿深沉、蓝青冷、影蓝紫高光橙黄德味。
    标准=中性深沉；鲜艳=分离色调与饱和全开，两款可辨。"""
    f = 1.0 if vivid else 0.84  # 标准也带足德味（Fu：德味一点都没有）
    t = Transform(
        wb=(0.975, 1.0, 1.045),
        matrix=((1.03, -0.01, -0.01), (0.00, 1.01, -0.01), (-0.01, -0.02, 1.04)),
        bands=[
            # 鲜艳续批二十一：红/橙饱和再提、明度回收少死黑；
            # 标准档参数不变（德味深沉保留）
            Band(0,   38, dhue=-4,  sat=1.42 if vivid else 1.30,
                 val=0.87 if vivid else 0.80),
            Band(30,  34, dhue=-2,  sat=1.06 if vivid else 0.90,
                 val=1.02 if vivid else 1.00),
            Band(55,  30, dhue=-5,  sat=0.98, val=0.98),
            Band(105, 50, dhue=+16, sat=1.30, val=0.66),   # 绿沉下去
            Band(185, 38, dhue=+6,  sat=1.16, val=0.90),
            Band(215, 48, dhue=+6,  sat=1.38, val=0.86),   # 蓝青冷
            Band(300, 42, dhue=-4,  sat=1.12, val=0.94),
        ],
        vibrance=0.22 if vivid else 0.10,
        global_sat=1.08 if vivid else 0.95,
        curve=Curve(k=0.30 if vivid else 0.46, hi_thresh=0.82, hi_factor=0.84,
                    black_lift=0.014 if vivid else 0.0),  # 鲜艳少死黑
        split_shadow=(-0.010, -0.006, +0.040),             # 影蓝紫（德味）
        split_highlight=(+0.038, +0.012, -0.030),          # 高光橙黄（德味）
    )
    return t if vivid else t.scaled(f)


def ricoh_positive_enhance():
    """理光正片增强（叠在 ColorReps 拟合 LUT 输出上）：红实、蓝强、绿微黄。"""
    return Transform(
        bands=[
            Band(0,  38, dhue=-2, sat=1.14, val=0.94),
            Band(30,  32, dhue=-2, sat=1.02, val=0.99),
            Band(55,  28, dhue=-4, sat=1.04, val=0.99),
            Band(105, 50, dhue=-8, sat=1.10, val=0.92),
            Band(185, 38, dhue=-4, sat=1.12, val=0.94),
            Band(218, 48, dhue=+2, sat=1.20, val=0.92),
            Band(300, 42, dhue=-2, sat=1.06, val=0.96),
        ],
        vibrance=0.10,
        curve=Curve(k=0.16),
    )


def ricoh_positive_correct(rgb, grid):
    """源拟合 LUT 中间调异常抬升（0.5->0.70）且 0.5-0.69 非单调
    回落，成片发灰过曝（Fu 2026-12-27）。按输入亮度给增益因子
    压回正片影调（中间调 0.52、高光滚降恢复），色相比率保留，
    低中饱和微补。"""
    in_lum = luminance(grid)
    factor = np.interp(in_lum, [0, 0.25, 0.5, 0.625, 0.75, 1.0],
                       [1.0, 0.85, 0.74, 0.95, 1.0, 1.0])
    out = rgb * factor[:, None]
    lum2 = luminance(out)[:, None]
    return np.clip(lum2 + (out - lum2) * 1.08, 0.0, 1.0)





def ricoh_negative_enhance():
    """理光负片增强：红褪朱红、蓝 muted、绿带蓝、褪色抬黑。"""
    return Transform(
        wb=(1.02, 1.0, 0.97),
        bands=[
            Band(0,  38, dhue=+10, sat=0.82, val=1.00),
            Band(30,  32, dhue=+4,  sat=0.88, val=1.02),
            Band(55,  28, dhue=-2,  sat=0.84, val=1.03),
            Band(105, 50, dhue=+14, sat=0.86, val=0.98),
            Band(185, 38, dhue=+6,  sat=0.88, val=1.00),
            Band(218, 48, dhue=+4,  sat=0.80, val=1.02),
            Band(300, 42, dhue=+6,  sat=0.86, val=1.00),
        ],
        global_sat=0.94,
        curve=Curve(k=0.08, fade_lift=0.035, fade_slope=0.96),
        split_shadow=(+0.008, +0.010, +0.002),
        split_highlight=(+0.018, +0.006, -0.014),
    )


STRENGTHEN = 1.30  # 色彩力度再加（Fu 2026-12-27：力度还是不够；满格饱和 --check 把关）


def strengthen(fn, f=STRENGTHEN):
    """LUT 输出偏离恒等的部分整体放大 f 倍：色相偏移/分离色调/
    选择性饱和同步拉开，方向不变；中性轴偏离本就小，放大后
    仍近中性（--check 探针黑/中灰/白验证）。满格饱和由
    --check 把关，不过艳才出包。"""
    def wrapped(grid):
        out = fn(grid)
        return grid + (out - grid) * f
    return wrapped


def build_luts():
    """文件名 -> (TITLE, 变换函数)。理光以 refs/ricohgr/ 原始拟合
    LUT 为源、叠增强变换重烘（幂等，不叠加自身输出）。
    全部变换经 strengthen 放大偏离，差异再拉一点。"""
    provia = fuji_provia()
    luts = {
        "Nokia808Vivid": ("Nokia 808 Vivid (baked sRGB, hue-separated)",
                          strengthen(compose(nokia808_strong()))),
        "Nokia808Natural": ("Nokia 808 Natural (baked sRGB, warm clean)",
                            strengthen(compose(nokia808_natural()))),
        "HasselbladX2DHNCS": ("Hasselblad X2D HNCS (baked sRGB, clean)",
                              strengthen(compose(hasselblad_hncs()))),
        "HasselbladX2DPortrait": ("Hasselblad X2D Portrait (baked sRGB, warm skin)",
                                  strengthen(compose(hasselblad_portrait()))),
        "IPhone5sVintage": ("iPhone 5s Vintage (baked sRGB, warm faded)",
                            strengthen(compose(iphone5s_vintage()))),
        "IPhone5sClear": ("iPhone 5s Clear (baked sRGB, cool clean)",
                          strengthen(compose(iphone5s_clear()))),
        "FujifilmCC": ("Fujifilm Classic Chrome look (baked sRGB, Provia+CC)",
                       strengthen(compose(provia, fuji_cc_increment()))),
        "FujifilmCN": ("Fujifilm Classic Neg look (baked sRGB, Provia+CN)",
                       strengthen(compose(provia, fuji_cn_increment()))),
        "FujifilmNN": ("Fujifilm Nostalgic Neg look (baked sRGB, Provia+NN)",
                       strengthen(compose(provia, fuji_nn_increment()))),
        "HuaweiP9LeicaStandard": ("Huawei P9 Leica Standard (baked sRGB)",
                                  strengthen(compose(huawei_p9_leica(vivid=False)))),
        "HuaweiP9LeicaVivid": ("Huawei P9 Leica Vivid (baked sRGB)",
                               strengthen(compose(huawei_p9_leica(vivid=True)))),
    }
    for name, enhance in (("RicohGRPositive", ricoh_positive_enhance()),
                          ("RicohGRNegative", ricoh_negative_enhance())):
        src = load_cube(os.path.join(ROOT, "refs", "ricohgr", name + ".cube"))

        def fn(grid, src=src, enhance=enhance, name=name):
            out = enhance.apply(apply_lut(src, grid.reshape(-1, 1, 3)).reshape(-1, 3))
            return ricoh_positive_correct(out, grid) if name == "RicohGRPositive" else out

        # 正片校正后不再 strengthen 放大偏离（会把中间调再抬回去）
        luts[name] = (f"Ricoh GR {name[7:]} (ColorReps fit + enhanced, sRGB)",
                      fn if name == "RicohGRPositive" else strengthen(fn))
    return luts



# ---------------------------------------------------------------- 烘焙

def bake(name, title, fn, lut_dir=LUT_DIR):
    axis = np.linspace(0.0, 1.0, SIZE)
    # 标准 .cube 顺序：for b, for g, for r（r 变化最快）
    bb, gg, rr = np.meshgrid(axis, axis, axis, indexing="ij")
    grid = np.stack([rr.ravel(), gg.ravel(), bb.ravel()], axis=1)
    out = np.clip(fn(grid), 0.0, 1.0)
    path = os.path.join(lut_dir, name + ".cube")
    with open(path, "w") as fh:
        fh.write(f'TITLE "{title}"\n')
        fh.write(f"LUT_3D_SIZE {SIZE}\n")
        fh.write("DOMAIN_MIN 0.0 0.0 0.0\n")
        fh.write("DOMAIN_MAX 1.0 1.0 1.0\n")
        for r, g, b in out:
            fh.write(f"{r:.6f} {g:.6f} {b:.6f}\n")
    print(f"{name}.cube  数据行 {len(out)}  -> {path}")
    return path


# ---------------------------------------------------------------- 验证

def load_cube(path):
    """读 .cube 并严格校验：尺寸/行数/DOMAIN/有限值，
    异常抛带路径的 ValueError（旧版裸 assert 难定位）。"""
    data = []
    size = None
    domain_min = np.zeros(3)
    domain_max = np.ones(3)
    with open(path, encoding="utf-8") as fh:
        for lineno, raw in enumerate(fh, 1):
            line = raw.strip()
            if not line or line.startswith("#"):
                continue
            try:
                if line.startswith("LUT_3D_SIZE"):
                    if size is not None:
                        raise ValueError("LUT_3D_SIZE 重复")
                    size = int(line.split()[-1])
                elif line.startswith("DOMAIN_MIN"):
                    domain_min = np.array(
                        [float(v) for v in line.split()[1:4]])
                    if len(domain_min) != 3:
                        raise ValueError("DOMAIN_MIN 须 3 个数")
                elif line.startswith("DOMAIN_MAX"):
                    domain_max = np.array(
                        [float(v) for v in line.split()[1:4]])
                    if len(domain_max) != 3:
                        raise ValueError("DOMAIN_MAX 须 3 个数")
                elif line[0].isdigit() or line[0] in "+-.":
                    parts = line.split()
                    if len(parts) != 3:
                        raise ValueError(f"数据行须 3 列，实际 {len(parts)}")
                    data.append([float(x) for x in parts])
            except ValueError as exc:
                raise ValueError(f"{path}:{lineno}: {exc}") from exc
    if size != SIZE:
        raise ValueError(f"{path}: 期望 LUT_3D_SIZE {SIZE}，实际 {size}")
    if len(data) != SIZE ** 3:
        raise ValueError(
            f"{path}: 期望 {SIZE ** 3} 行数据，实际 {len(data)}")
    if not (np.allclose(domain_min, 0.0)
            and np.allclose(domain_max, 1.0)):
        raise ValueError(
            f"{path}: 不支持的 DOMAIN {domain_min}..{domain_max}")
    arr = np.array(data, dtype=np.float64)
    if not np.all(np.isfinite(arr)):
        raise ValueError(f"{path}: 数据含 NaN/Inf")
    return arr.reshape(SIZE, SIZE, SIZE, 3)   # [b, g, r]


def apply_lut(lut, img):
    """三线性插值套 LUT。img: (H,W,3) float 0-1。"""
    x = np.clip(img, 0.0, 1.0) * (SIZE - 1)
    lo = np.floor(x).astype(int)
    lo = np.minimum(lo, SIZE - 2)
    frac = x - lo
    r0, g0, b0 = lo[..., 0], lo[..., 1], lo[..., 2]
    fr, fg, fb = frac[..., 0:1], frac[..., 1:2], frac[..., 2:3]
    c000 = lut[b0, g0, r0];     c100 = lut[b0, g0, r0 + 1]
    c010 = lut[b0, g0 + 1, r0]; c110 = lut[b0, g0 + 1, r0 + 1]
    c001 = lut[b0 + 1, g0, r0];     c101 = lut[b0 + 1, g0, r0 + 1]
    c011 = lut[b0 + 1, g0 + 1, r0]; c111 = lut[b0 + 1, g0 + 1, r0 + 1]
    return (((c000 * (1 - fr) + c100 * fr) * (1 - fg)
             + (c010 * (1 - fr) + c110 * fr) * fg) * (1 - fb)
            + ((c001 * (1 - fr) + c101 * fr) * (1 - fg)
               + (c011 * (1 - fr) + c111 * fr) * fg) * fb)


def circ_mean_deg(hues):
    rad = np.deg2rad(hues)
    return float(np.rad2deg(np.arctan2(np.sin(rad).mean(), np.cos(rad).mean())) % 360.0)


def hue_delta(a, b):
    return (a - b + 180.0) % 360.0 - 180.0


def stats(orig, out):
    """平均饱和 + 绿/蓝/红色相变化（色区按原图划分，同像素对比）。"""
    ho, so, vo = rgb_to_hsv(orig.reshape(-1, 3))
    hn, sn, vn = rgb_to_hsv(out.reshape(-1, 3))
    res = {"sat": float(sn.mean()), "sat_orig": float(so.mean())}
    zones = {"绿": (60, 160), "蓝": (190, 260), "红": None}
    for name, rng in zones.items():
        if rng:
            m = (so > 0.25) & (vo > 0.15) & (ho >= rng[0]) & (ho < rng[1])
        else:
            m = (so > 0.25) & (vo > 0.15) & ((ho >= 330) | (ho < 20))
        if m.sum() > 200:
            res[name] = (circ_mean_deg(ho[m]), circ_mean_deg(hn[m]),
                         float(so[m].mean()), float(sn[m].mean()),
                         float(vo[m].mean()), float(vn[m].mean()))
        else:
            res[name] = None
    lum_o, lum_n = luminance(orig.reshape(-1, 3)), luminance(out.reshape(-1, 3))
    res["p5"] = (float(np.percentile(lum_o, 5)), float(np.percentile(lum_n, 5)))
    res["p95"] = (float(np.percentile(lum_o, 95)), float(np.percentile(lum_n, 95)))
    res["clip_hi"] = (float((lum_o > 0.98).mean() * 100),
                      float((lum_n > 0.98).mean() * 100))
    res["clip_lo"] = (float((lum_o < 0.02).mean() * 100),
                      float((lum_n < 0.02).mean() * 100))
    return res


LABELS = [
    ("Nokia808Vivid", "808 浓"), ("Nokia808Natural", "808 自然"),
    ("HasselbladX2DHNCS", "哈苏 HNCS"), ("HasselbladX2DPortrait", "哈苏人像"),
    ("IPhone5sVintage", "5s 古早"), ("IPhone5sClear", "5s 清透"),
    ("RicohGRPositive", "理光正片"), ("RicohGRNegative", "理光负片"),
("FujifilmCC", "富士 CC"),
    ("FujifilmCN", "富士 CN"), ("FujifilmNN", "富士 NN"),
    ("HuaweiP9LeicaStandard", "P9 标准"), ("HuaweiP9LeicaVivid", "P9 鲜艳"),
]

# 与 FilmStock.defaultStrength 同步（改一处改两处）
DEFAULTS = {
    "Nokia808Vivid": 0.65, "Nokia808Natural": 0.67,
    "HasselbladX2DHNCS": 0.68, "HasselbladX2DPortrait": 0.67,
    "IPhone5sVintage": 0.65, "IPhone5sClear": 0.68,
    "RicohGRPositive": 0.68, "RicohGRNegative": 0.67, "FujifilmCC": 0.67,
    "FujifilmCN": 0.64, "FujifilmNN": 0.68,
    "HuaweiP9LeicaStandard": 0.67, "HuaweiP9LeicaVivid": 0.65,
}


def black_anchor(rgb):
    """FilmProcessor 黑位锚定 CIToneCurve 五点近似（单调插值）。"""
    return np.interp(rgb, [0, 0.15, 0.5, 0.85, 1.0],
                     [0, 0.12, 0.5, 0.87, 1.0])


def app_apply(lut, arr, strength):
    """App 真实色彩管线：LUT(sRGB) -> 黑位锚定 -> 与原图强度混合
    （强度分段重映射：UI 0.66->实际 0.6045，满格 0.75）。对比图必须走这里，
    旧版 LUT 100% 无混合出图与相机里对不上（Fu 反馈）。"""
    out = black_anchor(np.clip(apply_lut(lut, arr), 0.0, 1.0))
    ui = min(max(strength, 0.0), 1.0)
    k = ui * 0.916 if ui <= 0.66 else 0.6045 + (ui - 0.66) * 0.428
    return arr * (1.0 - k) + out * k


def to_lab(rgb):
    c = np.where(rgb <= 0.04045, rgb / 12.92,
                 ((rgb + 0.055) / 1.055) ** 2.4)
    xyz = c @ np.array([[0.4124, 0.2126, 0.0193],
                        [0.3576, 0.7152, 0.1192],
                        [0.1805, 0.0722, 0.9505]]).T
    xyz = xyz / np.array([0.95047, 1.0, 1.08883])
    f = np.where(xyz > 0.008856, np.cbrt(xyz), 7.787 * xyz + 16 / 116)
    return np.stack([116 * f[..., 1] - 16,
                     500 * (f[..., 0] - f[..., 1]),
                     200 * (f[..., 1] - f[..., 2])], axis=-1)


def verify_defaults_sync():
    """DEFAULTS 与 FilmStock.defaultStrength 单一数据源校验：
    解析 Swift 源码 cubeName/defaultStrength 对，漂移即报错，
    防改一处漏一处导致对比图与 App 默认强度对不上。"""
    swift = os.path.join(ROOT, "FilmCamera", "CameraTypes.swift")
    with open(swift, encoding="utf-8") as fh:
        text = fh.read()
    found = {name: float(value) for name, value in re.findall(
        r'cubeName:\s*"(\w+)",\s*defaultStrength:\s*([0-9.]+)', text)}
    if found != DEFAULTS:
        raise ValueError(
            f"DEFAULTS 与 FilmStock.defaultStrength 不一致: "
            f"swift={found} bake={DEFAULTS}")
    print("DEFAULTS 与 FilmStock.defaultStrength 一致（13 款）")


def verify_ricoh_positive(lut):
    """理光正片中性轴门禁：灰阶单调、中灰不异常抬升
    （源拟合 LUT 曾 0.5->0.70 发灰过曝，校正后须守住）。"""
    ramp = np.linspace(0.0, 1.0, 33)
    probe = np.stack([ramp, ramp, ramp], axis=1).reshape(-1, 1, 3)
    lum = luminance(apply_lut(lut, probe).reshape(-1, 3))
    if np.any(np.diff(lum) < -0.005):
        raise ValueError(f"RicohGRPositive 中性轴非单调: {lum}")
    mid = float(lum[16])
    if not 0.42 <= mid <= 0.62:
        raise ValueError(f"RicohGRPositive 中灰异常: {mid:.3f}")
    print(f"RicohGRPositive 中性轴单调，中灰 {mid:.3f}")


def check(lut_dir=LUT_DIR, out_dir=None):
    import itertools
    from PIL import Image, ImageDraw, ImageFont

    verify_defaults_sync()
    luts = {name: load_cube(os.path.join(lut_dir, name + ".cube"))
            for name, _ in LABELS}
    verify_ricoh_positive(luts["RicohGRPositive"])
    print("13 个 .cube 数据行校验通过：35937 行 (33^3)")
    probe = np.array([[[0.0, 0.0, 0.0], [0.5, 0.5, 0.5], [1.0, 1.0, 1.0]]])
    for name, label in LABELS:
        pts = apply_lut(luts[name], probe)[0]
        fmt = lambda p: "(" + ",".join(f"{v:.3f}" for v in p) + ")"
        print(f"{label:<10} 黑{fmt(pts[0])} 中灰{fmt(pts[1])} 白{fmt(pts[2])}")
    print()

    font_path = "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc"
    font = ImageFont.truetype(font_path, 26) if os.path.exists(font_path) \
        else ImageFont.load_default()
    thumb_w, thumb_h, bar = 480, 360, 40
    cols = 1 + len(LABELS)

    for tag, strength_of in (("defaults", lambda n: DEFAULTS[n]),
                             ("full100", lambda n: 1.0)):
        sheet = Image.new("RGB", (cols * thumb_w, 2 * (thumb_h + bar)),
                          (24, 24, 24))
        draw = ImageDraw.Draw(sheet)
        for row, fname in enumerate(["test-reference.jpg",
                                     "test-reference-2.jpg"]):
            img = Image.open(os.path.join(ROOT, fname)).convert("RGB")
            arr = np.asarray(img, dtype=np.float64) / 255.0
            small = np.asarray(img.resize((402, 301)), dtype=np.float64) / 255.0
            outs = {}
            print(f"== {tag} {fname}（App 管线：LUT->锚定->混合）==")
            cells = [("原图", arr)]
            for name, label in LABELS:
                out = np.clip(app_apply(luts[name], arr, strength_of(name)),
                              0.0, 1.0)
                cells.append((label, out))
                outs[name] = app_apply(luts[name], small, strength_of(name))
                st = stats(arr, out)
                de = float(np.linalg.norm(
                    to_lab(outs[name]) - to_lab(small), axis=-1).mean())
                parts = [f"{label:<10} ΔEvs原图 {de:5.2f} "
                         f"平均饱和 {st['sat_orig']:.3f}->{st['sat']:.3f}"]
                for zone in "绿蓝红":
                    z = st[zone]
                    if z:
                        parts.append(
                            f"{zone}色相 {z[0]:.0f}->{z[1]:.0f}°"
                            f"({hue_delta(z[1], z[0]):+.0f}) "
                            f"饱和 {z[2]:.2f}->{z[3]:.2f}")
                parts.append(f"p5 {st['p5'][0]:.3f}->{st['p5'][1]:.3f} "
                             f"近白 {st['clip_hi'][0]:.2f}->{st['clip_hi'][1]:.2f}% "
                             f"近黑 {st['clip_lo'][0]:.2f}->{st['clip_lo'][1]:.2f}%")
                print("  ".join(parts))
            des = sorted(
                (float(np.linalg.norm(to_lab(outs[a]) - to_lab(outs[b]),
                                      axis=-1).mean()), a, b)
                for a, b in itertools.combinations(outs, 2))
            label_of = dict(LABELS)
            print(f"两两 ΔE min {des[0][0]:.2f} / 中位 "
                  f"{des[len(des) // 2][0]:.2f} / max {des[-1][0]:.2f}")
            print("最接近六对:", [(label_of[a], label_of[b], round(d, 2))
                                   for d, a, b in des[:6]])
            for col, (label, cell) in enumerate(cells):
                thumb = Image.fromarray((cell * 255).round().astype(np.uint8)) \
                    .resize((thumb_w, thumb_h), Image.LANCZOS)
                x, y = col * thumb_w, row * (thumb_h + bar)
                sheet.paste(thumb, (x, y + bar))
                draw.text((x + 12, y + 6), label, fill=(240, 240, 240),
                          font=font)
            print()
        out_path = os.path.join(
            out_dir or os.path.expanduser("~/workspace/your_files"),
            f"lumen-color-compare-{tag}.jpg")
        os.makedirs(os.path.dirname(out_path), exist_ok=True)
        sheet.save(out_path, quality=90)
        print(f"对比图 -> {out_path}  {sheet.size}")



def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--check", action="store_true",
                    help="读回 .cube 按 App 管线套图验证并出对比图")
    ap.add_argument("--check-only", action="store_true",
                    help="只验证现有 .cube，不重烘")
    ap.add_argument("--lut-dir", default=LUT_DIR,
                    help="LUT 输出/读取目录（默认 FilmCamera/LUTs）")
    ap.add_argument("--out-dir", default=None,
                    help="对比图输出目录（默认 ~/workspace/your_files）")
    args = ap.parse_args()
    verify_defaults_sync()
    if not args.check_only:
        os.makedirs(args.lut_dir, exist_ok=True)
        for name, (title, fn) in build_luts().items():
            bake(name, title, fn, lut_dir=args.lut_dir)
    if args.check or args.check_only:
        print()
        check(lut_dir=args.lut_dir, out_dir=args.out_dir)


if __name__ == "__main__":
    main()
