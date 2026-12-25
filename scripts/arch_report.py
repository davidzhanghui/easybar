#!/usr/bin/env python3
"""EasyBar 架构体检报告生成器（零第三方依赖）。

功能：
- 解析 Package.swift 输出 Mermaid 分层依赖图
- 统计各源码与测试 Target 的文件数、代码行数
- 解析 Modules.swift / ModuleRegistry.swift 提取 12 个功能模块
- 映射 PopBarKit 各功能域体量与测试文件覆盖关系
- 列出 Top 15 最大源码文件（>1000 行标记为重构候选热点）
- 输出高风险边界出现统计表（Process / URLSession / @unchecked Sendable / fatalError / FileManager / UserDefaults / Unsafe）

用法：
  python3 scripts/arch_report.py
  python3 scripts/arch_report.py --write docs/architecture-snapshot.md
"""

from __future__ import annotations

import argparse
import plistlib
import re
import subprocess
import sys
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCES = ROOT / "Sources"
TESTS = ROOT / "tests"
PACKAGE_SWIFT = ROOT / "Package.swift"
INFO_PLIST = ROOT / "Info.plist"
MODULES_SWIFT = SOURCES / "PopBarKit" / "App" / "Modules.swift"
REGISTRY_SWIFT = SOURCES / "PopBarKit" / "App" / "ModuleRegistry.swift"

CODE_EXTS = {".swift", ".c", ".h"}

# PopBarKit 功能域归类规则（前缀或路径关键字）
DOMAIN_RULES: list[tuple[str, list[str]]] = [
    ("Agent 管理", ["AgentManager"]),
    ("Skill 管理 (Skills)", ["Skill"]),
    ("MacCheck 硬件验机", ["MacCheck/"]),
    ("截屏 (Snap)", ["Snap"]),
    ("录屏 (Record)", ["Record"]),
    ("打印 (Print)", ["Print"]),
    ("电视 (TV)", ["TV"]),
    ("系统监控 (Monitor)", ["SystemMonitor"]),
    ("VPS 监控", ["VPSMonitor"]),
    ("启动项 (Startup)", ["Startup"]),
    ("系统维护 (Maintenance)", ["Maintenance"]),
    ("今日待办与提醒 (Todo)", ["Todo", "Pomodoro", "Reminders"]),
    ("剪贴板 (Clipboard)", ["Clipboard", "Pasteboard"]),
    ("划词与翻译 (Translate/Selection)", ["Translation", "Translate", "Selection", "Sensitive", "LLMClient", "ResultCard"]),
    ("浮动条与热键 (Bar/App)", ["App/", "Bar/", "FloatingBar", "Hotkey", "Keyboard", "BarAction", "BarTooltip", "BuiltinActions", "Actions", "Extensions", "DevTools", "QRCode", "ColorBridge"]),
    ("Deck 壳层与设置", ["Deck/"]),
    ("备份与配置", ["Backup", "Config", "PopBarConfig", "PopBarMain", "AppDelegate", "AppActivation", "UsageStats", "Update"]),
    ("其他辅助", []),
]

KNOWN_PERMISSIONS = {
    "accessibility",
    "inputMonitoring",
    "screenRecording",
    "reminders",
    "calendar",
    "localNetwork",
    "microphone",
    "camera",
}

DOMAIN_TEST_HINTS: dict[str, list[str]] = {
    "Agent 管理": ["AgentManagerTests.swift"],
    "Skill 管理 (Skills)": ["SkillManagerCoreTests.swift", "SkillManagerKitTests.swift"],
    "MacCheck 硬件验机": ["MacCheckTests.swift"],
    "截屏 (Snap)": ["SnapAnnotationEditingTests.swift", "ScreenshotRecordingHardeningTests.swift"],
    "录屏 (Record)": ["ScreenshotRecordingHardeningTests.swift"],
    "打印 (Print)": ["Legacy_print.swift"],
    "电视 (TV)": ["Legacy_tv.swift"],
    "系统监控 (Monitor)": ["SystemMonitorTests.swift"],
    "VPS 监控": ["VPSMonitorTests.swift"],
    "启动项 (Startup)": ["StartupItemsTests.swift"],
    "系统维护 (Maintenance)": ["MaintenanceTests.swift"],
    "今日待办与提醒 (Todo)": ["TodoTests.swift", "RecordEntryTests.swift"],
    "剪贴板 (Clipboard)": ["ClipboardScopeTests.swift"],
    "划词与翻译 (Translate/Selection)": ["TranslateLanguageTests.swift", "LegacyMain.swift"],
    "浮动条与热键 (Bar/App)": ["LegacyMain.swift", "LegacyChecksTests.swift"],
    "Deck 壳层与设置": ["DeckNavigationTests.swift"],
    "备份与配置": ["AppBackupManagerTests.swift", "BackupCoreTests.swift", "ConfigAndHotkeyTests.swift", "UpdateCoreTests.swift", "Legacy_export.swift"],
    "其他辅助": [],
}

