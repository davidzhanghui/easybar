# EasyBar 架构指南（活文档）

> 本文档面向**熟悉 Java、通过 Vibe Coding 维护 Swift 项目**的开发者，帮助你无需读懂每一行 Swift 实现，就能持续掌控 EasyBar 的模块边界、核心数据流、安全底线与演进方向。  
> 自动生成的定量体检数据（文件数、行数、热点文件、高风险边界计数）请见 [architecture-snapshot.md](architecture-snapshot.md)（通过 `make arch-update` 刷新）。

---

## 1. 系统定位与技术栈

- **定位**：EasyBar（轻吧）是 macOS 15+ 原生 `LSUIElement` 常驻应用（无 Dock 图标），提供「划词即弹浮动工具条」与「十三合一 Deck 工作台」。
- **技术栈**：纯 Swift（AppKit + SwiftUI）+ 少量 C 采集层（`CMetrics`），零第三方包依赖，通过 SwiftPM（`Package.swift`）管理构建与测试，通过 `./build.sh` 组装签名 `.app` 与 `.dmg`。
- **当前基线**：v3.10.2（实时文件数、代码行数与热点文件见自动生成的 [architecture-snapshot.md](architecture-snapshot.md)）。

---

## 2. SwiftPM 分层架构（类似 Java 多模块 Maven/Gradle）

```mermaid
flowchart TD
    App["PopBarApp<br/>(可执行入口 main.swift)"] --> Kit["PopBarKit<br/>(业务编排 / 浮动条 / Deck / 12 模块)"]
    App --> Core["PopBarCore<br/>(纯逻辑核心层)"]
    Kit --> Core
    Kit --> Platform["PopBarPlatform<br/>(macOS 系统桥接层)"]
    Kit --> Design["PopBarDesign<br/>(设计令牌 / 组件 / 图标)"]
    Kit --> CMetrics["CMetrics<br/>(C 硬件/系统指标采集)"]
    Platform --> Core
    Shot["PopBarShot<br/>(文档截图工具, 仅 Debug)"] --> Kit
    Shot --> Core
    Shot --> Design
```

| Target | 职责 | 允许依赖 | Java 类比 |
|---|---|---|---|
| `PopBarCore` | 纯业务逻辑（`Shell`、快捷键解析、配置枚举与迁移、14 类上下文识别、多语言、备份/更新校验） | 仅 `Foundation` / `CryptoKit` 等纯基础框架（**严禁 UI / AppKit / Carbon**） | `common-core` 纯 POJO 工具模块，可脱离容器秒级单测 |
| `PopBarPlatform` | macOS 系统底层封装（Carbon 全局热键、AX 辅助功能、剪贴板快照、多屏定位） | `PopBarCore` + 系统底层框架 | `platform-adapter` 系统适配层 |
| `PopBarDesign` | 视觉设计令牌（主题色、排版）、通用组件库、Lucide 矢量图标 | 仅 `AppKit` / `SwiftUI` | 独立 `design-system` UI 组件库 |
| `CMetrics` | CPU/内存/温度/NVMe SMART 等底层 IOKit/sysctl C 采集 | `IOKit` | `native-jni` 底层本地库 |
| `PopBarKit` | 应用核心编排、浮动条、翻译面板、Deck 工作台及 12 个功能模块 | 以上四层 | `app-service` + `app-ui` 主业务聚合层 |
| `PopBarApp` | 极薄的可执行启动入口（4 行） | `PopBarKit`、`PopBarCore` | `Application.java` `main()` 启动类 |
| `PopBarShot` | 渲染真实界面生成 `docs/screenshots/` 的辅助可执行程序 | `PopBarKit`、`PopBarCore`、`PopBarDesign` | 离线截图/演示 Runner |

> 以上分层方向由 `scripts/static_guard.py`（随 `make static` / `pre-commit` / CI 运行）强制拦截，相当于 Java 里的 ArchUnit。

---

## 3. Swift ↔ Java 核心概念速查表

当你查看 AI 的设计方案、PR 摘要或偶尔抽查代码时，可按这张表快速映射：

