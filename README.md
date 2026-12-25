<p align="center">
  <img src="docs/assets/app-icon.png" width="112" alt="EasyBar Logo">
</p>

<h1 align="center">EasyBar · 轻吧</h1>

<p align="center">
  A native macOS selection toolbar and 12-in-1 desktop Deck — select text, act immediately.<br>
  Pure Swift (AppKit + SwiftUI) + C metrics collector, built via SwiftPM with zero Xcode project dependency.
</p>

<p align="center">
  English | <a href="README_ZH.md">简体中文</a> ·
  <a href="https://davidzhanghui.github.io/easybar/">Landing Page</a> ·
  <a href="https://github.com/davidzhanghui/easybar/releases">Releases</a>
</p>

<p align="center">
  <img src="docs/screenshots/bar-default.png" width="420" alt="Floating Bar (Light)">
  <img src="docs/screenshots/bar-more-dark.png" width="420" alt="Floating Bar &amp; More Panel (Dark)"><br>
  <img src="docs/screenshots/translate-result.png" width="520" alt="Multi-Provider Parallel AI Translation">
</p>

<p align="center">
  <a href="docs/assets/easybar-promo.mp4"><img src="docs/assets/promo-poster.png" width="720" alt="EasyBar Promo Video"></a><br>
  <a href="docs/assets/easybar-promo.mp4">▶ Watch the 48s Promo Video</a> · <sub>Select-to-Pop · 14-Type Smart Capsule · Local Privacy Guard · Parallel AI Translation · 12-Module Deck · Pure Swift</sub>
</p>

---

## Why EasyBar

- **Zero-Friction Selection (`⌃⌥B`)**: Drag or double-click any text and a non-activating `NSPanel` bar pops right above your selection without stealing focus or clearing your highlight — now with enhanced arrow-key navigation.
- **Smart Context Capsule**: Automatically detects **14 content types** (URL, email, arithmetic expression, Unix timestamp, JSON, Base64, URL-encoding, HEX/RGB/HSL color, file path, phone, address, date, currency, unit) and puts the one-click action on the far left.
- **Privacy Guard Before AI**: Detects phone numbers, ID cards, bank cards, emails, API keys, private keys, and internal IPs locally before outbound requests — ask, auto-mask with reversible `⟦KIND_n⟧` placeholders, or bypass for local models (Ollama).
- **12-in-1 Modular Deck (`⌃⌥D`)**: Work, Media, System, and Devices organized in a single window (`Today`, `Clipboard`, `Agent Manager`, `Screenshot`, `Recording`, `Monitor`, `VPS Monitor`, `Startup`, `Maintenance`, `Mac Check`, `Print`, `TV Remote`), with **Deck quick find** and a **collapsible sidebar**. Disabled modules leave no sidebar entry, register no hotkeys, and run zero background tasks.
- **Pure Native & Violet Design Tokens**: `LSUIElement` menu-bar-only app written in Swift (`AppKit` + `SwiftUI`) with a lightweight C collector (`Sources/CMetrics`). Idle CPU stays near `0%`, styled with cool-gray surfaces (`#F7F8FC` / `#15161C`) and violet accents (`#5545CF` / `#A99AFF`) matching the app icon, plus polished English localization (v3.9.6).

---

## Architecture

```mermaid
flowchart TD
    A["CGEventTap Global Listener<br/>(Mouse Drag / Double-Click / Shift+Arrows)"] --> B{"Selection Gesture<br/>or ⌃⌥B Hotkey?"}
    B -->|No| Z["Ignore"]
    B -->|Yes| C["SelectionService.fetch<br/>(0.25s AX API → Transient ⌘C Fallback)"]
    C --> D["ContextDetector<br/>(14 Context Kinds)"]
    D --> E["FloatingBarController<br/>(NSPanel Non-Activating Capsule + 4-Col More)"]
    E -->|AI Translate| F["SensitiveGuard<br/>(Local Regex & Reversible Placeholders)"]
    F --> G["TranslationPanel + LLMClient<br/>(Parallel OpenAI-Compatible SSE + Follow-up)"]
    E -->|Add to To-Do / Print / TV / Custom| H["ModuleRegistry<br/>(Work / Media / System / Devices)"]
    H --> I["DeckController (⌃⌥D)<br/>Single-Window 12-Module Suite"]
```