RISK_PATTERNS: list[tuple[str, re.Pattern[str], str]] = [
    ("Process(", re.compile(r"\bProcess\s*\("), "子进程执行（仅应出现在 Shell.swift）"),
    ("URLSession", re.compile(r"\bURLSession\b"), "网络请求入口"),
    ("@unchecked Sendable", re.compile(r"@unchecked\s+Sendable"), "手工并发安全断言"),
    ("fatalError(", re.compile(r"\bfatalError\s*\("), "强制崩溃点"),
    ("FileManager", re.compile(r"\bFileManager\b"), "文件系统读写"),
    ("UserDefaults", re.compile(r"\bUserDefaults\b"), "本地偏好存储"),
    ("Unsafe*", re.compile(r"\bUnsafe(?:Mutable|Raw|Buffer)*Pointer\b|\bwithUnsafe"), "不安全指针操作"),
]


def count_lines(path: Path) -> int:
    try:
        with path.open("r", encoding="utf-8", errors="ignore") as f:
            return sum(1 for _ in f)
    except OSError:
        return 0


def read_version() -> str:
    if INFO_PLIST.exists():
        try:
            with INFO_PLIST.open("rb") as f:
                data = plistlib.load(f)
                return str(data.get("CFBundleShortVersionString", "unknown"))
        except Exception:
            pass
    return "unknown"


def read_git_sha() -> str:
    try:
        out = subprocess.check_output(
            ["git", "rev-parse", "--short", "HEAD"], cwd=ROOT, text=True, stderr=subprocess.DEVNULL
        ).strip()
        return out or "unknown"
    except Exception:
        return "unknown"


def parse_package_targets() -> list[tuple[str, str, list[str]]]:
    """返回 (target_name, target_kind, dependencies)。"""
    text = PACKAGE_SWIFT.read_text(encoding="utf-8", errors="ignore")
    targets: list[tuple[str, str, list[str]]] = []
    # 匹配 .target( / .executableTarget( / .testTarget(
    pattern = re.compile(
        r"\.(target|executableTarget|testTarget)\s*\((.*?)\n\s*\)",
        re.DOTALL,
    )
    # 简化的逐行扫描，兼容单行与多行定义
    for m in re.finditer(r"\.(target|executableTarget|testTarget)\s*\(", text):
        kind = m.group(1)
        start = m.end()
        depth = 1
        i = start
        while i < len(text) and depth > 0:
            if text[i] == "(":
                depth += 1
            elif text[i] == ")":
                depth -= 1
            i += 1
        body = text[start : i - 1]
        name_m = re.search(r'name\s*:\s*"([^"]+)"', body)
        if not name_m:
            continue
        name = name_m.group(1)
        deps: list[str] = []
        deps_m = re.search(r"dependencies\s*:\s*\[([^\]]*)\]", body)
        if deps_m:
            deps = re.findall(r'"([^"]+)"', deps_m.group(1))
        targets.append((name, kind, deps))
    return targets


def parse_modules() -> list[dict[str, str]]:
    """解析 Modules.swift 与 ModuleRegistry.swift 提取模块清单。"""
    order: list[str] = []
    if REGISTRY_SWIFT.exists():
        reg_text = REGISTRY_SWIFT.read_text(encoding="utf-8", errors="ignore")
        order = re.findall(r"(\w+Module)\s*\(\s*\)", reg_text)

    if not MODULES_SWIFT.exists():
        return []
    text = MODULES_SWIFT.read_text(encoding="utf-8", errors="ignore")
    info: dict[str, dict[str, str]] = {}
    blocks = re.split(r"(?=final class \w+Module\s*:\s*PopBarModule)", text)
    for block in blocks:
        cls_m = re.match(r"final class (\w+Module)\s*:\s*PopBarModule", block)
        if not cls_m:
            continue
        cls = cls_m.group(1)
        id_m = re.search(r'let\s+id\s*=\s*"([^"]+)"', block)
        grp_m = re.search(r"let\s+group\s*=\s*DeckGroup\.(\w+)", block)
        title_m = re.search(r'L10n\.t\("([^"]+)"', block)
        perms_m = re.search(r"var\s+permissions\s*:\s*\[PermissionKind\]\s*\{([^}]+)\}", block)
        if perms_m:
            found = [p for p in re.findall(r"\.([a-zA-Z]+)", perms_m.group(1)) if p in KNOWN_PERMISSIONS]
            perms = ", ".join(sorted(set(found))) if found else "无"
        else:
            perms = "无"
        info[cls] = {
            "class": cls,
            "id": id_m.group(1) if id_m else cls,
            "group": grp_m.group(1) if grp_m else "unknown",
            "title": title_m.group(1) if title_m else "",
            "permissions": perms or "无",
        }
    ordered = [info[c] for c in order if c in info]
    for cls, item in info.items():
        if cls not in order:
            ordered.append(item)
    return ordered


