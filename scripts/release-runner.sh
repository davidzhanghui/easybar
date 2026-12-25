#!/bin/bash
# EasyBar 本机按需 GitHub Actions Runner 管理脚本（不安装常驻系统服务）。
#
# 用法：
#   ./scripts/release-runner.sh [once|start|bg|stop|status|clean-cache|help]
set -euo pipefail

REPO="davidzhanghui/easybar"
RUNNER_DIR="${EASYBAR_RUNNER_DIR:-$HOME/.github-runners/easybar}"
CACHE_DIR="${EASYBAR_RUNNER_CACHE_DIR:-$HOME/.cache/easybar-release-build}"
LOG_FILE="$RUNNER_DIR/runner.log"

find_runner_pids() {
    ps -axo pid=,command= | awk -v dir="$RUNNER_DIR" '
        index($0, dir) > 0 && ($0 ~ /Runner\.Listener/ || $0 ~ /\/run\.sh/) {
            print $1
        }
    '
}

ensure_installed() {
    if [ ! -x "$RUNNER_DIR/run.sh" ]; then
        echo "错误：未找到 Runner 启动脚本：$RUNNER_DIR/run.sh" >&2
        echo "请先完成 Runner 安装与注册，或通过 EASYBAR_RUNNER_DIR 指定目录。" >&2
        exit 1
    fi
}

stop_runner() {
    local pids
    pids=$(find_runner_pids || true)
    if [ -z "$pids" ]; then
        echo "本机 Runner 当前未运行。"
        return 0
    fi
    echo "正在停止本机 Runner 进程：$(echo "$pids" | tr '\n' ' ')"
    echo "$pids" | xargs kill -TERM 2>/dev/null || true
    for _ in $(seq 1 20); do
        sleep 0.5
        pids=$(find_runner_pids || true)
        if [ -z "$pids" ]; then
            echo "本机 Runner 已停止。"
            return 0
        fi
    done
    echo "进程未在 10 秒内退出，发送 SIGKILL：$(echo "$pids" | tr '\n' ' ')"
    echo "$pids" | xargs kill -KILL 2>/dev/null || true
    echo "本机 Runner 已强制停止。"
}

show_status() {
    echo "=== 本机进程 ==="
    local pids
    pids=$(find_runner_pids || true)
    if [ -n "$pids" ]; then
        ps -p "$(echo "$pids" | tr '\n' ',' | sed 's/,$//')" -o pid=,etime=,command=
    else
        echo "未运行"
    fi

    echo ""
    echo "=== 外部增量缓存 ==="
    if [ -d "$CACHE_DIR" ]; then
        du -sh "$CACHE_DIR"
    else
        echo "未创建（$CACHE_DIR）"
    fi

    echo ""
    echo "=== GitHub 远端 Runner 状态 ==="
    if command -v gh >/dev/null 2>&1; then
        gh api "repos/${REPO}/actions/runners" \
            --jq '.runners[] | "name=\(.name) status=\(.status) busy=\(.busy) labels=\([.labels[].name] | join(","))"' \
            || echo "无法查询远端状态（请检查 gh 登录状态）"
    else
        echo "未安装 gh CLI，跳过远端状态查询"
    fi
}

