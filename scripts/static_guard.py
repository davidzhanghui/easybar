#!/usr/bin/env python3
"""EasyBar 架构与安全静态守卫（零第三方依赖）。

用法：
  python3 scripts/static_guard.py            # 等同 --all（全仓检查）
  python3 scripts/static_guard.py --all      # 全仓检查
  python3 scripts/static_guard.py --staged   # 架构守卫照常全跑；冲突/卫生/语法聚焦暂存区 + Info.plist
  python3 scripts/static_guard.py --files p1 p2 ...   # 对显式文件执行通用规则（兼容仓库外路径）

检查项：
1. SwiftPM 分层依赖守卫（类似 Java ArchUnit）：
   - PopBarCore: 只允许 Foundation / CryptoKit / Darwin / OSLog / Security / UniformTypeIdentifiers / CommonCrypto
   - PopBarDesign: 禁止 PopBarKit / PopBarPlatform / CMetrics / Carbon
   - PopBarPlatform: 禁止 SwiftUI / PopBarKit / PopBarDesign / CMetrics
   - PopBarApp: 禁止 CMetrics / PopBarPlatform / PopBarDesign
2. 禁止生产代码强制崩溃 `try!`（同行或上一行含 `easybar:allow-force-try` 可豁免）
3. 禁止硬编码本机用户目录 `/Users/<name>/`（同行或上一行含 `easybar:allow-user-path` 可豁免）
4. 高置信度密钥 / 私钥泄露扫描（Sources / scripts / .github / tests）
5. 验收场景编号唯一性（docs/verification-scenarios.md 中 S-XX）
6. Git 合并冲突标记（<<<<<<< / ======= / >>>>>>>）
7. 仓库卫生与大文件上限（禁提交路径/后缀与体积阈值）
8. 脚本与配置语法（.plist / .py / .sh / hooks / .json）
"""

from __future__ import annotations

import argparse
import ast
import json
import plistlib
import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCES = ROOT / "Sources"

FORBIDDEN_PARTS = {".DS_Store", ".commandcode", ".build", "build.noindex", ".wrangler", ".dev.vars", "node_modules"}
FORBIDDEN_SUFFIXES = {".dmg", ".p12", ".mobileprovision"}
STRICT_SIZE_DIRS = {"Sources", "tests", "scripts", "Resources"}
MAX_STRICT_BYTES = 2 * 1024 * 1024
MAX_OTHER_BYTES = 25 * 1024 * 1024
TEXT_SUFFIXES = {
    ".swift", ".c", ".h", ".m", ".mm", ".py", ".sh", ".yml", ".yaml",
    ".json", ".toml", ".md", ".txt", ".plist", ".html", ".css", ".js",
    ".xml", ".svg",
}

# 规则 1：分层依赖规则
CORE_ALLOWED_IMPORTS = {
    "Foundation",
    "CryptoKit",
    "Darwin",
    "OSLog",
    "Security",
    "UniformTypeIdentifiers",
    "CommonCrypto",
}

TARGET_FORBIDDEN_IMPORTS: dict[str, set[str]] = {
    "PopBarCore": {
        "AppKit",
        "Cocoa",
        "SwiftUI",
        "Carbon",
        "ApplicationServices",
        "PopBarKit",
        "PopBarPlatform",
        "PopBarDesign",
        "CMetrics",
    },
    "PopBarDesign": {"PopBarKit", "PopBarPlatform", "CMetrics", "Carbon"},
    "PopBarPlatform": {"SwiftUI", "PopBarKit", "PopBarDesign", "CMetrics"},
    "PopBarApp": {"CMetrics", "PopBarPlatform", "PopBarDesign"},
}

IMPORT_RE = re.compile(
    r"^\s*(?:@testable\s+|@_exported\s+)?import\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?([A-Za-z_][A-Za-z0-9_]*)"
)

# 规则 2：try!
FORCE_TRY_RE = re.compile(r"\btry!")

# 规则 3：硬编码 /Users/<name>/
USER_PATH_RE = re.compile(r"/Users/[A-Za-z0-9._-]+/")

# 规则 4：高置信度密钥 / 私钥模式
SECRET_PATTERNS: list[tuple[str, re.Pattern[str]]] = [
    ("OpenAI 风格密钥", re.compile(r"sk-[A-Za-z0-9_-]{20,}")),
    ("Anthropic 风格密钥", re.compile(r"sk-ant-[A-Za-z0-9_-]{20,}")),
    ("GitHub Classic Token", re.compile(r"ghp_[A-Za-z0-9]{20,}")),
    ("GitHub Fine-grained Token", re.compile(r"github_pat_[A-Za-z0-9_]{20,}")),
    ("AWS Access Key", re.compile(r"AKIA[0-9A-Z]{16}")),
    ("私钥 PEM 头", re.compile(r"-----BEGIN (?:RSA |EC |OPENSSH |DSA |)PRIVATE KEY-----")),
]

