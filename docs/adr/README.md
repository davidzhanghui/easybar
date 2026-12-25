# EasyBar 架构决策记录（ADR）

> **什么是 ADR？**  
> Architecture Decision Record：用**一页纸**记录一次重要的技术或架构决策（为什么这么选、放弃了什么、有什么风险、怎么验证）。  
> 对于 Vibe Coding 维护者，ADR 是对抗“几个月后连 AI 都不记得当初为什么这么写”的核心记忆库。

## 什么时候必须新增一条 ADR？

- 新增或拆分 SwiftPM Target、调整分层依赖方向
- 引入任何新的外部依赖或系统框架权限
- 变更持久化格式、`config.json` Schema 迁移策略、安全/脱敏机制
- 决定新的工程门禁、测试策略或发布流程

## 索引

| 编号 | 决策标题 | 状态 | 对应核心代码 / 配置 |
|---|---|---|---|
| [0001](0001-layered-targets-and-module-protocol.md) | 分层 SwiftPM Target 与 PopBarModule 协议隔离 | 已采纳 | `Package.swift`, `ModuleRegistry.swift`, `Modules.swift` |
| [0002](0002-shell-isolation-and-window-activation.md) | Shell 唯一子进程入口与 LSUIElement 弹窗激活守卫 | 已采纳 | `Shell.swift`, `tests/run.sh`, `AppActivation.swift` |
| [0003](0003-vibe-coding-verification-gates.md) | EasyBar 可验证门禁与活文档同步体系（试点） | 已采纳 | `Makefile`, `scripts/`, `AGENTS.md`, `.github/workflows/ci.yml` |
| [0004](0004-self-hosted-release-runner-and-cross-compile.md) | 本机按需私有 Runner 与单机双架构交叉编译发版 | 已采纳 | `.github/workflows/release.yml`, `build.sh`, `scripts/release-runner.sh`, `Makefile` |

## 新建 ADR

复制 [TEMPLATE.md](TEMPLATE.md) 为 `000X-<kebab-case>.md`，填写后将索引行补入本表。
