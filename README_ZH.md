<p align="center">
  <img src="docs/assets/app-icon.png" width="112" alt="EasyBar 轻吧图标">
</p>

<h1 align="center">EasyBar · 轻吧</h1>

<p align="center">
  一个 macOS 原生划词工具条与十二合一桌面工作台 —— 选中文字，事就办了。<br>
  纯 Swift（AppKit + SwiftUI）+ C 采集层实现，SwiftPM 单命令构建，无 Xcode 工程依赖。
</p>

<p align="center">
  <a href="README.md">English</a> | 简体中文 ·
  <a href="https://davidzhanghui.github.io/easybar/">交互落地页</a> ·
  <a href="https://github.com/davidzhanghui/easybar/releases">下载安装包</a>
</p>

<p align="center">
  <img src="docs/screenshots/bar-default.png" width="420" alt="浮动条（浅色）">
  <img src="docs/screenshots/bar-more-dark.png" width="420" alt="浮动条与「更多」面板（深色）"><br>
  <img src="docs/screenshots/translate-result.png" width="520" alt="多模型并行流式 AI 翻译面板">
</p>

<p align="center">
  <a href="docs/assets/easybar-promo.mp4"><img src="docs/assets/promo-poster.png" width="720" alt="EasyBar 轻吧宣传片"></a><br>
  <a href="docs/assets/easybar-promo.mp4">▶ 观看 48 秒宣传片</a> · <sub>划词即弹 · 14 类智能胶囊 · 本地隐私脱敏 · 多模型并行翻译 · 12 模块 Deck · 纯 Swift 原生</sub>
</p>

---

## 为什么做 EasyBar · 轻吧

- **无感划词即弹（`⌃⌥B`）**：鼠标拖选或双击文字后，非激活 `NSPanel` 浮动工具条贴身出现在选区正上方，不抢前台焦点、不丢失原有选区，并支持增强的键盘方向键导航。
- **14 类智能胶囊**：自动识别 URL、邮箱、数学算式、Unix 时间戳、JSON、Base64、URL 编码、HEX/RGB/HSL 色值、本地路径、电话、地址、日期、币种、单位，最相关的一键操作置顶在最左侧。
- **AI 请求前本地脱敏**：本地正则扫描手机号、身份证、银行卡、邮箱、API Key、私钥与内网 IP；支持询问 / 自动替换为可还原占位符 `⟦KIND_n⟧`；本地服务（Ollama 等）自动放行。
- **十二合一 Deck 主窗口（`⌃⌥D`）**：按「工作 / 媒体 / 系统 / 设备」四组收纳今日待办、剪贴板、Agent 管理、截屏、录屏、系统监控、VPS 监控、启动项、系统维护、硬件验机、打印管理与电视遥控；支持 **Deck 快速查找** 与 **可折叠侧栏**。关掉的模块不占侧栏、不注册热键、零后台任务。
- **纯原生轻量常驻**：`LSUIElement` 无 Dock 图标，空闲 CPU ≈ 0，采用冷灰表面（`#F7F8FC` / `#15161C`）+ 紫罗兰强调色（`#5545CF` / `#A99AFF`）双主题设计令牌（与应用图标呼应），中英界面即时切换（v3.9.6 全面精修英文文案）。

---

## 系统架构

```mermaid
flowchart TD
    A["CGEventTap 全局监听<br/>（鼠标拖选 / 双击 / Shift+方向键）"] --> B{"命中划词手势<br/>或 ⌃⌥B 热键?"}
    B -->|否| Z["忽略"]
    B -->|是| C["SelectionService.fetch<br/>（0.25s AX API → Transient ⌘C 兜底）"]
    C --> D["ContextDetector<br/>（14 类上下文智能识别）"]
    D --> E["FloatingBarController<br/>（NSPanel 非激活胶囊 + 四列「更多」面板）"]
    E -->|AI 翻译| F["SensitiveGuard<br/>（本地敏感检测与可还原占位符脱敏）"]
    F --> G["TranslationPanel + LLMClient<br/>（多 OpenAI 兼容模型并行流式 + 追问）"]
    E -->|待办 / 打印 / 电视 / 扩展| H["ModuleRegistry<br/>（工作 / 媒体 / 系统 / 设备模块路由）"]
    H --> I["DeckController（⌃⌥D）<br/>单窗十二模块工作台"]
```

---

## Deck 十二模块与核心特性

在「设置 → 模块」中按需逐个开关（`Sources/PopBarCore/ConfigMigration.swift`）：