# tests/ 目录中允许用于验证脱敏/安全检测逻辑的明显合成占位特征
TEST_PLACEHOLDER_MARKERS = (
    "xxxx",
    "XXXX",
    "123456",
    "abcdef",
    "ABCDEF",
    "000000",
    "example",
    "EXAMPLE",
    "test",
    "TEST",
    "dummy",
    "DUMMY",
    "fake",
    "FAKE",
    "placeholder",
)


def strip_comments(text: str) -> list[str]:
    """保留行号的前提下移除块注释与行注释，并尽量保留字符串字面量语义。"""
    lines = text.splitlines()
    result: list[str] = []
    in_block = False
    for line in lines:
        out: list[str] = []
        i = 0
        n = len(line)
        in_str = False
        while i < n:
            ch = line[i]
            nxt = line[i + 1] if i + 1 < n else ""
            if in_block:
                if ch == "*" and nxt == "/":
                    in_block = False
                    i += 2
                    continue
                i += 1
                continue
            if in_str:
                out.append(ch)
                if ch == "\\" and i + 1 < n:
                    out.append(nxt)
                    i += 2
                    continue
                if ch == '"':
                    in_str = False
                i += 1
                continue
            if ch == "/" and nxt == "*":
                in_block = True
                i += 2
                continue
            if ch == "/" and nxt == "/":
                break
            if ch == '"':
                in_str = True
                out.append(ch)
                i += 1
                continue
            out.append(ch)
            i += 1
        result.append("".join(out))
    return result


def has_exemption(raw_lines: list[str], idx: int, token: str) -> bool:
    if token in raw_lines[idx]:
        return True
    if idx > 0 and token in raw_lines[idx - 1]:
        return True
    return False


def rel(path: Path) -> str:
    try:
        return str(path.relative_to(ROOT))
    except ValueError:
        return str(path)


def check_layer_imports() -> list[str]:
    errors: list[str] = []
    for target in ("PopBarCore", "PopBarDesign", "PopBarPlatform", "PopBarApp"):
        target_dir = SOURCES / target
        if not target_dir.is_dir():
            continue
        forbidden = TARGET_FORBIDDEN_IMPORTS[target]
        for path in sorted(target_dir.rglob("*.swift")):
            raw = path.read_text(encoding="utf-8", errors="ignore")
            code_lines = strip_comments(raw)
            for idx, line in enumerate(code_lines):
                m = IMPORT_RE.match(line)
                if not m:
                    continue
                mod = m.group(1)
                if mod in forbidden:
                    errors.append(
                        f"{rel(path)}:{idx + 1} [分层违规] {target} 禁止 import {mod}（请保持分层单向依赖）"
                    )
                elif target == "PopBarCore" and mod not in CORE_ALLOWED_IMPORTS:
                    errors.append(
                        f"{rel(path)}:{idx + 1} [分层违规] PopBarCore 仅允许纯基础框架，不允许 import {mod}（允许清单：{', '.join(sorted(CORE_ALLOWED_IMPORTS))}）"
                    )
    return errors


def check_force_try() -> list[str]:
    errors: list[str] = []
    for path in sorted(SOURCES.rglob("*.swift")):
        raw = path.read_text(encoding="utf-8", errors="ignore")
        raw_lines = raw.splitlines()
        code_lines = strip_comments(raw)
        for idx, line in enumerate(code_lines):
            # 粗略跳过引号内部出现的 "try!" 说明文字
            scrubbed = re.sub(r'"(?:\\.|[^"\\])*"', '""', line)
            if FORCE_TRY_RE.search(scrubbed):
                if has_exemption(raw_lines, idx, "easybar:allow-force-try"):
                    continue
                errors.append(
                    f"{rel(path)}:{idx + 1} [禁止 try!] 发现强制解包 try!，请改用 do/catch 或 try?（确需豁免请加 // easybar:allow-force-try）"
                )
    return errors


