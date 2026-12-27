.DEFAULT_GOAL := help
.PHONY: help static warnings test build-debug verify verify-full arch arch-update coverage install-hooks release-runner release-runner-start release-runner-status release-runner-stop

help: ## 显示可用命令列表
	@echo "EasyBar 统一验证与架构体检命令："
	@echo ""
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  make %-14s %s\n", $$1, $$2}'

static: ## 运行全部静态检查（弹窗激活、Shell 隔离、中文标点、分层/try!/路径/密钥守卫）
	./tests/run.sh --static-only

warnings: ## 构建测试并检查 Sources/ 与 tests/ 是否零编译警告
	@mkdir -p build.noindex
	@swift build --build-tests > build.noindex/build-warnings.log 2>&1 || (tail -n 40 build.noindex/build-warnings.log; exit 1)
	@python3 -c 'import pathlib, re, sys; root=str(pathlib.Path(".").resolve()); log=pathlib.Path("build.noindex/build-warnings.log").read_text(errors="ignore"); hits=[l for l in log.splitlines() if re.search(r"warning:", l, re.I) and (root+"/Sources/" in l or root+"/tests/" in l or l.startswith("Sources/") or l.startswith("tests/"))]; print("\n".join(hits)) if hits else print("✓ 编译检查通过（Sources/ 与 tests/ 零警告）"); sys.exit(1 if hits else 0)'

test: ## 运行全部单元测试（swift test）
	swift test

build-debug: ## 构建并签名 Debug 版 EasyBar.app
	./build.sh --debug

verify: static warnings test build-debug ## 日常交付门禁：静态检查 + 零警告 + 单测 + Debug 构建
	@echo ""
	@echo "✅ EasyBar verify 全部通过"

verify-full: verify arch ## 里程碑/发版前完整门禁：verify + 架构体检报告

arch: ## 在终端输出当前架构体检报告
	python3 scripts/arch_report.py

arch-update: ## 更新 docs/architecture-snapshot.md 自动架构快照
	python3 scripts/arch_report.py --write docs/architecture-snapshot.md

coverage: ## 运行带覆盖率的测试并生成覆盖率摘要报告
	python3 scripts/coverage_report.py

install-hooks: ## 启用本地 pre-commit 与 pre-push 质量门禁钩子
	./scripts/install-hooks.sh

release-runner: ## 按需启动本机发版 Runner（执行完 1 个 Job 后自动退出）
	./scripts/release-runner.sh once

release-runner-start: ## 前台持续启动本机发版 Runner（Ctrl+C 退出）
	./scripts/release-runner.sh start

release-runner-status: ## 查看本机 Runner 进程、缓存与 GitHub 在线状态
	./scripts/release-runner.sh status

release-runner-stop: ## 停止正在运行的本机发版 Runner
	./scripts/release-runner.sh stop
