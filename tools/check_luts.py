#!/usr/bin/env python3
"""LUT 单一真源 + 质量校验（CI 护栏）。

硬失败（exit 1）：
- CameraTypes.swift 的 cubeName 清单与 FilmCamera/LUTs/ 文件不一一对应
- 格式非法、数据行数 != size^3、NaN/Inf、数值越界 [0,1]（容差 1e-4）
- DOMAIN 不是 0..1（管线按 sRGB 0..1 采样，声明不符会整体偏色）
- 灰阶轴亮度明显倒退（>0.002）或单步跳变 >0.10（渐变断层/色带）
- 相邻格点单通道跳变 >0.50（烘焙撕裂，插值必出硬边）

警告（不失败，打印供调色参考；现有风格性格所致，不强改色彩）：
- 相邻格点跳变 >0.18（饱和角落串色偏猛）
- 灰阶色偏 >0.12（中性灰被染得较重）
- 高光裁切格点占比 >10%（任一通道 >=0.999）
- 灰阶单步 >0.06 或网格 <33（渐变细腻度余量小）

用法：python3 tools/check_luts.py（仓库根目录执行）
"""
import math
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
STOCK = ROOT / "FilmCamera" / "CameraTypes.swift"
LUT_DIR = ROOT / "FilmCamera" / "LUTs"

RANGE_TOL = 1e-4
GRAY_REVERSAL_MAX = 0.002
GRAY_STEP_MAX = 0.10
NEIGHBOR_JUMP_MAX = 0.50
NEIGHBOR_WARN = 0.18
GRAY_CAST_WARN = 0.12
GRAY_STEP_WARN = 0.06
CLIP_WARN_PCT = 10.0


def declared_cubes() -> list[str]:
    text = STOCK.read_text(encoding="utf-8")
    # 只取内置风格声明（cubeName: "X"），导入 LUT 的 cubeName: name 不计
    return re.findall(r'cubeName:\s*"([^"]+)"', text)