| 分组 | 模块 | 默认状态 | 核心能力 |
|---|---|---|---|
| **工作** | **今日**（`⌃⌥T`） | 开启 | 每日纯 Markdown 待办（未完成自动顺延）、可钉住桌面小窗、内置番茄钟，可选与系统「提醒事项」与「日历」双向同步 |
| **工作** | **剪贴板**（`⌥⌘V`） | 开启 | 可选开启、默认纯内存不落盘（最多 10 条、可置顶），支持增强筛选与速选面板 `⌘1–9` 直选粘贴，自动跳过密码类剪贴板标记 |
| **工作** | **Agent 管理** | 开启 | 统一管理 Claude Code/Desktop、Codex CLI/Desktop、Command Code、OpenCode、Pi、DeepSeek Harness 与 Antigravity 的版本、更新、重启与运行进程 |
| **媒体** | **截屏**（`⌃⌥P`） | 开启 | 微信式冻结选区、窗口识别、8× 像素放大镜（按 `C` 复制 HEX）、可选中缩放的标注对象、原生 Emoji 贴纸与微信风格悬浮样式栏、贴图悬浮窗、Vision 离线 OCR、最长 20,000 px 滚动长截图、历史一键清理与弹窗预览 |
| **媒体** | **录屏**（`⌃⌥R`） | 开启 | 选区 / 跟随窗口 / 整屏录制（`SCRecordingOutput`）、倒计时、暂停拼接、标记点、点击涟漪、摄像头画中画、水印、统一导出（MP4/MOV/GIF）、历史一键清理与弹窗预览及隐私稳定性加固 |
| **系统** | **监控** | 开启 | 综合健康评分、CPU/GPU/内存/磁盘/网络/温度（`CMetrics` C 层采集）、与 macOS 对齐的电池健康度、NVMe SSD SMART 磨损度与 TBW、按应用分组的可搜索进程表与启动链详情；仅打开时采样 |
| **系统** | **VPS 监控** | 开启 | 自动从 `~/.ssh/config` 导入主机，检查负载、安全状态与 Xray 权限，生成 VLESS 链接并支持端到端 204 连通性与下载测速 |
| **系统** | **启动项** | 关闭 | 统一扫描登录项、`SMAppService`/BTM 后台服务与 LaunchAgent/Daemon；支持开关用户代理、直达系统设置与清理损坏 plist |
| **系统** | **维护** | 关闭 | 刷新 DNS、精简 Time Machine 本地快照、重建 Spotlight 索引、整理「打开方式」、重置快速查看、重启访达/程序坞/音频服务、清理字体缓存 |
| **系统** | **硬件验机** | 关闭 | 离线硬件体检、NVMe SSD SMART 寿命检测、MDM 管控风险排查、屏幕/摄像头/麦克风/键盘交互测试，以及完整检测细节 Markdown 报告导出 |
| **设备** | **打印**（`⌃⌥O`） | 关闭 | 直连系统 `libcups`：六页管理、墨量与缺纸预警、批量拖入 PDF/图片/Office 转换打印、Quick Look 对照预览、逐页缩略图选页与「打印选中文字」 |
| **设备** | **电视**（`⌃⌥V`） | 关闭 | 通过 ADB over TCP 遥控局域网 Android TV（需自备 `brew install android-platform-tools`），方向键/音量/截屏、拖入 `.apk` 安装、选中视频链接「在电视上打开」 |

---

## 浮动条与快捷键

浮动条结构：`[智能胶囊] │ 常用按钮（默认 5 个） │ ···（4 列更多面板）`

- **常用动作**：复制、AI 翻译、搜索（Google / 百度 / Bing / DuckDuckGo）、朗读（`AVSpeechSynthesizer`）、加入今日待办。
- **更多面板**：剪切、大小写就地替换、字数统计、离线二维码、敏感脱敏、Dev 工具箱（HTML/Unicode 转义、SHA256/MD5、JWT 解码、JSON 格式化）、打印选中文字、在电视上打开，以及 URL 模板 / Shell（`stdin` + `POPBAR_*` 环境变量）/ 快捷指令扩展。
- **键盘模式**：按 `⌃⌥B` 唤起浮动条，`←`/`→` 移动高亮，`Enter` 执行，`Esc` 关闭（30 秒无操作自动释放拦截）。
- **按应用规则**：预置对 `1Password`、`Bitwarden`、`钥匙串访问`、`屏幕共享`、`Windows App` 自动禁用弹条。

