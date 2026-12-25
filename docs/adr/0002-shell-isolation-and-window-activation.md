# ADR-0002：Shell 唯一子进程入口与 LSUIElement 弹窗激活守卫

- **状态**：已采纳
- **日期**：2026-12-25（回顾记录既有架构决策）
- **影响范围**：`Sources/PopBarCore/Shell.swift`、`Sources/PopBarKit/AppActivation.swift`、`tests/run.sh`

## 背景（Context）

EasyBar 需要调用大量 macOS 系统命令（如 `adb`、系统维护、硬件检测、SSH/Agent 检测），且自身是 `LSUIElement`（accessory）无 Dock 图标应用。历史上两类隐蔽缺陷最容易反复出现：
1. 散落各地的 `Process()` 调用容易因未并发读取管道而死锁、超时不杀子进程组、或触发 `SIGPIPE` 崩溃。
2. 自建弹窗/窗口如果不先激活应用身份，会被当前前台 App 遮住，导致用户以为“点了没反应”甚至主线程被 `runModal()` 卡死。

## 决策（Decision）

1. **子进程收口**：全仓 `Sources/` 仅允许 `PopBarCore/Shell.swift` 创建 `Process()`，统一处理并发读取输出、超时终止进程组与 `SIGPIPE` 忽略。
2. **弹窗激活守卫**：每次调用 `runModal()` 或 `makeKeyAndOrderFront(` 前 30 行内必须调用 `activateForUI()`；确属截屏遮罩等非激活面板的，必须显式注释 `// popbar:no-activate`。
3. **静态自动化拦截**：这两条规则固化在 `tests/run.sh`，在本地 `pre-commit` 与 CI 中自动拦截。

## 备选方案（Alternatives Considered）

- **仅靠文档约定和人工 review**：在 Vibe Coding 高频改动下，AI 很容易在新文件中直接写 `Process()` 或漏掉 `activateForUI()`，约定会迅速失效。

## 后果与风险（Consequences）

- **收益**：从根源消灭了两类最难通过单测发现的 macOS 运行时暗坑。
- **代价 / 权衡**：新增特殊 nonactivating 面板时需显式加豁免注释。
- **需要持续关注的风险**：`tests/run.sh` 基于行号回看 30 行，如果某个函数拆分后激活逻辑在外层调用方，可能需要加豁免并写明原因。

## 验证方式（Verification）

- `make static`（即 `./tests/run.sh --static-only`）每次提交与 CI 必跑。
- `tests/PopBarCoreTests/ShellTests.swift` 覆盖 `Shell` 超时、输出读取与错误返回行为。