def parse_cube(path: Path):
    """返回 (size, [(r,g,b), ...], errors)。数据按 .cube 规范
    R 变化最快、B 最慢，即 index = (b*size + g)*size + r。"""
    errors: list[str] = []
    size = None
    values: list[tuple[float, float, float]] = []
    for lineno, raw in enumerate(
            path.read_text(encoding="utf-8", errors="strict").splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("TITLE"):
            continue
        if line.startswith("LUT_3D_SIZE"):
            parts = line.split()
            if len(parts) != 2 or not parts[1].isdigit():
                errors.append(f"{path.name}:{lineno} LUT_3D_SIZE 格式错误")
            else:
                size = int(parts[1])
            continue
        if line.startswith(("DOMAIN_MIN", "DOMAIN_MAX")):
            parts = line.split()
            expect = [0.0, 0.0, 0.0] if line.startswith("DOMAIN_MIN") \
                else [1.0, 1.0, 1.0]
            try:
                got = [float(p) for p in parts[1:4]]
            except (ValueError, IndexError):
                got = []
            if got != expect:
                errors.append(
                    f"{path.name}:{lineno} {parts[0]} 应为 {expect}，实为 {line}")
            continue
        if line.startswith("LUT_1D_SIZE"):
            errors.append(f"{path.name}:{lineno} 不支持 1D LUT 混排")
            continue
        parts = line.split()
        if len(parts) != 3:
            errors.append(f"{path.name}:{lineno} 数据行应为 3 个数值: {line[:40]}")
            continue
        try:
            rgb = tuple(float(p) for p in parts)
        except ValueError:
            errors.append(f"{path.name}:{lineno} 数据行非数值: {line[:40]}")
            continue
        if not all(math.isfinite(v) for v in rgb):
            errors.append(f"{path.name}:{lineno} 数据含 NaN/Inf")
            continue
        if any(v < -RANGE_TOL or v > 1.0 + RANGE_TOL for v in rgb):
            errors.append(f"{path.name}:{lineno} 数值越界 [0,1]: {line[:40]}")
        values.append(rgb)
    if size is None:
        errors.append(f"{path.name} 缺 LUT_3D_SIZE")
    elif len(values) != size ** 3:
        errors.append(f"{path.name} 数据行 {len(values)} != {size}^3={size ** 3}")
    return size, values, errors


def quality_checks(path: Path, size: int, values):
    """灰阶单调/步长（防断层）、邻格跳变（防撕裂/串色）、
    灰阶色偏与高光裁切占比。返回 (errors, warnings)。"""
    errors: list[str] = []
    warnings: list[str] = []
    n = size

    def at(r: int, g: int, b: int):
        return values[(b * n + g) * n + r]

    if n < 33:
        warnings.append(f"{path.name} 网格 {n}^3 < 33^3，渐变插值余量小")

    # 灰阶轴：亮度须单调、步长均匀，否则天空/墙面渐变出色带
    gray = [at(i, i, i) for i in range(n)]
    lum = [0.2126 * r + 0.7152 * g + 0.0722 * b for r, g, b in gray]
    for i in range(n - 1):
        step = lum[i + 1] - lum[i]
        if step < -GRAY_REVERSAL_MAX:
            errors.append(
                f"{path.name} 灰阶亮度倒退 @{i}->{i + 1}: {step:+.4f}")
        elif step > GRAY_STEP_MAX:
            errors.append(
                f"{path.name} 灰阶单步跳变过大 @{i}->{i + 1}: {step:.4f}"
                f"（>{GRAY_STEP_MAX}，渐变易断层）")
        elif step > GRAY_STEP_WARN:
            warnings.append(
                f"{path.name} 灰阶单步偏大 @{i}->{i + 1}: {step:.4f}")
    cast = max(max(v) - min(v) for v in gray)
    if cast > GRAY_CAST_WARN:
        warnings.append(f"{path.name} 灰阶最大色偏 {cast:.3f}（中性灰染色较重）")

    # 相邻格点跳变：烘焙撕裂硬失败，饱和角落串色偏猛仅警告
    max_jump = 0.0
    max_where = None
    for b in range(n):
        for g in range(n):
            for r in range(n):
                v = at(r, g, b)
                for dr, dg, db in ((1, 0, 0), (0, 1, 0), (0, 0, 1)):
                    if r + dr < n and g + dg < n and b + db < n:
                        w = at(r + dr, g + dg, b + db)
                        jump = max(abs(w[i] - v[i]) for i in range(3))
                        if jump > max_jump:
                            max_jump, max_where = jump, (r, g, b)
    if max_jump > NEIGHBOR_JUMP_MAX:
        errors.append(
            f"{path.name} 相邻格点跳变 {max_jump:.3f} @{max_where}"
            f"（>{NEIGHBOR_JUMP_MAX}，烘焙撕裂）")
    elif max_jump > NEIGHBOR_WARN:
        warnings.append(
            f"{path.name} 相邻格点最大跳变 {max_jump:.3f} @{max_where}"
            "（饱和角落串色偏猛）")

    clipped = sum(1 for v in values if any(c >= 0.999 for c in v))
    clip_pct = 100.0 * clipped / len(values) if values else 0.0
    if clip_pct > CLIP_WARN_PCT:
        warnings.append(
            f"{path.name} 高光裁切格点 {clip_pct:.1f}%（>{CLIP_WARN_PCT:.0f}%）")
    return errors, warnings


def main() -> int:
    declared = declared_cubes()
    errors: list[str] = []
    warnings: list[str] = []
    if len(declared) != len(set(declared)):
        errors.append(f"FilmStock cubeName 重复声明: {declared}")
    on_disk = {p.stem: p for p in LUT_DIR.glob("*.cube")}
    for name in declared:
        if name not in on_disk:
            errors.append(f"声明了 {name}.cube 但 FilmCamera/LUTs/ 缺失")
    for name in sorted(set(on_disk) - set(declared)):
        errors.append(f"孤儿 LUT {name}.cube 未被 FilmStock 引用")
    for name in declared:
        if name not in on_disk:
            continue
        size, values, parse_errors = parse_cube(on_disk[name])
        errors.extend(parse_errors)
        if size is not None and len(values) == size ** 3:
            q_errors, q_warnings = quality_checks(on_disk[name], size, values)
            errors.extend(q_errors)
            warnings.extend(q_warnings)
    if warnings:
        print("LUT 质量警告（不阻断构建，调色参考）：")
        for w in warnings:
            print(" !", w)
    if errors:
        print("LUT 校验失败：")
        for e in errors:
            print(" -", e)
        return 1
    print(f"LUT 校验通过：{len(declared)} 款声明与文件一一对应，"
          "格式/越界/灰阶/邻格检查合格")
    return 0


if __name__ == "__main__":
    sys.exit(main())