---

## 快速安装与源码构建

### 方式一：下载 DMG 安装包（macOS 15+）

1. 前往 [GitHub Releases](https://github.com/davidzhanghui/easybar/releases) 下载 **`EasyBar-3.10.2-arm64.dmg`**（或对应架构包）。
2. 打开 DMG，将 `EasyBar.app` 拖入「应用程序」文件夹。
3. 由于公开分发 DMG 未经 Apple 公证，首次启动如遇「已损坏」提示，在终端执行一次：
   ```bash
   xattr -cr /Applications/EasyBar.app
   ```
4. 启动后仅在菜单栏显示图标（无 Dock 图标），按引导授予「辅助功能」权限（截屏、OCR 与录屏需授予「屏幕录制」权限）。

### 方式二：SwiftPM 源码构建

```bash
git clone https://github.com/davidzhanghui/easybar.git
cd easybar
./build.sh            # release 编译并打包 build.noindex/EasyBar.app 与 build/EasyBar-3.10.2-arm64.dmg
./build.sh --debug    # 调试构建（不打 dmg）
./tests/run.sh        # swift test + 静态检查（弹窗激活、Shell 隔离、中文全角标点）
```

> **配置与一键备份**：应用配置与业务数据默认保存在 `~/Library/Application Support/EasyBar/`（其中 `config.json` 为 0600 权限，外部编辑约 0.3 秒热重载）。可随时在「设置 → 通用 → 数据与备份」（v3.9.6 界面精修）中一键打包备份或从归档恢复。

---

## 项目结构

```text
easybar/
├── Package.swift                     # SwiftPM 工程：CMetrics / PopBarCore / PopBarPlatform / PopBarDesign / PopBarKit / PopBarApp / PopBarShot
├── Sources/
│   ├── CMetrics/                     # 系统监控与 NVMe SMART C 采集层（IOReport / IOKit / libproc）
│   ├── PopBarCore/                   # 纯 Swift 逻辑（Shell、KeyCombo、ContextDetector、ConfigMigration、L10n、UpdateCore）
│   ├── PopBarPlatform/               # Carbon 热键、AXSupport、PasteboardSnapshot、ScreenPlacement
│   ├── PopBarDesign/                 # Theme.swift 设计令牌、DS 组件库、Lucide 彩色图标盘
│   ├── PopBarKit/                    # 浮动条、划词服务、SensitiveGuard、AI 翻译面板、Deck 与 12 个功能模块
│   ├── PopBarApp/                    # 主程序入口
│   └── PopBarShot/                   # 离屏截图工具
├── tests/                            # XCTest 单元测试与 run.sh 静态检查
├── docs/                             # 双语交互落地页（docs/index.html）、assets/（图标、宣传片、三比例封面）、screenshots/
├── icon/                             # 应用图标矢量绘制脚本与 iconset
├── Resources/AppIcon.icns
├── build.sh / restart.sh / Info.plist / wrangler.toml
└── .github/workflows/                # ci.yml & release.yml
```

---

## 「轻」系列效率家族 · [Easy Series](https://easy-series.zkf15138.workers.dev/)

| 应用 | 中文名 | 定位说明 | 仓库地址 |
|---|---|---|---|
| **EasyLib** | 轻阅 | 零第三方 Swift 依赖的 iOS/iPadOS 电子书阅读与 AI 伴读工作台 | [davidzhanghui/easylib](https://github.com/davidzhanghui/easylib) |
| **EasyBook** | 轻书 | 42 本经典、777 篇问题导向深度拆书静态文库 | [davidzhanghui/easybook](https://github.com/davidzhanghui/easybook) |
| **EasyGame** | 轻游 | 31 款零依赖经典小游戏合集（Web & Tauri v2 桌面端） | [davidzhanghui/easygame](https://github.com/davidzhanghui/easygame) |
| **EasyMail** | 轻邮 | 本地优先的多账号原生桌面邮件客户端（Rust + GPUI） | [davidzhanghui/easymail](https://github.com/davidzhanghui/easymail) |
| **EasyBar** | **轻吧** | **macOS 划词工具条与十二合一桌面工作台（本仓库）** | **[davidzhanghui/easybar](https://github.com/davidzhanghui/easybar)** |
| **EasyLark** | 轻雀 | 纯本地块级文档编辑器，集成画板、草图、电子表格与多维表 | [davidzhanghui/easylark](https://github.com/davidzhanghui/easylark) |

---

## License

仅供学习交流与个人使用。
