# ADR-0003：EasyBar 可验证门禁与活文档同步体系（试点）

- **状态**：已采纳
- **日期**：2026-12-25
- **影响范围**：`Makefile`、`scripts/`、`tests/run.sh`、`AGENTS.md`、`.github/workflows/ci.yml`、`.github/PULL_REQUEST_TEMPLATE.md`、`docs/`

## 背景（Context）

项目维护者对 Java 较熟悉，但对 Swift 不熟悉，主要通过 Vibe Coding 推进开发。随着项目演进至 v3.9.9（5.8 万行源码），单靠阅读 diff 已难以判断代码是否正确、分层是否腐化、测试是否被弱化，也难以长期保持对整体架构的清晰理解。

## 决策（Decision）

以零第三方依赖为前提，在 EasyBar 试点建立四层闭环基础设施：
1. **统一门禁（`Makefile`）**：将静态检查、零编译警告、单元测试、Debug 构建收口为一条 `make verify` 命令，并在 CI 与本地 `pre-commit` 中强制执行。
2. **可扩展静态守卫（`scripts/static_guard.py`）**：在原有 3 条规则外补齐分层 `import` 守卫（类似 ArchUnit）、禁止 `try!`、禁止硬编码 `/Users/` 路径、高置信度密钥泄露扫描。
3. **持续理解资产（`docs/`）**：建立面向 Java 背景的 `docs/architecture.md`、脚本自动生成的 `docs/architecture-snapshot.md`、一页纸 `docs/adr/`，以及自然语言 Given/When/Then 行为验收场景 `docs/verification-scenarios.md`。
4. **AI 协作验证契约（`AGENTS.md` + PR 模板 + CI 测试变更提醒）**：强制测试先行、禁止静默删改测试断言、交付附业务语言摘要与验证证据、高敏模块独立 review。

## 备选方案（Alternatives Considered）

- **引入 SwiftLint / SwiftFormat / gitleaks 等外部 CLI 工具**：需要额外 Homebrew/CI 安装与版本锁维护，违背 EasyBar 零外部依赖、开箱即用的轻量原则；后续若规则复杂度明显上升再评估引入。

## 后果与风险（Consequences）

- **收益**：维护者只需审查“意图、边界、证据”（Given/When/Then + 架构快照 + `make verify` 结果），即可对项目保持持续掌控。
- **代价 / 权衡**：每次大改动需多花 1~2 分钟同步更新文档或跑 `make arch-update`；`make coverage` 运行时间相对较长，定位为按需/里程碑工具而非日常 `pre-commit`。
- **需要持续关注的风险**：若未养成维护 `verification-scenarios.md` 与 `ADR` 的习惯，活文档会重新陈旧；通过在 PR 模板与 `AGENTS.md` 中显式勾选缓解。

## 验证方式（Verification）

- 每次变更运行 `make verify` 全绿。
- 里程碑或大重构后运行 `make arch-update` 与 `make coverage` 复核结构与测试覆盖盲区。
- CI 在 PR 中自动提示被修改的 `tests/` 文件列表，防止静默弱化测试。
