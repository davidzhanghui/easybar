# ADR-0004：本机按需私有 Runner 与单机双架构交叉编译发版

- **状态**：已采纳
- **日期**：2026-12-25
- **影响范围**：`.github/workflows/release.yml`、`build.sh`、`scripts/release-runner.sh`、`Makefile`

## 背景（Context）

此前发版工作流在 GitHub 托管公共池并行拉起 `macos-latest`（`macos-26-arm64`）与 `macos-15-intel` 两台 Runner，且未缓存 `.build`，最近三次发版（`v3.9.8` ~ `v3.10.0`）总耗时在 22 ~ 32 分钟：

- `macos-latest` 公共池高峰期排队 16 ~ 24 分钟；
- `macos-15-intel` 无缓存全量单测加构建需 12 ~ 15 分钟（约为 Apple Silicon 的 1/2.2）；
- 同一份代码在两台机器重复跑测试与静态检查，且 `swift test` 与 Release 构建重复编译。

## 决策（Decision）

1. **本机按需启动私有 Runner**：在维护者 Apple Silicon Mac 的 `~/.github-runners/easybar` 安装官方 `actions-runner`，注册为仓库级 Runner（标签 `self-hosted`, `macOS`, `ARM64`, `easybar-release`），**不安装常驻系统服务**，通过 `./scripts/release-runner.sh`（或 `make release-runner`）按需启动，执行完 1 个 Job 自动退出。
2. **单机双架构交叉编译 + 发版后全量清理**：只在 1 台 ARM64 Runner 上执行 1 次 `swift test` 与静态检查，随后顺序构建并签名 `arm64` 与 `x86_64` 两个架构的 `.dmg` 与 `.app.zip`；构建期通过 `SWIFT_SCRATCH_PATH` 指向 `$RUNNER_TEMP/easybar-swift-build` 在单次 Job 内复用中间产物，上传 artifact 后在 `if: always()` 清理步骤中自动删除 `build/`、`build.noindex/`、`.build`、`$SWIFT_SCRATCH_PATH` 以及旧版 `$HOME/.cache/easybar-release-build`，确保发版后本机项目外零额外构建产物残留。
3. **安全隔离边界**：
   - `.github/workflows/ci.yml` 继续仅使用 GitHub 托管的 `macos-15`，严禁公开仓库的 PR 或普通分支推送接触私有 Runner。
   - `release.yml` 仅允许 `push: tags: ['v*']` 和 `workflow_dispatch`，并限定 `github.repository == 'davidzhanghui/easybar'`。
   - 代码签名继续通过 Secrets 导入临时钥匙串并启用 `REQUIRE_CODESIGN=1`，清理阶段先恢复本机原始钥匙串搜索列表再删除临时钥匙串，避免污染本机日常开发配置。
   - `release` Job 继续留在 `ubuntu-latest`，确保 Ed25519 发版签名私钥 `RELEASE_SIGNING_KEY` 永不落本机磁盘。
4. **云端兜底**：`workflow_dispatch` 提供 `runner` 选项（`self-hosted` / `github-hosted`），外出时可一键切回 `macos-15` 单机交叉编译 + `actions/cache`。

## 备选方案（Alternatives Considered）

- **仅优化 GitHub 托管 Runner（`macos-15` + 交叉编译 + `actions/cache`）**：可把纯运行压至 3 ~ 5 分钟，但无法消除公共池高峰期 15 ~ 25 分钟排队。保留为 `workflow_dispatch` 的 `github-hosted` 兜底选项。
- **安装常驻后台 Runner 服务（`svc.sh install`）**：无需发版前手动启动，但增加本机常驻攻击面与后台资源占用，不符合按需使用原则。
- **完全绕过 GitHub Actions 改纯本地脚本发版**：最快，但会丢失统一的构建审计记录或需要将 `RELEASE_SIGNING_KEY` 落本机磁盘。

## 后果与风险（Consequences）

- **收益**：消除 macOS 公共池排队与慢速 Intel Runner；单次发版冷编译约 4 分钟（相比原 22 ~ 32 分钟提速 5 ~ 7 倍），且发版后自动清空所有构建产物与编译缓存，不长期占用磁盘空间。
- **代价 / 权衡**：发版推送 tag 前需在本机运行一次 `make release-runner`（或使用 `workflow_dispatch` 选择 `github-hosted`）；因每次发版后清空缓存，下次发版均为干净冷编译（约 4 分钟）。
- **需要持续关注的风险**：
  - 公开仓库需始终保证只有受信任的发版触发器能路由到 `easybar-release` 标签；
  - 若某次构建中途被强杀，临时钥匙串或构建产物可能未执行清理，可用 `./scripts/release-runner.sh clean-cache` 兜底清理并确认 `security list-keychains -d user` 正常。

## 验证方式（Verification）

- `build.sh` 支持 `SWIFT_SCRATCH_PATH`、`KEEP_BUILD_CACHE=1`、`CLEAN_BUILD_DIR=0`，本地实测顺序构建 `x86_64` 与 `arm64` 后产物架构正确、签名固定且无 `cdhash`、双 `.dmg` 未互相覆盖；
- `./scripts/release-runner.sh bg` -> `status` -> `stop` -> `status` 验证远端注册在线与退出清理；
- 每次改动通过 `make verify`（包含 `static_guard.py` 密钥与硬编码路径扫描）。
