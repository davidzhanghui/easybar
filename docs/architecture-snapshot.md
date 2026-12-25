# EasyBar 架构体检快照

> 本文件由 `python3 scripts/arch_report.py --write docs/architecture-snapshot.md` 自动生成（禁止手工修改）。  
> 版本：`v3.10.2` · 基线提交：`1639722`

## 1. SwiftPM 分层依赖图

```mermaid
flowchart TD
    CMetrics["CMetrics"]
    PopBarCore["PopBarCore"]
    PopBarPlatform["PopBarPlatform"]
    PopBarDesign["PopBarDesign"]
    PopBarKit["PopBarKit"]
    PopBarApp["PopBarApp (可执行)"]
    PopBarShot["PopBarShot (可执行)"]
    PopBarPlatform --> PopBarCore
    PopBarKit --> PopBarCore
    PopBarKit --> PopBarPlatform
    PopBarKit --> PopBarDesign
    PopBarKit --> CMetrics
    PopBarApp --> PopBarKit
    PopBarApp --> PopBarCore
    PopBarShot --> PopBarKit
    PopBarShot --> PopBarCore
    PopBarShot --> PopBarDesign
```

## 2. Target 体量统计

| Target | 类型 | 文件数 | 代码行数 |
|---|---|---:|---:|
| `CMetrics` | 库 | 5 | 1,826 |
| `PopBarCore` | 库 | 11 | 4,987 |
| `PopBarPlatform` | 库 | 4 | 440 |
| `PopBarDesign` | 库 | 5 | 1,479 |
| `PopBarKit` | 库 | 119 | 54,221 |
| `PopBarApp` | 可执行 | 1 | 4 |
| `PopBarShot` | 可执行 | 1 | 25 |
| `PopBarCoreTests` | 测试 | 6 | 1,471 |
| `PopBarPlatformTests` | 测试 | 1 | 139 |
| `PopBarKitTests` | 测试 | 20 | 6,768 |
| **源码合计** | - | **146** | **62,982** |
| **测试合计** | - | **27** | **8,378**（测试/源码 ≈ 13.3%） |

## 3. Deck 注册模块清单（来自 ModuleRegistry / Modules.swift）

| 分组 | 模块 ID | 名称 | 类名 | 声明权限 |
|---|---|---|---|---|
| 工作 | `today` | 今日 | `TodayModule` | `calendar, reminders` |
| 工作 | `clipboard` | 剪贴板 | `ClipboardModule` | `无` |
| 工作 | `agent` | Agent 管理 | `AgentModule` | `无` |
| 工作 | `skills` | Skill 管理 | `SkillsModule` | `无` |
| 媒体 | `snap` | 截屏 | `SnapModule` | `screenRecording` |
| 媒体 | `record` | 录屏 | `RecordModule` | `camera, microphone, screenRecording` |
| 系统 | `monitor` | 监控 | `MonitorModule` | `无` |
| 系统 | `vps` | VPS 监控 | `VPSModule` | `无` |
| 系统 | `startup` | 启动项 | `StartupModule` | `无` |
| 系统 | `maintenance` | 维护 | `MaintenanceModule` | `无` |
| 系统 | `maccheck` | 硬件验机 | `MacCheckModule` | `无` |
| 设备 | `print` | 打印 | `PrintModule` | `无` |
| 设备 | `tv` | 电视 | `TVModule` | `localNetwork` |

## 4. PopBarKit 功能域体量与测试映射

