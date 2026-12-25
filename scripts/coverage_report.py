#!/usr/bin/env python3
"""EasyBar 测试覆盖率统计脚本（零第三方依赖，基于 swift test + xcrun llvm-cov）。

输出：
1. 各源码 Target 的可执行行数、已覆盖行数、行覆盖率、函数覆盖率
2. PopBarKit 中排除纯 UI 文件后覆盖率最低（且可执行行数 >= 50）的 Top 15 逻辑热点文件
结果同步打印到终端并写入 build.noindex/coverage-summary.md。
"""

from __future__ import annotations

import json
import subprocess
import sys
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCES_PREFIX = str((ROOT / "Sources").resolve()) + "/"
OUTPUT_MD = ROOT / "build.noindex" / "coverage-summary.md"

UI_SUFFIXES = ("View.swift", "Page.swift", "UI.swift", "Settings.swift")


def run_cmd(cmd: list[str], capture: bool = False) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        cmd,
        cwd=ROOT,
        text=True,
        capture_output=capture,
    )


def find_test_binary(bin_path: Path) -> Path | None:
    preferred = bin_path / "PopBarPackageTests.xctest" / "Contents" / "MacOS" / "PopBarPackageTests"
    if preferred.is_file():
        return preferred
    for bundle in sorted(bin_path.glob("*.xctest")):
        macos_dir = bundle / "Contents" / "MacOS"
        if macos_dir.is_dir():
            for cand in sorted(macos_dir.iterdir()):
                if cand.is_file():
                    return cand
    return None


def main() -> int:
    print("→ 正在运行 swift test --enable-code-coverage ...")
    test_res = run_cmd(["swift", "test", "--enable-code-coverage"])
    if test_res.returncode != 0:
        print(f"✗ swift test --enable-code-coverage 失败 (exit={test_res.returncode})", file=sys.stderr)
        return 1

    bin_res = run_cmd(["swift", "build", "--show-bin-path"], capture=True)
    if bin_res.returncode != 0:
        print("✗ 无法获取 swift build --show-bin-path", file=sys.stderr)
        return 1
    bin_path = Path(bin_res.stdout.strip())
    profdata = bin_path / "codecov" / "default.profdata"
    if not profdata.is_file():
        # 兼容部分工具链将 profdata 放在测试构建目录下
        alt = list(bin_path.rglob("default.profdata"))
        if alt:
            profdata = alt[0]
        else:
            print(f"✗ 未找到覆盖率文件：{profdata}", file=sys.stderr)
            return 1

    test_bin = find_test_binary(bin_path)
    if test_bin is None:
        print(f"✗ 未在 {bin_path} 下找到 .xctest 测试二进制", file=sys.stderr)
        return 1

    print(f"→ 使用 llvm-cov 导出摘要（{test_bin.name}）...")
    cov_res = run_cmd(
        ["xcrun", "llvm-cov", "export", "-summary-only", "-instr-profile", str(profdata), str(test_bin)],
        capture=True,
    )
    if cov_res.returncode != 0:
        print(f"✗ xcrun llvm-cov export 失败：\n{cov_res.stderr}", file=sys.stderr)
        return 1

    data = json.loads(cov_res.stdout)
    files = data.get("data", [{}])[0].get("files", [])

    # 按 Target 汇总
    target_stats: dict[str, list[int]] = defaultdict(lambda: [0, 0, 0, 0, 0])
    # [file_count, lines_count, lines_covered, funcs_count, funcs_covered]
    kit_logic_files: list[tuple[float, int, int, str]] = []

    for entry in files:
        filename = entry.get("filename", "")
        if not filename.startswith(SOURCES_PREFIX):
            continue
        rel = filename[len(SOURCES_PREFIX) :]
        parts = Path(rel).parts
        if not parts:
            continue
        target = parts[0]
        summary = entry.get("summary", {})
        lines = summary.get("lines", {})
        funcs = summary.get("functions", {})
        l_count = int(lines.get("count", 0))
        l_cov = int(lines.get("covered", 0))
        f_count = int(funcs.get("count", 0))
        f_cov = int(funcs.get("covered", 0))

        st = target_stats[target]
        st[0] += 1
        st[1] += l_count
        st[2] += l_cov
        st[3] += f_count
        st[4] += f_cov

        if target == "PopBarKit":
            name = Path(rel).name
            if not name.endswith(UI_SUFFIXES) and "/Shots/" not in f"/{rel}" and l_count >= 50:
                pct = (l_cov / l_count * 100.0) if l_count else 0.0
                kit_logic_files.append((pct, l_cov, l_count, f"Sources/{rel}"))

    kit_logic_files.sort(key=lambda item: (item[0], -item[2]))

    out: list[str] = [
        "# EasyBar 测试覆盖率摘要",
        "",
        "## 1. 按 Target 汇总",
        "",
        "| Target | 文件数 | 可执行行数 | 已覆盖行数 | 行覆盖率 | 函数覆盖率 |",
        "|---|---:|---:|---:|---:|---:|",
    ]

    tot = [0, 0, 0, 0, 0]
    for target in sorted(target_stats.keys()):
        fc, lc, lcov, fnc, fncov = target_stats[target]
        lpct = (lcov / lc * 100.0) if lc else 0.0
        fpct = (fncov / fnc * 100.0) if fnc else 0.0
        out.append(f"| `{target}` | {fc} | {lc:,} | {lcov:,} | {lpct:.1f}% | {fpct:.1f}% |")
        for i, v in enumerate((fc, lc, lcov, fnc, fncov)):
            tot[i] += v

    tlpct = (tot[2] / tot[1] * 100.0) if tot[1] else 0.0
    tfpct = (tot[4] / tot[3] * 100.0) if tot[3] else 0.0
    out.extend(
        [
            f"| **合计** | **{tot[0]}** | **{tot[1]:,}** | **{tot[2]:,}** | **{tlpct:.1f}%** | **{tfpct:.1f}%** |",
            "",
            "## 2. PopBarKit 非纯 UI 逻辑文件低覆盖 Top 15（可执行行数 ≥ 50）",
            "",
            "> 已排除 `*View.swift`、`*Page.swift`、`*UI.swift`、`*Settings.swift` 及 `Shots/` 目录。",
            "",
            "| 排名 | 文件路径 | 已覆盖/可执行行 | 行覆盖率 |",
            "|---:|---|---:|---:|",
        ]
    )
    for idx, (pct, lcov, lc, rel_path) in enumerate(kit_logic_files[:15], 1):
        out.append(f"| {idx} | `{rel_path}` | {lcov:,} / {lc:,} | {pct:.1f}% |")
    out.append("")

    text = "\n".join(out)
    OUTPUT_MD.parent.mkdir(parents=True, exist_ok=True)
    OUTPUT_MD.write_text(text, encoding="utf-8")
    print("")
    print(text)
    print(f"已保存报告至：{OUTPUT_MD.relative_to(ROOT)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