---

## Features & 12-Module Deck

Modules are grouped into **Work / Media / System / Devices** and toggled individually in **Settings → Modules** (`Sources/PopBarCore/ConfigMigration.swift`):

| Group | Module | Default | Key Capabilities |
|---|---|---|---|
| **Work** | **Today** (`⌃⌥T`) | On | One Markdown file per day, auto-carryover, pinnable desktop window, Pomodoro timer, optional two-way Reminders & Calendar sync |
| **Work** | **Clipboard** (`⌥⌘V`) | On | Opt-in memory-only history (up to 10 items, pinnable) with enhanced filters, quick picker (`⌘1–9`, Return to paste), and automatic skipping of concealed/password entries |
| **Work** | **Agent Manager** | On | Manage versions, updates, restarts, and live processes for Claude Code/Desktop, Codex CLI/Desktop, Command Code, OpenCode, Pi, DeepSeek Harness, and Antigravity |
| **Media** | **Screenshot** (`⌃⌥P`) | On | Instant freeze, window snapping, 8× pixel magnifier (`C` copies HEX), selectable/resizable annotations, native emoji stickers & WeChat-style floating style bar, screen pinning, offline Vision OCR, scrolling capture (up to 20,000 px), plus one-click history cleanup & popup preview |
| **Media** | **Recording** (`⌃⌥R`) | On | Region / follow-window / full-screen capture (`SCRecordingOutput`), countdown, pause/resume, markers, click ripples, camera PiP, watermark, unified MP4/MOV/GIF export, plus one-click history cleanup, popup preview & hardened privacy/lifecycle |
| **System** | **Monitor** | On | Health score, per-core CPU/GPU/Memory/Disk/Network/Thermal telemetry (`CMetrics`), macOS-aligned battery health, NVMe SSD SMART wear & TBW, app-grouped searchable process table & launch-chain inspector; samples only while open |
| **System** | **VPS Monitor** | On | Auto-imports `~/.ssh/config` hosts; checks CPU/mem/disk, SSH/fail2ban/firewall/patching/Xray status, generates VLESS links with E2E 204 & download speed tests |
| **System** | **Startup** | Off | Unified view of Login Items, `SMAppService`/BTM services, and LaunchAgents/LaunchDaemons; toggle user agents or clean broken plists to Trash |
| **System** | **Maintenance** | Off | Flush DNS, thin local Time Machine snapshots, rebuild Spotlight index, tidy Launch Services, reset Quick Look, restart Finder/Dock/audio, clear font cache |
| **System** | **Mac Check** | Off | Offline hardware diagnostics, NVMe SMART wear check, MDM enrollment risk audit, interactive display/camera/mic/keyboard tests, and full-detail Markdown report export |
| **Devices** | **Print** (`⌃⌥O`) | Off | Direct macOS CUPS (`libcups`) integration: 6 tabs, ink alerts, batch PDF/Image/Office printing, Quick Look preview, page-thumbnail selection, and toolbar **Print Selection** |
| **Devices** | **TV Remote** (`⌃⌥V`) | Off | ADB-over-TCP control for LAN Android TVs (requires `brew install android-platform-tools`), D-pad/media/volume, drag-to-install `.apk`, live screen grab, and toolbar **Open on TV** |

---

## Floating Bar Actions & Shortcuts

`[Smart Capsule] │ Primary Buttons (default 5) │ ··· (4-Column More Panel)`

- **Primary**: Copy, AI Translate, Search (Google / Baidu / Bing / DuckDuckGo), Speak (`AVSpeechSynthesizer`), Add to To-Do.
- **More Panel**: Cut, Upper/Lower Case (in-place replace), Word Count, Offline QR Code, Mask Sensitive Info, Dev Toolbox (HTML/Unicode escape, SHA256/MD5, JWT decode, JSON format), Print Selection, Open on TV, and custom URL / Shell (`stdin` + `POPBAR_*` env vars) / Shortcuts extensions.
- **Keyboard Mode**: Press `⌃⌥B` to summon; `←`/`→` moves highlight, `Enter` executes, `Esc` closes (30s auto-timeout).
- **Per-App Rules**: Preset disable rules for `1Password`, `Bitwarden`, `Keychain Access`, `Screen Sharing`, and `Windows App`.

