#!/bin/bash
# 启用 EasyBar 本地 Git Hooks（core.hooksPath = scripts/hooks：pre-commit + pre-push）。
set -euo pipefail
cd "$(dirname "$0")/.."

HOOKS_DIR="$PWD/scripts/hooks"
OLD_LINK="$PWD/.git/hooks/pre-commit"

if [ ! -d "$PWD/.git/hooks" ]; then
    echo "✗ 未找到 .git/hooks 目录，请在 Git 仓库内执行。" >&2
    exit 1
fi

chmod +x "$HOOKS_DIR/pre-commit" "$HOOKS_DIR/pre-push"
git config core.hooksPath scripts/hooks

# 清理旧版软链，避免与 core.hooksPath 混淆
if [ -L "$OLD_LINK" ] && [ "$(readlink "$OLD_LINK")" = "$HOOKS_DIR/pre-commit" ]; then
    rm "$OLD_LINK"
    echo "→ 已清理旧软链 $OLD_LINK"
elif [ -e "$OLD_LINK" ] || [ -L "$OLD_LINK" ]; then
    echo "ℹ 保留非旧版软链文件 $OLD_LINK（当前已由 core.hooksPath=scripts/hooks 接管）"
fi

echo "✓ 已启用本地 Git Hooks：core.hooksPath=$(git config --get core.hooksPath)（pre-commit, pre-push）"