configure_proxy() {
    if [ -n "${HTTP_PROXY:-}${HTTPS_PROXY:-}${http_proxy:-}${https_proxy:-}" ]; then
        echo "沿用已有代理环境变量：${HTTPS_PROXY:-${HTTP_PROXY:-${https_proxy:-${http_proxy:-}}}}"
        return 0
    fi
    if [ "${EASYBAR_RUNNER_NO_PROXY:-0}" = "1" ]; then
        echo "已设置 EASYBAR_RUNNER_NO_PROXY=1，直连 GitHub。"
        return 0
    fi
    local proxy="${EASYBAR_RUNNER_PROXY:-http://127.0.0.1:1087}"
    local hostport="${proxy#*://}"
    hostport="${hostport%%/*}"
    local host="${hostport%%:*}"
    local port="${hostport##*:}"
    if [ "$host" = "$port" ] || [ -z "$port" ]; then
        port="80"
    fi
    if command -v nc >/dev/null 2>&1 && nc -z -w 1 "$host" "$port" >/dev/null 2>&1; then
        export HTTP_PROXY="$proxy"
        export HTTPS_PROXY="$proxy"
        export http_proxy="$proxy"
        export https_proxy="$proxy"
        export NO_PROXY="${NO_PROXY:-localhost,127.0.0.1,::1}"
        export no_proxy="$NO_PROXY"
        echo "检测到本机 HTTP 代理可用，已自动启用：${proxy}"
    else
        echo "未检测到本机代理（${host}:${port}），将直连 GitHub。"
    fi
}

print_help() {
    cat <<EOF
EasyBar 本机按需发版 Runner 管理脚本

用法：
  $(basename "$0") once         前台启动并仅执行 1 个发版 Job 后自动退出（默认）
  $(basename "$0") start        前台持续运行（按 Ctrl+C 停止）
  $(basename "$0") bg           后台启动（日志：${LOG_FILE}）
  $(basename "$0") stop         停止正在运行的本机 Runner 进程
  $(basename "$0") status       查看本机进程、缓存占用与 GitHub 远端在线状态
  $(basename "$0") clean-cache  清理外部 SwiftPM 增量缓存（${CACHE_DIR}）
  $(basename "$0") help         显示本帮助

可选环境变量：
  EASYBAR_RUNNER_PROXY=...    自定义 HTTP 代理（默认自动探测 http://127.0.0.1:1087）
  EASYBAR_RUNNER_NO_PROXY=1   禁用自动代理探测，强制直连
EOF
}

cmd="${1:-once}"
case "$cmd" in
    once)
        ensure_installed
        if [ -n "$(find_runner_pids || true)" ]; then
            echo "检测到已有 Runner 正在运行，先执行停止..."
            stop_runner
        fi
        configure_proxy
        cd "$RUNNER_DIR"
        echo "启动按需 Runner（执行完 1 个 Job 后自动退出）..."
        exec ./run.sh --once
        ;;
    start)
        ensure_installed
        if [ -n "$(find_runner_pids || true)" ]; then
            echo "检测到已有 Runner 正在运行，先执行停止..."
            stop_runner
        fi
        configure_proxy
        cd "$RUNNER_DIR"
        echo "前台持续启动 Runner（按 Ctrl+C 停止）..."
        exec ./run.sh
        ;;
    bg)
        ensure_installed
        if [ -n "$(find_runner_pids || true)" ]; then
            echo "检测到已有 Runner 正在运行，先执行停止..."
            stop_runner
        fi
        configure_proxy
        cd "$RUNNER_DIR"
        mkdir -p "$(dirname "$LOG_FILE")"
        nohup ./run.sh > "$LOG_FILE" 2>&1 < /dev/null &
        local_pid=$!
        sleep 2
        if kill -0 "${local_pid}" 2>/dev/null; then
            echo "Runner 已在后台启动（PID=${local_pid}），日志：${LOG_FILE}"
        else
            echo "错误：Runner 启动失败，最近日志：" >&2
            tail -n 30 "${LOG_FILE}" >&2 || true
            exit 1
        fi
        ;;
    stop)
        stop_runner
        ;;
    status)
        show_status
        ;;
    clean-cache)
        if [ -d "$CACHE_DIR" ]; then
            rm -rf "$CACHE_DIR"
            echo "已清理缓存：$CACHE_DIR"
        else
            echo "缓存目录不存在，无需清理：$CACHE_DIR"
        fi
        ;;
    help|-h|--help)
        print_help
        ;;
    *)
        echo "未知子命令：$cmd" >&2
        print_help >&2
        exit 2
        ;;
esac