| Swift / macOS 概念 | Java / 后端类比 | 在 EasyBar 中的典型用途 |
|---|---|---|
| `Package.swift` | `pom.xml` / `build.gradle` | 定义模块分层、平台版本与测试 Target |
| `protocol` | `interface` | `PopBarModule` 统一定义 12 个模块的契约 |
| `struct`（值类型） | Java `record` / 不可变 DTO | 配置项、上下文结果、快照数据（赋值即拷贝，天然减少共享可变状态） |
| `final class`（引用类型） | `final class` | 控制器、状态机与单例管理器 |
| `@MainActor` | 强制绑定到单线程 UI 事件循环（类似 EDT） | 所有 UI 控制器与状态对象，编译器保证主线程访问 |
| `actor` | 内置锁/单线程邮箱保护的并发对象 | 隔离异步可变状态，避免多线程竞争 |
| `ObservableObject` + `@Published` | 响应式 ViewModel + 属性变更事件发射器 | 状态变更自动触发 SwiftUI 刷新 |
| `WritableKeyPath<T, V>` | 类型安全的 Getter/Setter 字段引用 | `ModuleHotkey` 引用 `HotkeysConfig` 里的对应快捷键字段 |
| `try?` / `do { try ... } catch` | 返回 `null` / `try-catch` | 显式错误处理；`try!` 等同直接抛 `RuntimeException` 崩溃，本仓禁止 |
| `NSPanel`（nonactivating） | 不抢焦点的浮动悬浮窗 | 划词浮动条、剪贴板速选、截屏遮罩 |
| `CGEventTap` | 全局 OS 级键鼠事件拦截器 | 检测拖选、双击、键盘方向键划词手势 |
| `XCTest` | JUnit | `tests/PopBarCoreTests`、`PopBarPlatformTests`、`PopBarKitTests` |

---

## 4. Deck 13 个功能模块地图

所有模块都在 `Sources/PopBarKit/App/Modules.swift` 实现 `PopBarModule` 协议，并在 `ModuleRegistry.swift` 统一注册；**模块之间互不直接引用**。

| 分组 | 模块 ID | 名称 | 默认开关 | 核心职责 | 主要源码前缀 / 路径 | 对应测试文件 | 额外权限 |
|---|---|---|---|---|---|---|---|
| 工作 | `today` | 今日 | 开启 | 每日 Markdown 待办、番茄钟、桌面钉窗、提醒/日历同步 | `Todo*`, `Pomodoro*`, `RemindersSync*` | `TodoTests.swift`, `RecordEntryTests.swift` | 提醒事项/日历（可选） |
| 工作 | `clipboard` | 剪贴板 | 开启 | 纯内存剪贴板历史（默认不落盘）、跳过密码标记、速选面板 | `Clipboard*`, `PasteboardGuard.swift` | `ClipboardScopeTests.swift` | 无 |
| 工作 | `agent` | Agent 管理 | 开启 | 管理多种 AI Coding Agent 的版本、更新、重启与运行进程 | `AgentManager*` | `AgentManagerTests.swift` | 无 |
| 工作 | `skills` | Skill 管理 | 开启 | 可视化管理 8 个 AI Agent 的 Skill 分布、冲突体检、软链分发与安全卸载 | `SkillRuleRegistry.swift`, `SkillScanner.swift`, `SkillMutator.swift`, `SkillManager*` | `SkillManagerCoreTests.swift`, `SkillManagerKitTests.swift` | 无 |
| 媒体 | `snap` | 截屏 | 开启 | 区域截屏、标注、Emoji 贴纸、贴图、长截图、离线 OCR | `Snap*` | `SnapAnnotationEditingTests.swift`, `ScreenshotRecordingHardeningTests.swift` | 屏幕录制 |
| 媒体 | `record` | 录屏 | 开启 | 选区/窗口/整屏录制、暂停拼接、涟漪、摄像头画中画、导出 | `Record*` | `ScreenshotRecordingHardeningTests.swift` | 屏幕录制、麦/摄（可选） |
| 系统 | `monitor` | 监控 | 开启 | CPU/GPU/内存/温度/电池/NVMe SMART/进程表（仅打开时采样） | `SystemMonitor*`, `CMetrics/` | `SystemMonitorTests.swift` | 无 |
| 系统 | `vps` | VPS 监控 | 开启 | 读取 `~/.ssh/config` 检查主机负载/安全/Xray/测速 | `VPSMonitor*` | `VPSMonitorTests.swift` | 无 |
| 系统 | `startup` | 启动项 | 关闭 | 扫描并管理登录项、后台服务与 LaunchAgent/Daemon | `Startup*` | `StartupItemsTests.swift` | 无 |
| 系统 | `maintenance` | 维护 | 关闭 | 刷新 DNS、精简快照、重建索引等系统维护操作 | `Maintenance*` | `MaintenanceTests.swift` | 无 |
| 系统 | `maccheck` | 硬件验机 | 关闭 | 离线硬件体检、NVMe 寿命、MDM 排查、交互测试与报告导出 | `MacCheck/*` | `MacCheckTests.swift` | 无 |
| 设备 | `print` | 打印 | 关闭 | CUPS 打印机/作业管理、批量打印、预设与统计 | `Print*` | `Legacy_print.swift` | 无 |
| 设备 | `tv` | 电视 | 关闭 | 通过 ADB over TCP 遥控局域网 Android TV 与投送链接 | `TV*` | `Legacy_tv.swift` | 本地网络 |

---

## 5. 三条核心运行时数据流