def check_user_paths() -> list[str]:
    errors: list[str] = []
    for ext in ("*.swift", "*.c"):
        for path in sorted(SOURCES.rglob(ext)):
            raw = path.read_text(encoding="utf-8", errors="ignore")
            raw_lines = raw.splitlines()
            code_lines = strip_comments(raw)
            for idx, line in enumerate(code_lines):
                m = USER_PATH_RE.search(line)
                if m:
                    if has_exemption(raw_lines, idx, "easybar:allow-user-path"):
                        continue
                    errors.append(
                        f"{rel(path)}:{idx + 1} [硬编码路径] 发现本机用户路径 {m.group(0)}，请改用 FileManager / NSHomeDirectory()"
                    )
    return errors


def is_obvious_test_fixture(path: Path, line: str, matched: str) -> bool:
    parts = path.parts
    if "tests" not in parts:
        return False
    # 明确包含占位符特征的测试夹具
    if any(marker in matched for marker in TEST_PLACEHOLDER_MARKERS):
        return True
    # 敏感检测/脱敏测试文件里匹配“私钥头”字面量通常是正则单测样例
    if "Sensitive" in path.name or "Guard" in path.name or "Legacy" in path.name or "VPS" in path.name:
        if "PRIVATE KEY-----" in matched and len(line) < 200:
            return True
    return False


def check_secrets() -> list[str]:
    errors: list[str] = []
    scan_roots = [ROOT / "Sources", ROOT / "scripts", ROOT / ".github", ROOT / "tests"]
    self_path = Path(__file__).resolve()
    allowed_suffixes = {".swift", ".c", ".h", ".py", ".sh", ".yml", ".yaml", ".json", ".toml", ".md"}
    for base in scan_roots:
        if not base.exists():
            continue
        for path in sorted(base.rglob("*")):
            if not path.is_file() or path.resolve() == self_path:
                continue
            if path.suffix not in allowed_suffixes:
                continue
            try:
                raw_lines = path.read_text(encoding="utf-8", errors="ignore").splitlines()
            except OSError:
                continue
            for idx, line in enumerate(raw_lines):
                if "easybar:allow-secret" in line or (idx > 0 and "easybar:allow-secret" in raw_lines[idx - 1]):
                    continue
                for label, pattern in SECRET_PATTERNS:
                    for m in pattern.finditer(line):
                        matched = m.group(0)
                        if is_obvious_test_fixture(path, line, matched):
                            continue
                        errors.append(
                            f"{rel(path)}:{idx + 1} [疑似密钥泄露] 命中 {label}（{matched[:12]}…），请移至环境变量或钥匙串"
                        )
    return errors


def check_verification_scenario_ids() -> list[str]:
    """规则 5：检查 docs/verification-scenarios.md 中 S-XX 验收场景编号是否唯一。"""
    doc = ROOT / "docs" / "verification-scenarios.md"
    if not doc.is_file():
        return []
    pattern = re.compile(r"^\s*-\s+\*\*(S-\d+)\b")
    seen: dict[str, int] = {}
    errors: list[str] = []
    for idx, line in enumerate(doc.read_text(encoding="utf-8", errors="ignore").splitlines(), 1):
        m = pattern.match(line)
        if not m:
            continue
        sid = m.group(1)
        if sid in seen:
            errors.append(
                f"docs/verification-scenarios.md:{idx} [场景编号重复] {sid} 与第 {seen[sid]} 行重复，请重新顺延编号"
            )
        else:
            seen[sid] = idx
    return errors