def classify_domain(rel_to_kit: str) -> str:
    for domain, keys in DOMAIN_RULES:
        if not keys:
            continue
        for k in keys:
            if k.endswith("/"):
                if rel_to_kit.startswith(k):
                    return domain
            elif Path(rel_to_kit).name.startswith(k) or k in rel_to_kit:
                return domain
    return "其他辅助"


def build_report() -> str:
    version = read_version()
    sha = read_git_sha()
    targets = parse_package_targets()

    lines_out: list[str] = [
        "# EasyBar 架构体检快照",
        "",
        f"> 本文件由 `python3 scripts/arch_report.py --write docs/architecture-snapshot.md` 自动生成（禁止手工修改）。  ",
        f"> 版本：`v{version}` · 基线提交：`{sha}`",
        "",
        "## 1. SwiftPM 分层依赖图",
        "",
        "```mermaid",
        "flowchart TD",
    ]

    prod_targets = [t for t in targets if t[1] != "testTarget"]
    for name, kind, deps in prod_targets:
        suffix = " (可执行)" if kind == "executableTarget" else ""
        lines_out.append(f'    {name}["{name}{suffix}"]')
    for name, _, deps in prod_targets:
        for dep in deps:
            lines_out.append(f"    {name} --> {dep}")
    lines_out.extend(["```", ""])

    # Target 体量统计
    lines_out.extend(
        [
            "## 2. Target 体量统计",
            "",
            "| Target | 类型 | 文件数 | 代码行数 |",
            "|---|---|---:|---:|",
        ]
    )
    total_src_files = 0
    total_src_lines = 0
    total_test_files = 0
    total_test_lines = 0
    for name, kind, _ in targets:
        base = TESTS / name if kind == "testTarget" else SOURCES / name
        files = [p for p in base.rglob("*") if p.is_file() and p.suffix in CODE_EXTS] if base.exists() else []
        loc = sum(count_lines(p) for p in files)
        kind_label = {"target": "库", "executableTarget": "可执行", "testTarget": "测试"}.get(kind, kind)
        lines_out.append(f"| `{name}` | {kind_label} | {len(files)} | {loc:,} |")
        if kind == "testTarget":
            total_test_files += len(files)
            total_test_lines += loc
        else:
            total_src_files += len(files)
            total_src_lines += loc

    ratio = (total_test_lines / total_src_lines * 100) if total_src_lines else 0.0
    lines_out.extend(
        [
            f"| **源码合计** | - | **{total_src_files}** | **{total_src_lines:,}** |",
            f"| **测试合计** | - | **{total_test_files}** | **{total_test_lines:,}**（测试/源码 ≈ {ratio:.1f}%） |",
            "",
        ]
    )

    # 注册模块列表
    modules = parse_modules()
    group_zh = {"work": "工作", "media": "媒体", "system": "系统", "devices": "设备"}
    lines_out.extend(
        [
            "## 3. Deck 注册模块清单（来自 ModuleRegistry / Modules.swift）",
            "",
            "| 分组 | 模块 ID | 名称 | 类名 | 声明权限 |",
            "|---|---|---|---|---|",
        ]
    )
    for m in modules:
        lines_out.append(
            f"| {group_zh.get(m['group'], m['group'])} | `{m['id']}` | {m['title']} | `{m['class']}` | `{m['permissions']}` |"
        )
    lines_out.append("")

    # PopBarKit 功能域与测试映射
    kit_dir = SOURCES / "PopBarKit"
    domain_stats: dict[str, list[int]] = defaultdict(lambda: [0, 0])  # files, loc
    other_files: list[tuple[int, str]] = []
    if kit_dir.exists():
        for p in kit_dir.rglob("*.swift"):
            rel_kit = str(p.relative_to(kit_dir))
            dom = classify_domain(rel_kit)
            loc = count_lines(p)
            domain_stats[dom][0] += 1
            domain_stats[dom][1] += loc
            if dom == "其他辅助":
                other_files.append((loc, f"Sources/PopBarKit/{rel_kit}"))

    lines_out.extend(
        [
            "## 4. PopBarKit 功能域体量与测试映射",
            "",
            "| 功能域 | 源码文件 | 源码行数 | 对应测试文件 | 测试行数 | 观察 |",
            "|---|---:|---:|---|---:|---|",
        ]
    )
    for dom, (fcount, loc) in sorted(domain_stats.items(), key=lambda kv: kv[1][1], reverse=True):
        hint_files = DOMAIN_TEST_HINTS.get(dom, [])
        existing_tests: list[str] = []
        test_loc = 0
        for hf in hint_files:
            matches = list(TESTS.rglob(hf))
            for mp in matches:
                existing_tests.append(f"`{mp.name}`")
                test_loc += count_lines(mp)
        note = "✅ 有测试" if test_loc > 0 else "⚠️ 缺独立测试"
        if loc >= 2000 and test_loc == 0:
            note = "🔴 大体量无独立测试"
        elif loc >= 3000 and test_loc < loc * 0.08:
            note = "🟡 测试占比偏低"
        lines_out.append(
            f"| {dom} | {fcount} | {loc:,} | {', '.join(existing_tests) if existing_tests else '—'} | {test_loc:,} | {note} |"
        )
    if domain_stats["其他辅助"][1] > 1500 and other_files:
        other_files.sort(reverse=True)
        top_other = ", ".join(f"`{p}`（{n:,} 行）" for n, p in other_files[:3])
        lines_out.extend(
            [
                "",
                f"> 提示：「其他辅助」超过 1,500 行，建议在 `scripts/arch_report.py` 的 `DOMAIN_RULES` 补充归类。最大文件：{top_other}。",
            ]
        )
    lines_out.append("")

    # Top 15 最大源码文件
    all_src_files: list[tuple[int, str]] = []
    for p in SOURCES.rglob("*"):
        if p.is_file() and p.suffix in CODE_EXTS:
            all_src_files.append((count_lines(p), str(p.relative_to(ROOT))))
    all_src_files.sort(reverse=True)
    lines_out.extend(
        [
            "## 5. Top 15 最大源码文件（>1,000 行标记为重构候选热点）",
            "",
            "| 排名 | 文件路径 | 行数 | 状态 |",
            "|---:|---|---:|---|",
        ]
    )
    for idx, (loc, rel_path) in enumerate(all_src_files[:15], 1):
        status = "🔥 重构候选热点" if loc > 1000 else "可接受"
        lines_out.append(f"| {idx} | `{rel_path}` | {loc:,} | {status} |")
    lines_out.append("")

    # 高风险边界统计
    lines_out.extend(
        [
            "## 6. 高风险边界统计（Sources/）",
            "",
            "| 关键字/模式 | 命中次数 | 涉及文件数 | 风险说明 |",
            "|---|---:|---:|---|",
        ]
    )
    source_texts: list[tuple[str, str]] = []
    for p in sorted(SOURCES.rglob("*")):
        if p.is_file() and p.suffix in CODE_EXTS:
            source_texts.append((str(p.relative_to(ROOT)), p.read_text(encoding="utf-8", errors="ignore")))

    for label, pattern, desc in RISK_PATTERNS:
        total_hits = 0
        hit_files = 0
        for _, content in source_texts:
            hits = len(pattern.findall(content))
            if hits:
                total_hits += hits
                hit_files += 1
        lines_out.append(f"| `{label}` | {total_hits} | {hit_files} | {desc} |")
    lines_out.append("")

    return "\n".join(lines_out)


def main() -> int:
    parser = argparse.ArgumentParser(description="生成 EasyBar 架构体检报告")
    parser.add_argument("--write", metavar="PATH", help="将报告写入指定文件")
    args = parser.parse_args()

    report = build_report()
    if args.write:
        target = Path(args.write)
        if not target.is_absolute():
            target = ROOT / target
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(report, encoding="utf-8")
        print(f"已写入架构体检报告：{target.relative_to(ROOT) if target.is_relative_to(ROOT) else target}")
    else:
        print(report)
    return 0


if __name__ == "__main__":
    sys.exit(main())