---

## Quick Start & Installation

### Option 1: Download DMG (macOS 15+)

1. Download **`EasyBar-3.10.1-arm64.dmg`** (or matching architecture) from [GitHub Releases](https://github.com/davidzhanghui/easybar/releases).
2. Drag `EasyBar.app` into `/Applications`.
3. Since release DMGs are not Apple-notarized, run once if Gatekeeper warns:
   ```bash
   xattr -cr /Applications/EasyBar.app
   ```
4. Launch `EasyBar` from Applications (menu bar icon only, no Dock icon) and grant **Accessibility** (and **Screen Recording** when using Screenshot/OCR/Recording).

### Option 2: Build from Source (SwiftPM)

```bash
git clone https://github.com/davidzhanghui/easybar.git
cd easybar
./build.sh            # release build → build.noindex/EasyBar.app + build/EasyBar-3.10.1-arm64.dmg
./build.sh --debug    # debug build without DMG
./tests/run.sh        # swift test + static checks (activation, Shell isolation, punctuation)
```

> **Config & Backup**: Settings and app data are stored locally in `~/Library/Application Support/EasyBar/` (`config.json` uses 0600 permissions and hot-reloads on save). You can create or restore full `.tar.gz` backups anytime in the refined **Settings → General → Data & Backup** panel (v3.9.6).

---

## Project Structure

```text
easybar/
├── Package.swift                     # SwiftPM targets: CMetrics / PopBarCore / PopBarPlatform / PopBarDesign / PopBarKit / PopBarApp / PopBarShot
├── Sources/
│   ├── CMetrics/                     # C telemetry collector (IOReport / IOKit / libproc / NVMe SMART)
│   ├── PopBarCore/                   # Pure Swift logic (Shell, KeyCombo, ContextDetector, ConfigMigration, L10n, UpdateCore)
│   ├── PopBarPlatform/               # Carbon HotKeyCenter, AXSupport, PasteboardSnapshot, ScreenPlacement
│   ├── PopBarDesign/                 # Theme.swift tokens, DS components, Lucide icon palette
│   ├── PopBarKit/                    # FloatingBar, SelectionMonitor/Service, SensitiveGuard, TranslationPanel, Deck & 12 modules
│   ├── PopBarApp/                    # Main executable entry point
│   └── PopBarShot/                   # Offscreen screenshot generator
├── tests/                            # XCTest suites (PopBarCoreTests / PopBarPlatformTests / PopBarKitTests) & run.sh
├── docs/                             # Bilingual landing page (docs/index.html), assets/ (icon, promo MP4, 3-ratio covers), screenshots/
├── icon/                             # App icon vector script & iconset
├── Resources/AppIcon.icns
├── build.sh / restart.sh / Info.plist / wrangler.toml
└── .github/workflows/                # ci.yml & release.yml
```

---

## Easy Series · [「轻」系列工具家族](https://easy-series.zkf15138.workers.dev/)

| App | Chinese Name | Description | Repository |
|---|---|---|---|
| **EasyLib** | 轻阅 | Zero-dependency native iOS/iPadOS e-book reader & AI reading companion | [davidzhanghui/easylib](https://github.com/davidzhanghui/easylib) |
| **EasyBook** | 轻书 | 42 classics, 777 question-driven deep book teardowns (static HTML) | [davidzhanghui/easybook](https://github.com/davidzhanghui/easybook) |
| **EasyGame** | 轻游 | 31 zero-dependency classic mini-games (Web & Tauri v2 desktop) | [davidzhanghui/easygame](https://github.com/davidzhanghui/easygame) |
| **EasyMail** | 轻邮 | Local-first multi-account macOS mail client (Rust + GPUI) | [davidzhanghui/easymail](https://github.com/davidzhanghui/easymail) |
| **EasyBar** | **轻吧** | **macOS selection toolbar & 12-in-1 desktop Deck (this repo)** | **[davidzhanghui/easybar](https://github.com/davidzhanghui/easybar)** |
| **EasyLark** | 轻雀 | Local-first block document editor with whiteboard, sketch, sheets & base | [davidzhanghui/easylark](https://github.com/davidzhanghui/easylark) |

---

## License

For learning and personal use. See repository notices for details.
