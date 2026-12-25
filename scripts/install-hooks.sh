#!/bin/bash
# 安装 EasyBar 本地 Git pre-commit 钩子。
set -e
cd "$(dirname "$0")/.."

HOOK_SRC="$PWD/scripts/hooks/pre-commit"
HOOK_DST="$PWD/.git/hooks/pre-commit"

if [ ! -d "$PWD/.git/hooks" ]; then
    echo "✗ 未找到 .git/hooks 目录，请在 Git 仓库内执行。" >&2
    exit 1
fi

chmod +x "$HOOK_SRC"

if [ -e "$HOOK_DST" ] || [ -L "$HOOK_DST" ]; then
    if [ -L "$HOOK_DST" ] && [ "$(readlink "$HOOK_DST")" = "$HOOK_SRC" ]; then
        echo "✓ pre-commit 钩子已安装（指向 $HOOK_SRC）"
        exit 0
    fi
    BACKUP="$HOOK_DST.bak"
    mv "$HOOK_DST" "$BACKUP"
    echo "→ 已将原有 pre-commit 钩子备份至 $BACKUP"
fi

ln -s "$HOOK_SRC" "$HOOK_DST"
echo "✓ 已安装 pre-commit 钩子：$HOOK_DST -> $HOOK_SRC"