### 5.1 划词触发 → 智能胶囊 → 动作路由

```mermaid
flowchart LR
    A["CGEventTap / ⌃⌥B 热键"] --> B["SelectionService.fetch<br/>(0.25s AX API → Transient ⌘C 兜底)"]
    B --> C["ContextDetector<br/>(14 类上下文识别)"]
    C --> D["FloatingBarController<br/>(nonactivating NSPanel)"]
    D --> E["AppRouter / BuiltinActions / ModuleRegistry<br/>(复制 / 翻译 / 搜索 / 待办 / 打印 / 电视 / 扩展)"]
```

### 5.2 AI 翻译与本地隐私脱敏链路

```mermaid
flowchart LR
    A["选区文本 / OCR 文本"] --> B{"目标是否为本地服务<br/>(Ollama 等)?"}
    B -->|是| D["LLMClient 并行流式请求"]
    B -->|否| C["SensitiveGuard 本地正则扫描<br/>(询问 / 替换为可还原占位符 ⟦KIND_n⟧)"]
    C --> D
    D --> E["TranslationPanel<br/>(流式渲染 + 占位符还原 + 追问)"]
```

### 5.3 配置热重载与模块生命周期

```mermaid
flowchart LR
    A["config.json (0600 权限)<br/>或 UI 设置修改"] --> B["ConfigStore<br/>(含 ConfigMigration 版本迁移)"]
    B --> C["ModuleRegistry.apply"]
    C --> D["新开启模块 → start()"]
    C --> E["被关闭模块 → stop()（停止后台任务与热键）"]
    C --> F["Deck 切页 → pageDidAppear() / pageDidDisappear()"]
```

---

## 6. 安全与权限边界清单

每次涉及以下文件或能力的修改，必须进行重点审查（见 `AGENTS.md`）：

1. **子进程执行隔离**：全仓仅允许 `Sources/PopBarCore/Shell.swift` 创建 `Process()`（已通过静态检查强制约束），负责并发读输出、超时杀进程组与忽略 `SIGPIPE`。
2. **弹窗与前台焦点保护**：因应用为 `LSUIElement`，任何 `runModal()` / `makeKeyAndOrderFront(` 调用前 30 行内必须调用 `activateForUI()`（非激活面板须显式写 `// popbar:no-activate`）。
3. **剪贴板与敏感信息防护**：
   - `PasteboardGuard.swift`：跳过密码类标记，⌘C 兜底还原时附加 Transient / AutoGenerated 标记。
   - `SensitiveGuard.swift`：发往外部 LLM 前在本地识别手机号、身份证、银行卡、API Key、私钥与内网 IP。
4. **本地配置与更新安全**：
   - `ConfigStore.swift`：`~/Library/Application Support/EasyBar/config.json` 保持 `0600` 权限，外部编辑热重载。
   - `UpdateCore.swift`：校验更新包签名（Ed25519 / `SHA256SUMS.txt.sig`）。
5. **底层 C 与代码签名**：
   - `Sources/CMetrics/`：检查内存分配与系统调用返回值，防越界与泄漏。
   - 发版构建启用 `REQUIRE_CODESIGN=1`，强制绑定固定证书 `ShuLan App Signing`，拒绝 ad-hoc 回退。
6. **宿主机文件与配置改写安全（`SkillMutator.swift`）**：强制校验 `skillID` 防止路径穿越，禁止删除/移动根目录、`HOME`、各 Agent `skills` 根目录及软链指向的内置只读目录；实体删除一律进系统废纸篓，重复副本去重绝不自删保留项；改写任何 Agent JSON/JSONC/TOML 配置前先写 `.bak` 备份，遇损坏 JSON 拒绝静默清空覆盖。
7. **零密钥与零硬编码路径**：由 `scripts/static_guard.py` 每次提交/CI 自动拦截。

---

## 7. 当前结构债与演进观察点

根据 [architecture-snapshot.md](architecture-snapshot.md) 的基线扫描：

- **`PopBarKit` 体积占比高**：5.2 万行源码集中在单个 Target 中，且存在 12 个超过 1,000 行的文件（如 `AgentManagerCore.swift` 2,196 行、`MacCheckInteractiveTests.swift` 1,674 行、`TranslationPanel.swift` 1,640 行、`RecordSession.swift` 1,615 行等）。
- **演进建议（渐进式，不做大爆炸重构）**：
  - 后续新增的**纯算法/解析/校验逻辑**优先下沉到 `PopBarCore`（无 AppKit 依赖、单测极快）。
  - 修改超千行热点文件时，若新增独立子职责，顺手拆出小文件并补对应单测。
  - 对快照中标示为「测试占比偏低」或「缺独立测试」的功能域（如 `Deck` 导航、划词/翻译编排、`SystemMonitor`），在每次改动时顺手补充行为测试。