| 功能域 | 源码文件 | 源码行数 | 对应测试文件 | 测试行数 | 观察 |
|---|---:|---:|---|---:|---|
| MacCheck 硬件验机 | 6 | 6,225 | `MacCheckTests.swift` | 668 | ✅ 有测试 |
| 打印 (Print) | 15 | 5,166 | `Legacy_print.swift` | 482 | ✅ 有测试 |
| 录屏 (Record) | 9 | 4,613 | `ScreenshotRecordingHardeningTests.swift` | 536 | ✅ 有测试 |
| 截屏 (Snap) | 13 | 4,375 | `SnapAnnotationEditingTests.swift`, `ScreenshotRecordingHardeningTests.swift` | 735 | ✅ 有测试 |
| Deck 壳层与设置 | 8 | 3,890 | `DeckNavigationTests.swift` | 20 | 🟡 测试占比偏低 |
| Agent 管理 | 3 | 3,501 | `AgentManagerTests.swift` | 512 | ✅ 有测试 |
| 系统监控 (Monitor) | 5 | 3,192 | `SystemMonitorTests.swift` | 231 | 🟡 测试占比偏低 |
| 划词与翻译 (Translate/Selection) | 8 | 3,127 | `TranslateLanguageTests.swift`, `LegacyMain.swift` | 1,475 | ✅ 有测试 |
| VPS 监控 | 4 | 2,888 | `VPSMonitorTests.swift` | 305 | ✅ 有测试 |
| 电视 (TV) | 4 | 2,771 | `Legacy_tv.swift` | 284 | ✅ 有测试 |
| 备份与配置 | 9 | 2,634 | `AppBackupManagerTests.swift`, `BackupCoreTests.swift`, `ConfigAndHotkeyTests.swift`, `UpdateCoreTests.swift`, `Legacy_export.swift` | 999 | ✅ 有测试 |
| 浮动条与热键 (Bar/App) | 14 | 2,587 | `LegacyMain.swift`, `LegacyChecksTests.swift` | 1,395 | ✅ 有测试 |
| 今日待办与提醒 (Todo) | 4 | 2,383 | `TodoTests.swift`, `RecordEntryTests.swift` | 324 | ✅ 有测试 |
| 启动项 (Startup) | 2 | 2,250 | `StartupItemsTests.swift` | 780 | ✅ 有测试 |
| Skill 管理 (Skills) | 3 | 1,812 | `SkillManagerCoreTests.swift`, `SkillManagerKitTests.swift` | 788 | ✅ 有测试 |
| 其他辅助 | 7 | 1,121 | — | 0 | ⚠️ 缺独立测试 |
| 剪贴板 (Clipboard) | 3 | 941 | `ClipboardScopeTests.swift` | 22 | ✅ 有测试 |
| 系统维护 (Maintenance) | 2 | 745 | `MaintenanceTests.swift` | 431 | ✅ 有测试 |

## 5. Top 15 最大源码文件（>1,000 行标记为重构候选热点）

| 排名 | 文件路径 | 行数 | 状态 |
|---:|---|---:|---|
| 1 | `Sources/PopBarKit/AgentManagerCore.swift` | 2,196 | 🔥 重构候选热点 |
| 2 | `Sources/PopBarKit/MacCheck/MacCheckInteractiveTests.swift` | 1,674 | 🔥 重构候选热点 |
| 3 | `Sources/PopBarKit/TranslationPanel.swift` | 1,640 | 🔥 重构候选热点 |
| 4 | `Sources/PopBarKit/RecordSession.swift` | 1,615 | 🔥 重构候选热点 |
| 5 | `Sources/PopBarKit/MacCheck/MacCheckEngine.swift` | 1,484 | 🔥 重构候选热点 |
| 6 | `Sources/PopBarKit/StartupItems.swift` | 1,310 | 🔥 重构候选热点 |
| 7 | `Sources/PopBarKit/SnapOverlay.swift` | 1,266 | 🔥 重构候选热点 |
| 8 | `Sources/PopBarKit/VPSMonitorView.swift` | 1,192 | 🔥 重构候选热点 |
| 9 | `Sources/PopBarCore/SkillRuleRegistry.swift` | 1,185 | 🔥 重构候选热点 |
| 10 | `Sources/PopBarKit/TVCore.swift` | 1,100 | 🔥 重构候选热点 |
| 11 | `Sources/PopBarKit/TodoView.swift` | 1,048 | 🔥 重构候选热点 |
| 12 | `Sources/PopBarKit/SkillManagerView.swift` | 1,041 | 🔥 重构候选热点 |
| 13 | `Sources/PopBarKit/SystemMonitorView.swift` | 1,017 | 🔥 重构候选热点 |
| 14 | `Sources/CMetrics/metrics.c` | 1,017 | 🔥 重构候选热点 |
| 15 | `Sources/PopBarKit/MacCheck/MacCheckView.swift` | 999 | 可接受 |

## 6. 高风险边界统计（Sources/）

| 关键字/模式 | 命中次数 | 涉及文件数 | 风险说明 |
|---|---:|---:|---|
| `Process(` | 1 | 1 | 子进程执行（仅应出现在 Shell.swift） |
| `URLSession` | 15 | 4 | 网络请求入口 |
| `@unchecked Sendable` | 11 | 10 | 手工并发安全断言 |
| `fatalError(` | 19 | 8 | 强制崩溃点 |
| `FileManager` | 214 | 45 | 文件系统读写 |
| `UserDefaults` | 36 | 7 | 本地偏好存储 |
| `Unsafe*` | 36 | 11 | 不安全指针操作 |
