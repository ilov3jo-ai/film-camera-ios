#!/usr/bin/env python3
"""LUT 单一真源校验（CI 护栏）：FilmStock.swift 的 cubeName 清单
与 FilmCamera/LUTs/ 实际 .cube 文件必须一一对应，且格式合法。
用法：python3 tools/check_luts.py（仓库根目录执行）"""
import math
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
STOCK = ROOT / "FilmCamera" / "FilmStock.swift"
LUT_DIR = ROOT / "FilmCamera" / "LUTs"


def declared_cubes() -> list[str]:
    text = STOCK.read_text(encoding="utf-8")
    # 只取内置风格声明（cubeName: "X"），导入 LUT 的 cubeName: name 不计
    return re.findall(r'cubeName:\s*"([^"]+)"', text)


def check_cube(path: Path) -> list[str]:
    errors = []
    size = None
    rows = 0
    for lineno, raw in enumerate(path.read_text(encoding="utf-8", errors="strict").splitlines(), 1):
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
        if line.startswith(("DOMAIN_MIN", "DOMAIN_MAX", "LUT_1D_SIZE")):
            continue
        parts = line.split()
        if len(parts) != 3:
            errors.append(f"{path.name}:{lineno} 数据行应为 3 个数值: {line[:40]}")
            continue
        try:
            values = [float(p) for p in parts]
        except ValueError:
            errors.append(f"{path.name}:{lineno} 数据行非数值: {line[:40]}")
            continue
        if not all(math.isfinite(v) for v in values):
            errors.append(f"{path.name}:{lineno} 数据含 NaN/Inf")
        rows += 1
    if size is None:
        errors.append(f"{path.name} 缺 LUT_3D_SIZE")
    elif rows != size ** 3:
        errors.append(f"{path.name} 数据行 {rows} != {size}^3={size ** 3}")
    return errors


def main() -> int:
    declared = declared_cubes()
    errors: list[str] = []
    if len(declared) != len(set(declared)):
        errors.append(f"FilmStock cubeName 重复声明: {declared}")
    on_disk = {p.stem: p for p in LUT_DIR.glob("*.cube")}
    for name in declared:
        if name not in on_disk:
            errors.append(f"声明了 {name}.cube 但 FilmCamera/LUTs/ 缺失")
    for name in sorted(set(on_disk) - set(declared)):
        errors.append(f"孤儿 LUT {name}.cube 未被 FilmStock 引用")
    for name in declared:
        if name in on_disk:
            errors.extend(check_cube(on_disk[name]))
    if errors:
        print("LUT 校验失败：")
        for e in errors:
            print(" -", e)
        return 1
    print(f"LUT 校验通过：{len(declared)} 款声明与文件一一对应，格式合法")
    return 0


if __name__ == "__main__":
    sys.exit(main())
