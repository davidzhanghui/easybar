# EasyBar 项目开发与发版规范

## 通用规则

1. 用中文回复。
2. 不熟悉的功能别从零写，先去 GitHub 或互联网上搜开源项目，对比思路再动手。

## 项目全景与活文档导航

- **架构指南（面向 Java 背景维护者）**：[docs/architecture.md](docs/architecture.md)
- **自动架构体检快照**：[docs/architecture-snapshot.md](docs/architecture-snapshot.md)（运行 `make arch-update` 自动刷新，禁止手工修改）
- **核心行为验收场景（Given / When / Then）**：[docs/verification-scenarios.md](docs/verification-scenarios.md)
- **架构决策记录（ADR）**：[docs/adr/README.md](docs/adr/README.md)

## 架构红线与自动化门禁

所有检查收口于 `Makefile`（零第三方依赖），克隆仓库后运行一次 `make install-hooks` 即可启用本地三层门禁：

| 层级 | 入口 | 职责 |
|---|---|---|
| `pre-commit` | `scripts/hooks/pre-commit` | 秒级：跑 `STATIC_GUARD_MODE="--staged" ./tests/run.sh --static-only`（架构守卫全跑；冲突标记、卫生/大文件、脚本与配置语法聚焦暂存区 + `Info.plist`） |
| `pre-push` | `scripts/hooks/pre-push` | 先跑全量 `make static`；推送 `v*` tag 时校验与 `Info.plist` 的 `CFBundleShortVersionString` 一致；分支仅改文档/脚本/配置时跳过编译单测，改 `Sources/`、`tests/`、`Package.swift`、`Info.plist`、`Makefile`、`build.sh` 时执行 `make warnings` + `make test` |
| GitHub Actions CI | `.github/workflows/ci.yml` | 纯云端 `macos-15`（含 `concurrency` 自动取消旧任务、`timeout-minutes: 20` 与 `workflow_dispatch`），全量跑 `make static`、`make warnings`、`make test`、`make build-debug` 与 `make arch` |

静态守卫核心红线：

- **分层单向依赖**（`scripts/static_guard.py`）：
  - `PopBarCore` 仅允许基础框架（严禁 `AppKit` / `Cocoa` / `SwiftUI` / `Carbon` / 上层 Target）。
  - `PopBarDesign` 禁止依赖 `PopBarKit` / `PopBarPlatform` / `CMetrics` / `Carbon`。
  - `PopBarPlatform` 禁止依赖 `SwiftUI` / `PopBarKit` / `PopBarDesign` / `CMetrics`。
  - `PopBarApp` 禁止直接依赖 `CMetrics` / `PopBarPlatform` / `PopBarDesign`。
- **子进程唯一入口**：`Sources/` 中除 `PopBarCore/Shell.swift` 外禁止直接创建 `Process()`。
- **弹窗可见性**：`runModal()` / `makeKeyAndOrderFront(` 调用前 30 行内必须调用 `activateForUI()`（非激活面板须显式写 `// popbar:no-activate`）。
- **文案与代码安全**：通过 `tests/check_punct.py`（中文全角标点）、禁止生产代码 `try!`、禁止硬编码 `/Users/<name>/` 路径、禁止提交任何密钥或私钥。
- **仓库卫生与语法**：禁止提交冲突标记、禁提交路径/后缀（`.DS_Store`、`.commandcode`、`.build`、`build/`、`build.noindex`、`.wrangler`、`.dev.vars`、`*.dmg`、`*.p12`、`*.mobileprovision`）及超限大文件；校验 `Info.plist`、`*.py`、`*.sh`、`scripts/hooks/*`、`*.json` 语法。
- **零外部依赖**：未经维护者明确批准，禁止在 `Package.swift` 引入任何第三方包依赖。

## Vibe Coding 可验证开发协议（强制）