def git_lines(*args: str) -> list[str]:
    proc = subprocess.run(
        ["git", "-C", str(ROOT), *args],
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode != 0:
        raise RuntimeError(f"git {' '.join(args)} 失败: {proc.stderr.strip()}")
    return [line.strip() for line in proc.stdout.splitlines() if line.strip()]


def collect_target_files(mode: str) -> list[Path]:
    if mode == "staged":
        rels = git_lines("diff", "--cached", "--name-only", "--diff-filter=ACMR")
        files = [ROOT / r for r in rels if (ROOT / r).is_file()]
        info_plist = ROOT / "Info.plist"
        if info_plist.is_file() and info_plist not in files:
            files.append(info_plist)
        return sorted(files)

    tracked = git_lines("ls-files")
    untracked = git_lines("ls-files", "--others", "--exclude-standard")
    seen: set[str] = set()
    files: list[Path] = []
    for r in [*tracked, *untracked]:
        if r in seen:
            continue
        seen.add(r)
        p = ROOT / r
        if p.is_file():
            files.append(p)
    return sorted(files)


def is_in_repo(path: Path) -> bool:
    try:
        path.resolve().relative_to(ROOT)
        return True
    except ValueError:
        return False


def is_probably_binary(data: bytes) -> bool:
    return b"\x00" in data[:8192]


def check_conflict_markers(files: list[Path]) -> list[str]:
    """规则 6：检查 Git 合并冲突标记。"""
    errors: list[str] = []
    self_path = Path(__file__).resolve()
    for path in files:
        if path.resolve() == self_path or not path.is_file():
            continue
        if path.suffix.lower() not in TEXT_SUFFIXES and "scripts/hooks/" not in path.as_posix():
            continue
        try:
            raw = path.read_bytes()
        except OSError:
            continue
        if is_probably_binary(raw):
            continue
        for idx, line in enumerate(raw.decode("utf-8", errors="ignore").splitlines(), 1):
            if line.startswith("<<<<<<< ") or line.startswith(">>>>>>> ") or line == "=======":
                errors.append(f"{rel(path)}:{idx} [冲突标记] 残留 Git 合并冲突标记：{line[:24]}")
                break
    return errors


def check_hygiene_and_size(files: list[Path]) -> list[str]:
    """规则 7：检查禁提交路径/后缀与文件体积上限。"""
    errors: list[str] = []
    for path in files:
        in_repo = is_in_repo(path)
        label = rel(path)
        parts = Path(label).parts if in_repo else (path.name,)

        bad_parts = [p for p in parts if p in FORBIDDEN_PARTS]
        if in_repo and parts and parts[0] == "build":
            bad_parts.append("build/")
        if bad_parts:
            errors.append(f"{label} [禁止路径] 命中禁提交路径 {', '.join(sorted(set(bad_parts)))}")

        if path.suffix.lower() in FORBIDDEN_SUFFIXES:
            errors.append(f"{label} [禁止后缀] 禁止提交 {path.suffix.lower()} 产物或敏感证书文件")

        if not path.is_file():
            continue
        try:
            size = path.stat().st_size
        except OSError as exc:
            errors.append(f"{label} [读取失败] {exc}")
            continue
        limit = (
            MAX_STRICT_BYTES
            if (in_repo and parts and parts[0] in STRICT_SIZE_DIRS)
            else MAX_OTHER_BYTES
        )
        if size > limit:
            errors.append(
                f"{label} [文件过大] {size / (1024 * 1024):.2f} MB 超过阈值 {limit // (1024 * 1024)} MB"
            )
    return errors


def check_config_and_script_syntax(files: list[Path]) -> list[str]:
    """规则 8：检查 .plist / .py / .sh / hooks / .json 语法。"""
    errors: list[str] = []
    has_plutil = shutil.which("plutil") is not None
    for path in files:
        if not path.is_file():
            continue
        label = rel(path)
        suffix = path.suffix.lower()
        is_hook = "hooks" in path.parts and path.name in {"pre-commit", "pre-push"}

        if suffix == ".plist":
            if has_plutil:
                proc = subprocess.run(
                    ["plutil", "-lint", str(path)],
                    capture_output=True,
                    text=True,
                    check=False,
                )
                if proc.returncode != 0:
                    msg = (proc.stderr or proc.stdout).strip().replace("\n", " | ")
                    errors.append(f"{label} [Plist语法] {msg or 'plutil -lint 失败'}")
            else:
                try:
                    with path.open("rb") as fh:
                        plistlib.load(fh)
                except Exception as exc:
                    errors.append(f"{label} [Plist语法] {exc}")
        elif suffix == ".py":
            try:
                ast.parse(path.read_text(encoding="utf-8", errors="ignore"), filename=label)
            except SyntaxError as exc:
                errors.append(f"{label}:{exc.lineno} [Python语法] {exc.msg}")
        elif suffix == ".sh" or is_hook:
            proc = subprocess.run(
                ["bash", "-n", str(path)],
                capture_output=True,
                text=True,
                check=False,
            )
            if proc.returncode != 0:
                msg = (proc.stderr or proc.stdout).strip().splitlines()[:2]
                errors.append(f"{label} [Shell语法] {' | '.join(m.strip() for m in msg if m.strip())}")
        elif suffix == ".json":
            try:
                json.loads(path.read_text(encoding="utf-8", errors="ignore"))
            except json.JSONDecodeError as exc:
                errors.append(f"{label}:{exc.lineno}:{exc.colno} [JSON语法] {exc.msg}")
    return errors


def check_explicit_files(files: list[Path]) -> list[str]:
    """--files 模式：对显式文件列表执行通用规则（兼容仓库外负例测试）。"""
    errors: list[str] = []
    errors.extend(check_conflict_markers(files))
    errors.extend(check_hygiene_and_size(files))
    errors.extend(check_config_and_script_syntax(files))

    for path in files:
        if not path.is_file():
            continue
        label = rel(path)
        suffix = path.suffix.lower()
        try:
            raw = path.read_text(encoding="utf-8", errors="ignore")
        except OSError:
            continue
        raw_lines = raw.splitlines()
        code_lines = strip_comments(raw) if suffix in {".swift", ".c", ".h"} else raw_lines

        if suffix == ".swift":
            for idx, line in enumerate(code_lines):
                scrubbed = re.sub(r'"(?:\\.|[^"\\])*"', '""', line)
                if FORCE_TRY_RE.search(scrubbed) and not has_exemption(raw_lines, idx, "easybar:allow-force-try"):
                    errors.append(f"{label}:{idx + 1} [禁止 try!] 发现强制解包 try!")

        if suffix in {".swift", ".c"}:
            for idx, line in enumerate(code_lines):
                m = USER_PATH_RE.search(line)
                if m and not has_exemption(raw_lines, idx, "easybar:allow-user-path"):
                    errors.append(f"{label}:{idx + 1} [硬编码路径] 发现本机用户路径 {m.group(0)}")

        if suffix in TEXT_SUFFIXES or ("hooks" in path.parts and path.name in {"pre-commit", "pre-push"}):
            for idx, line in enumerate(raw_lines):
                if "easybar:allow-secret" in line or (idx > 0 and "easybar:allow-secret" in raw_lines[idx - 1]):
                    continue
                for s_label, pattern in SECRET_PATTERNS:
                    for m in pattern.finditer(line):
                        matched = m.group(0)
                        if is_obvious_test_fixture(path, line, matched):
                            continue
                        errors.append(
                            f"{label}:{idx + 1} [疑似密钥泄露] 命中 {s_label}（{matched[:12]}…）"
                        )
    return errors


def report_large_files() -> None:
    """非阻断软提醒：提示当前超过 1,000 行的源码热点文件。"""
    hot: list[tuple[int, str]] = []
    for ext in ("*.swift", "*.c"):
        for path in SOURCES.rglob(ext):
            try:
                loc = sum(1 for _ in path.open("r", encoding="utf-8", errors="ignore"))
            except OSError:
                continue
            if loc > 1000:
                hot.append((loc, rel(path)))
    hot.sort(reverse=True)
    if hot:
        top3 = ", ".join(f"{Path(p).name}({n})" for n, p in hot[:3])
        print(f"\n[大文件热点提醒（非阻断）]")
        print(f"  ℹ 当前有 {len(hot)} 个超过 1,000 行的源码文件（Top 3：{top3}），新增逻辑建议优先拆分或下沉 PopBarCore")


def main() -> int:
    parser = argparse.ArgumentParser(description="EasyBar 架构与安全静态守卫")
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--all", action="store_true", help="全仓检查（默认）")
    group.add_argument("--staged", action="store_true", help="架构守卫全跑；卫生/冲突/语法聚焦暂存区 + Info.plist")
    group.add_argument("--files", nargs="+", help="仅检查显式指定文件（兼容仓库外路径）")
    args = parser.parse_args()

    if args.files:
        target_files = [Path(f).resolve() for f in args.files]
        print("\n[显式文件静态检查]")
        errs = check_explicit_files(target_files)
        if errs:
            for err in errs:
                print(f"  ✗ {err}")
            return 1
        print(f"  ✓ 通过（{len(target_files)} 个文件）")
        return 0

    mode = "staged" if args.staged else "all"
    try:
        target_files = collect_target_files(mode)
    except RuntimeError as exc:
        print(f"✗ {exc}", file=sys.stderr)
        return 1

    checks = [
        ("分层依赖守卫", check_layer_imports),
        ("禁止生产代码 try!", check_force_try),
        ("禁止硬编码 /Users/ 路径", check_user_paths),
        ("密钥与私钥泄露扫描", check_secrets),
        ("验收场景编号唯一性", check_verification_scenario_ids),
        (f"Git 冲突标记（{mode}）", lambda: check_conflict_markers(target_files)),
        (f"仓库卫生与大文件（{mode}）", lambda: check_hygiene_and_size(target_files)),
        (f"脚本与配置语法（{mode}）", lambda: check_config_and_script_syntax(target_files)),
    ]
    failed = False
    for title, fn in checks:
        print(f"\n[{title}]")
        errs = fn()
        if errs:
            failed = True
            for err in errs:
                print(f"  ✗ {err}")
        else:
            print("  ✓ 通过")
    report_large_files()
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
