# ADR-0001：分层 SwiftPM Target 与 PopBarModule 协议隔离

- **状态**：已采纳
- **日期**：2026-12-25（回顾记录既有架构决策）
- **影响范围**：`Package.swift`、`Sources/*`、`Sources/PopBarKit/App/ModuleRegistry.swift`、`Modules.swift`

## 背景（Context）

EasyBar 集成了划词工具条、AI 翻译以及 12 个功能各异的桌面模块（待办、剪贴板、截屏、录屏、监控、打印、电视等），总源码超过 5.8 万行。如果所有代码直接混在一个 Target 里且模块间互相引用，会导致：
1. 纯业务逻辑无法脱离 AppKit/GUI 快速测试；
2. 用户关闭某个模块后，后台定时器、快捷键或权限请求仍可能残留；
3. AI 改一个模块时容易无意波及无关模块。

## 决策（Decision）

1. **SwiftPM 分层单向依赖**：划分为 `PopBarCore`（纯逻辑）→ `PopBarPlatform`（系统桥接）、`PopBarDesign`（UI 设计令牌）、`CMetrics`（C 采集）→ `PopBarKit`（业务与界面编排）→ `PopBarApp`（4 行可执行入口）。
2. **模块协议隔离**：12 个 Deck 模块统一实现 `PopBarModule` 协议，只通过 `ModuleRegistry` 向主应用暴露页面、浮动条动作、快捷键、菜单项与权限清单；模块间互不直接引用。
3. **生命周期受控**：模块关闭时必须停止后台工作、移除侧栏/浮动条/菜单入口并注销热键；页面离开时调用 `pageDidDisappear()` 停止高频采样或轮询。

## 备选方案（Alternatives Considered）

- **单 Target 目录约定**：仅靠文件夹划分，Swift 编译器无法阻止跨层 `import`，AI 容易破坏边界。
- **为 12 个模块各拆一个独立 Package Target**：当前阶段改造成本高、跨模块调试繁琐，作为后续按需演进方向保留。

## 后果与风险（Consequences）

- **收益**：`PopBarCore` 可毫秒级单测；关闭模块真正零负担；分层红线可被静态脚本强制执行。
- **代价 / 权衡**：`PopBarKit` 本身仍偏大（约 5.2 万行），内部模块隔离主要依赖 `PopBarModule` 约定和人工/AI 审查。
- **需要持续关注的风险**：警惕 AI 在 `PopBarKit` 中绕过 `ModuleRegistry` 直接跨模块调用或制造超千行上帝文件。

## 验证方式（Verification）

- `scripts/static_guard.py` 强制校验 `PopBarCore`、`PopBarDesign`、`PopBarPlatform`、`PopBarApp` 的 `import` 方向。
- `scripts/arch_report.py` 定期生成 Target 体量与模块清单快照。
- `LegacyMain.swift` / `LegacyChecksTests.swift` 等测试校验模块关闭后的入口隔离行为。