1. **行为先行与测试先行（TDD）**：新增功能或修复 Bug 前，先用中文 Given / When / Then 说明预期行为与边界条件；先编写对应测试并确认先失败，再编写实现使其通过。
2. **测试保护红线**：严禁为了通过测试而删除、跳过或弱化已有测试断言；如确因需求变更需要修改测试文件，必须在回复与 PR 说明中**单独列出改动清单与理由**。
3. **统一门禁验证**：每次代码改动交付前，必须运行 `make verify`（包含 `static`、`warnings`、`test`、`build-debug`），并在回复中如实报告真实执行结果与测试通过数。
4. **定向实机 E2E 验证**：涉及 UI、窗口焦点、热键、系统权限或截屏/录屏等真实交互改动，且当前 Agent 具备 Computer Use 能力时，按受影响模块对照 [docs/verification-scenarios.md](docs/verification-scenarios.md) 中对应的 `[真机抽检]` 条目做定向实机 E2E 验证，并在回复中明确哪些项已实测、哪些因系统权限弹窗/多显示器/密码管理器等物理环境限制需人工抽检。
5. **活文档同步**：新增或调整模块、`config.json` Schema、核心数据流或关键架构决策时，同步更新 `docs/architecture.md`、`docs/verification-scenarios.md` 及 `docs/adr/`；较大改动后运行 `make arch-update` 刷新架构快照。
6. **面向维护者的交付摘要**：每次改动完成时，用简明中文提供以下 4 项摘要（避免直接倾倒大段 Swift 源码）：
   - **改了什么**（业务与行为视角）
   - **为什么这么改**
   - **影响模块与潜在风险点**
   - **验证证据**（自动验证结果 + 仍需真机手动点检的项）
   涉及 Swift/macOS 特有机制时，优先用 Java 概念做简洁类比。
7. **高敏模块独立 Review（固定名单 + 高危能力触发）**：交付前须进行独立安全与缺陷审查（重点核查路径穿越、软链绕过保护路径、损坏配置静默清空与失败回滚）：
   - **固定高敏文件**：`Shell.swift`、`SensitiveGuard.swift`、`PasteboardGuard.swift`、`ConfigStore.swift`、`UpdateCore.swift`、`SkillMutator.swift`、`Sources/CMetrics/`。
   - **高危能力触发（无论新旧文件）**：凡涉及文件删除或移入废纸篓（`removeItem` / `trashItem`）、软链接创建与清理、改写用户宿主机配置目录（`~/.ssh`、`~/.claude`、`~/.codex`、`~/.agents`、`~/.config`、`~/.gemini`、Cursor 配置等）、系统权限、代码签名或外部密钥处理。

## 发版规范

1. **按需私有 Runner 与云端兜底**：[.github/workflows/release.yml](.github/workflows/release.yml) 默认路由到本机按需启动的私有 Runner（标签 `easybar-release`），通过单机 Apple Silicon 交叉编译 `arm64` + `x86_64` 并仅创建 Draft Release（`RELEASE_SIGNING_KEY` 仍保留在 `ubuntu-latest`）。
   - 发版前在本机执行 `make release-runner`（执行完 1 个 Job 自动退出，不常驻后台），再推送 `v*` tag；可通过 `make release-runner-status` 查看状态、`make release-runner-stop` 手动停止。
   - 每次发版上传完产物后（无论成功或失败），自动删除本机工作区内的 `build/`、`build.noindex/`、`.build` 与全部临时编译缓存（`$RUNNER_TEMP/easybar-swift-build` 与 `$HOME/.cache/easybar-release-build`），发版后不残留额外构建产物。
   - 外出不在本机前时，可在 GitHub Actions 手动触发 `workflow_dispatch`，将 `runner` 选为 `github-hosted` 切回云端 `macos-15` 兜底。
   - `ci.yml` 保持纯云端 `macos-15`，禁止将普通 PR 或分支推送路由到私有 Runner。
2. **发版说明由 Agent 总结撰写（无固定模板）**：
   - 禁止添加「下载 / 安装」等固定模板段落，禁止直接粘贴 GitHub 自动生成的原始 commit 列表。
   - 必须由 Agent 根据上一个 tag 至当前 tag 之间的所有 commit 信息，提炼并撰写**中英双语**变更说明（包含 `## 中文`、`## English` 以及 `**Full Changelog**` 对比链接）。
3. **核对产物并正式发布**：
   - CI 跑完后，检查 Draft Release 下 6 份产物齐全（arm64 与 x86_64 的 `.dmg` 和 `.app.zip`，以及 `SHA256SUMS.txt` 和 `SHA256SUMS.txt.sig`）。
   - 执行 `gh release edit <tag> --draft=false --notes-file -` 写入总结好的中英双语变更说明并取消 Draft 状态正式发布。
