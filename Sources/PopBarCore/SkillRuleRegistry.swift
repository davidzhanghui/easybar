import Foundation

// MARK: - 核心枚举与规则模型

/// 纳入 Skill 管理的 AI Coding Agent（8 家：主流 6 家 + 本机常用 Command Code / Pi）
public enum SkillAgent: String, CaseIterable, Identifiable, Codable, Sendable {
    case claudeCode = "claude-code"
    case codex = "codex"
    case cursor = "cursor"
    case antigravity = "antigravity"
    case openCode = "opencode"
    case devin = "devin"
    case commandCode = "command-code"
    case pi = "pi"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claudeCode: return "Claude Code"
        case .codex: return "Codex"
        case .cursor: return "Cursor"
        case .antigravity: return "Antigravity"
        case .openCode: return "OpenCode"
        case .devin: return "Devin"
        case .commandCode: return "Command Code"
        case .pi: return "Pi"
        }
    }

    public var shortName: String {
        switch self {
        case .claudeCode: return "Claude"
        case .codex: return "Codex"
        case .cursor: return "Cursor"
        case .antigravity: return "AGY"
        case .openCode: return "OpenCode"
        case .devin: return "Devin"
        case .commandCode: return "CmdCode"
        case .pi: return "Pi"
        }
    }

    /// 该 Agent 的原生全局可写 Skill 目录（相对 homeDir）
    public var nativeGlobalSkillsRelativePath: String {
        switch self {
        case .claudeCode: return ".claude/skills"
        case .codex: return ".agents/skills"
        case .cursor: return ".cursor/skills"
        case .antigravity: return ".gemini/config/skills"
        case .openCode: return ".config/opencode/skills"
        case .devin: return ".config/devin/skills"
        case .commandCode: return ".commandcode/skills"
        case .pi: return ".pi/agent/skills"
        }
    }

    /// 用于探测该 Agent 是否已在本机初始化配置目录（相对 homeDir）
    public var detectionRelativePaths: [String] {
        switch self {
        case .claudeCode: return [".claude"]
        case .codex: return [".codex"]
        case .cursor: return [".cursor"]
        case .antigravity: return [".gemini/antigravity", ".gemini/config"]
        case .openCode: return [".config/opencode"]
        case .devin: return [".config/devin", ".local/share/devin"]
        case .commandCode: return [".commandcode"]
        case .pi: return [".pi"]
        }
    }

    /// 是否原生自动读取跨 Agent 公共池 `~/.agents/skills`
    public var readsSharedAgentsPoolNatively: Bool {
        switch self {
        case .claudeCode, .commandCode, .pi:
            return false
        case .codex, .cursor, .antigravity, .openCode, .devin:
            return true
        }
    }

    /// 是否支持按单个 Skill ID / 路径在配置文件中禁用
    public var supportsNativeSingleDisable: Bool {
        switch self {
        case .codex, .claudeCode, .openCode, .antigravity:
            return true
        case .cursor, .devin, .commandCode, .pi:
            return false
        }
    }

    /// 单个 Skill 禁用能力简述
    public var singleDisableHint: String {
        switch self {
        case .codex:
            return L10n.t("支持通过 ~/.codex/config.toml 的 [[skills.config]] 按路径或名称禁用",
                          "Supports per-skill disable via [[skills.config]] in ~/.codex/config.toml")
        case .claudeCode:
            return L10n.t("支持通过 ~/.claude/settings.json 的 permissions.deny 禁用",
                          "Supports per-skill disable via permissions.deny in ~/.claude/settings.json")
        case .openCode:
            return L10n.t("支持通过 opencode.json(c) 的 skill 权限规则禁用",
                          "Supports per-skill disable via skill permission rules in opencode.json(c)")
        case .antigravity:
            return L10n.t("仅 skills.json 显式挂载的目录支持 exclude；全局自动发现目录暂无原生黑名单",
                          "Only entries declared in skills.json support exclude; auto-discovered global paths have no native deny list")
        case .cursor:
            return L10n.t("无原生单条配置黑名单；可通过删软链、迁至私有或关闭第三方导入控制",
                          "No native per-skill config deny list; remove symlinks, move to private, or toggle third-party imports")
        case .devin:
            return L10n.t("无原生单条配置黑名单；可通过 read_config_from 按来源工具整类关闭",
                          "No native per-skill config deny list; use read_config_from to toggle import sources")
        case .commandCode, .pi:
            return L10n.t("无原生配置文件黑名单；可通过移除软链接或卸载控制",
                          "No native config deny list; manage by removing symlinks or uninstalling")
        }
    }
}

/// Skill 扫描来源类别
public enum SkillSourceCategory: String, Codable, Sendable {
    case projectNative
    case projectShared
    case projectCompat
    case userNative
    case userShared
    case userCompat
    case declared
    case plugin
    case systemBuiltin

    public var label: String {
        switch self {
        case .projectNative: return L10n.t("项目原生", "Project Native")
        case .projectShared: return L10n.t("项目公共", "Project Shared")
        case .projectCompat: return L10n.t("项目兼容", "Project Compat")
        case .userNative: return L10n.t("全局私有", "Global Private")
        case .userShared: return L10n.t("公共池", "Shared Pool")
        case .userCompat: return L10n.t("兼容导入", "Compat Import")
        case .declared: return L10n.t("配置挂载", "Declared")
        case .plugin: return L10n.t("插件", "Plugin")
        case .systemBuiltin: return L10n.t("系统内置", "Built-in")
        }
    }

    public var isProjectScoped: Bool {
        switch self {
        case .projectNative, .projectShared, .projectCompat:
            return true
        default:
            return false
        }
    }
}

/// 单个扫描根目录描述（按 priority 升序，数字越小优先级越高）
public struct SkillScanRoot: Equatable, Sendable {
    public let path: String
    public let category: SkillSourceCategory
    public let priority: Int
    public let isReadOnly: Bool
    public let label: String
    public let supportsRootMarkdown: Bool
    public let excludePatterns: [String]
    public let includeOnlyPatterns: [String]?
    public let configEntryPath: String?

    public init(
        path: String,
        category: SkillSourceCategory,
        priority: Int,
        isReadOnly: Bool = false,
        label: String,
        supportsRootMarkdown: Bool = false,
        excludePatterns: [String] = [],
        includeOnlyPatterns: [String]? = nil,
        configEntryPath: String? = nil
    ) {
        self.path = path
        self.category = category
        self.priority = priority
        self.isReadOnly = isReadOnly
        self.label = label
        self.supportsRootMarkdown = supportsRootMarkdown
        self.excludePatterns = excludePatterns
        self.includeOnlyPatterns = includeOnlyPatterns
        self.configEntryPath = configEntryPath
    }
}

/// 单项跨 Agent 导入开关状态
public struct CrossAgentImportItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let toolKey: String
    public let label: String
    public let enabled: Bool
    public let canToggle: Bool
    public let configPath: String?
    public let note: String

    public init(
        id: String,
        toolKey: String,
        label: String,
        enabled: Bool,
        canToggle: Bool,
        configPath: String?,
        note: String
    ) {
        self.id = id
        self.toolKey = toolKey
        self.label = label
        self.enabled = enabled
        self.canToggle = canToggle
        self.configPath = configPath
        self.note = note
    }
}

/// 某个 Agent 的跨 Agent 导入总览
public struct CrossAgentImportStatus: Equatable, Sendable {
    public let agent: SkillAgent
    public let readsOtherAgents: Bool
    public let summary: String
    public let configPath: String?
    public let configFileExists: Bool
    public let items: [CrossAgentImportItem]

    public init(
        agent: SkillAgent,
        readsOtherAgents: Bool,
        summary: String,
        configPath: String?,
        configFileExists: Bool = false,
        items: [CrossAgentImportItem]
    ) {
        self.agent = agent
        self.readsOtherAgents = readsOtherAgents
        self.summary = summary
        self.configPath = configPath
        self.configFileExists = configFileExists
        self.items = items
    }
}

/// 某 Agent 从配置文件读取出的禁用规则
public struct AgentDisabledRules: Equatable, Sendable {
    public let disabledSkillNames: Set<String>
    public let disabledSkillMDPaths: Set<String>
    public let disabledReasons: [String: String]
    public let bundledDisabled: Bool
    /// 针对 OpenCode 这类“顺序评估、最后一条命中生效”的通配规则
    public let orderedSkillRules: [(pattern: String, allow: Bool)]

    public init(
        disabledSkillNames: Set<String> = [],
        disabledSkillMDPaths: Set<String> = [],
        disabledReasons: [String: String] = [:],
        bundledDisabled: Bool = false,
        orderedSkillRules: [(pattern: String, allow: Bool)] = []
    ) {
        self.disabledSkillNames = disabledSkillNames
        self.disabledSkillMDPaths = disabledSkillMDPaths
        self.disabledReasons = disabledReasons
        self.bundledDisabled = bundledDisabled
        self.orderedSkillRules = orderedSkillRules
    }

    public static func == (lhs: AgentDisabledRules, rhs: AgentDisabledRules) -> Bool {
        guard lhs.disabledSkillNames == rhs.disabledSkillNames,
              lhs.disabledSkillMDPaths == rhs.disabledSkillMDPaths,
              lhs.disabledReasons == rhs.disabledReasons,
              lhs.bundledDisabled == rhs.bundledDisabled,
              lhs.orderedSkillRules.count == rhs.orderedSkillRules.count
        else { return false }
        for (a, b) in zip(lhs.orderedSkillRules, rhs.orderedSkillRules) {
            if a.pattern != b.pattern || a.allow != b.allow { return false }
        }
        return true
    }

    /// 判断给定 skillID 与 SKILL.md 路径是否被该 Agent 配置禁用
    public func isDisabled(skillID: String, skillMDPath: String, category: SkillSourceCategory) -> Bool {
        if category == .systemBuiltin && bundledDisabled { return true }
        let normalizedPath = URL(fileURLWithPath: skillMDPath).standardizedFileURL.path
        if disabledSkillMDPaths.contains(normalizedPath) { return true }
        let resolvedPath = URL(fileURLWithPath: skillMDPath).resolvingSymlinksInPath().standardizedFileURL.path
        if disabledSkillMDPaths.contains(resolvedPath) { return true }
        if disabledSkillNames.contains(skillID) || disabledSkillNames.contains("*") { return true }
        if !orderedSkillRules.isEmpty {
            var allowed = true
            var matched = false
            for rule in orderedSkillRules {
                if Self.matchesWildcard(pattern: rule.pattern, value: skillID) {
                    allowed = rule.allow
                    matched = true
                }
            }
            if matched && !allowed { return true }
        }
        return false
    }

    static func matchesWildcard(pattern: String, value: String) -> Bool {
        if pattern == "*" { return true }
        if !pattern.contains("*") { return pattern == value }
        let escaped = NSRegularExpression.escapedPattern(for: pattern)
            .replacingOccurrences(of: "\\*", with: ".*")
        guard let regex = try? NSRegularExpression(pattern: "^" + escaped + "$") else { return false }
        let range = NSRange(location: 0, length: value.utf16.count)
        return regex.firstMatch(in: value, options: [], range: range) != nil
    }
}

// MARK: - 规则注册表

public enum SkillRuleRegistry {
    /// 常见单 Agent 专属 Skill（若出现在 `~/.agents/skills` 公共池则提示可能污染其他 Agent）
    public static let knownToolSpecificSkills: [String: SkillAgent] = [
        "update-cursor-settings": .cursor,
        "update-cli-config": .cursor,
        "review-bugbot": .cursor,
        "create-subagent": .cursor,
        "statusline": .cursor,
        "split-to-prs": .cursor,
        "autopilot": .cursor,
        "automate": .cursor,
        "create-rule": .cursor,
        "create-hook": .cursor,
        "migrate-to-skills": .cursor,
        "rename-chat": .cursor,
        "deploy-with-vercel": .cursor,
        "origin": .cursor,
        "new-repo": .cursor,
    ]

    /// 探测本机已初始化的 Agent 集合
    public static func detectInstalledAgents(homeDir: URL, fileManager: FileManager = .default) -> Set<SkillAgent> {
        var out: Set<SkillAgent> = []
        for agent in SkillAgent.allCases {
            for rel in agent.detectionRelativePaths {
                let p = homeDir.appendingPathComponent(rel).path
                if fileManager.fileExists(atPath: p) {
                    out.insert(agent)
                    break
                }
            }
        }
        return out
    }

    /// 公共池路径 `~/.agents/skills`
    public static func sharedPoolURL(homeDir: URL) -> URL {
        homeDir.appendingPathComponent(".agents/skills").standardizedFileURL
    }

    /// Cursor 用户 settings.json 路径
    public static func cursorSettingsURL(homeDir: URL) -> URL {
        homeDir.appendingPathComponent("Library/Application Support/Cursor/User/settings.json")
    }

    /// 返回指定 Agent 的所有扫描根（按优先级从高到低排列）
    public static func scanRoots(
        for agent: SkillAgent,
        homeDir: URL,
        projectDir: URL? = nil,
        fileManager: FileManager = .default
    ) -> [SkillScanRoot] {
        var roots: [SkillScanRoot] = []
        var prio = 1

        func add(
            _ path: String,
            _ category: SkillSourceCategory,
            isReadOnly: Bool = false,
            label: String,
            supportsRootMarkdown: Bool = false,
            exclude: [String] = [],
            includeOnly: [String]? = nil,
            configEntryPath: String? = nil
        ) {
            roots.append(SkillScanRoot(
                path: URL(fileURLWithPath: path).standardizedFileURL.path,
                category: category,
                priority: prio,
                isReadOnly: isReadOnly,
                label: label,
                supportsRootMarkdown: supportsRootMarkdown,
                excludePatterns: exclude,
                includeOnlyPatterns: includeOnly,
                configEntryPath: configEntryPath
            ))
            prio += 1
        }

        let sharedPath = sharedPoolURL(homeDir: homeDir).path
        let claudeGlobal = homeDir.appendingPathComponent(".claude/skills").path
        let codexGlobal = homeDir.appendingPathComponent(".codex/skills").path
        let cursorGlobal = homeDir.appendingPathComponent(".cursor/skills").path

        switch agent {
        case .claudeCode:
            if let projectDir {
                add(projectDir.appendingPathComponent(".claude/skills").path, .projectNative, label: ".claude/skills")
            }
            add(claudeGlobal, .userNative, label: "~/.claude/skills")
            for p in discoverClaudePluginSkillDirs(homeDir: homeDir, fileManager: fileManager) {
                add(p, .plugin, isReadOnly: true, label: L10n.t("Claude 插件", "Claude Plugin"))
            }

        case .codex:
            if let projectDir {
                add(projectDir.appendingPathComponent(".agents/skills").path, .projectShared, label: ".agents/skills")
                add(projectDir.appendingPathComponent(".codex/skills").path, .projectNative, label: ".codex/skills")
            }
            add(sharedPath, .userShared, label: "~/.agents/skills")
            add("/etc/codex/skills", .systemBuiltin, isReadOnly: true, label: "/etc/codex/skills")
            add(homeDir.appendingPathComponent(".codex/skills/.system").path, .systemBuiltin, isReadOnly: true, label: "~/.codex/skills/.system")
            for p in discoverCodexPluginSkillDirs(homeDir: homeDir, fileManager: fileManager) {
                add(p, .plugin, isReadOnly: true, label: L10n.t("Codex 插件", "Codex Plugin"))
            }

        case .cursor:
            let thirdPartyEnabled = readCursorIncludeThirdParty(homeDir: homeDir)
            if let projectDir {
                add(projectDir.appendingPathComponent(".cursor/skills").path, .projectNative, label: ".cursor/skills")
                add(projectDir.appendingPathComponent(".agents/skills").path, .projectShared, label: ".agents/skills")
                if thirdPartyEnabled {
                    add(projectDir.appendingPathComponent(".claude/skills").path, .projectCompat, label: ".claude/skills")
                    add(projectDir.appendingPathComponent(".codex/skills").path, .projectCompat, label: ".codex/skills")
                }
            }
            add(cursorGlobal, .userNative, label: "~/.cursor/skills")
            add(sharedPath, .userShared, label: "~/.agents/skills")
            if thirdPartyEnabled {
                add(claudeGlobal, .userCompat, label: "~/.claude/skills")
                add(codexGlobal, .userCompat, label: "~/.codex/skills")
            }
            add(homeDir.appendingPathComponent(".cursor/skills-cursor").path, .systemBuiltin, isReadOnly: true, label: "~/.cursor/skills-cursor")

        case .antigravity:
            if let projectDir {
                for rel in [".agents", ".agent", "_agents", "_agent"] {
                    add(projectDir.appendingPathComponent("\(rel)/skills").path, .projectShared, label: "\(rel)/skills")
                }
                let projManifest = projectDir.appendingPathComponent(".agents/skills.json")
                for entry in readAntigravitySkillsJSONEntries(at: projManifest, homeDir: homeDir, baseDir: projectDir) {
                    add(entry.resolvedPath, .declared, label: "skills.json", exclude: entry.exclude, includeOnly: entry.includeOnly, configEntryPath: entry.rawPath)
                }
            }
            add(homeDir.appendingPathComponent(".gemini/config/skills").path, .userNative, label: "~/.gemini/config/skills")
            for p in discoverChildSkillDirs(under: homeDir.appendingPathComponent(".gemini/config/plugins"), fileManager: fileManager) {
                add(p, .plugin, isReadOnly: true, label: L10n.t("Antigravity 插件", "Antigravity Plugin"))
            }
            add(sharedPath, .userShared, label: "~/.agents/skills")
            add(homeDir.appendingPathComponent(".gemini/antigravity/builtin/skills").path, .systemBuiltin, isReadOnly: true, label: "builtin/skills")
            let globalManifest = homeDir.appendingPathComponent(".gemini/config/skills.json")
            for entry in readAntigravitySkillsJSONEntries(at: globalManifest, homeDir: homeDir, baseDir: homeDir) {
                add(entry.resolvedPath, .declared, label: "skills.json", exclude: entry.exclude, includeOnly: entry.includeOnly, configEntryPath: entry.rawPath)
            }

        case .openCode:
            // OpenCode 显式 skills 数组优先级最高
            let declared = readOpenCodeSkillPaths(homeDir: homeDir, projectDir: projectDir)
            for p in declared {
                add(p, .declared, label: "opencode.json", supportsRootMarkdown: true)
            }
            if let projectDir {
                add(projectDir.appendingPathComponent(".opencode/skills").path, .projectNative, label: ".opencode/skills", supportsRootMarkdown: true)
            }
            add(homeDir.appendingPathComponent(".config/opencode/skills").path, .userNative, label: "~/.config/opencode/skills", supportsRootMarkdown: true)
            if let projectDir {
                add(projectDir.appendingPathComponent(".agents/skills").path, .projectShared, label: ".agents/skills", supportsRootMarkdown: true)
            }
            add(sharedPath, .userShared, label: "~/.agents/skills", supportsRootMarkdown: true)
            if let projectDir {
                add(projectDir.appendingPathComponent(".claude/skills").path, .projectCompat, label: ".claude/skills", supportsRootMarkdown: true)
            }
            add(claudeGlobal, .userCompat, label: "~/.claude/skills", supportsRootMarkdown: true)

        case .devin:
            let flags = readDevinImportFlags(homeDir: homeDir, projectDir: projectDir)
            func enabled(_ key: String) -> Bool { flags[key] ?? true }
            if let projectDir {
                if enabled("agents_standard") {
                    add(projectDir.appendingPathComponent(".agents/skills").path, .projectShared, label: ".agents/skills")
                }
                add(projectDir.appendingPathComponent(".devin/skills").path, .projectNative, label: ".devin/skills")
                if enabled("copilot") {
                    add(projectDir.appendingPathComponent(".github/skills").path, .projectCompat, label: ".github/skills")
                }
                if enabled("claude") {
                    add(projectDir.appendingPathComponent(".claude/skills").path, .projectCompat, label: ".claude/skills")
                }
                add(projectDir.appendingPathComponent(".cognition/skills").path, .projectNative, label: ".cognition/skills")
                if enabled("windsurf") {
                    add(projectDir.appendingPathComponent(".windsurf/skills").path, .projectCompat, label: ".windsurf/skills")
                }
                if enabled("cursor") {
                    add(projectDir.appendingPathComponent(".cursor/skills").path, .projectCompat, label: ".cursor/skills")
                }
                if enabled("codex") {
                    add(projectDir.appendingPathComponent(".codex/skills").path, .projectCompat, label: ".codex/skills")
                }
                if enabled("windsurf") {
                    add(projectDir.appendingPathComponent(".codeium/skills").path, .projectCompat, label: ".codeium/skills")
                }
                if enabled("kiro") {
                    add(projectDir.appendingPathComponent(".kiro/skills").path, .projectCompat, label: ".kiro/skills")
                }
            }
            if enabled("agents_standard") {
                add(sharedPath, .userShared, label: "~/.agents/skills")
            }
            add(homeDir.appendingPathComponent(".config/devin/skills").path, .userNative, label: "~/.config/devin/skills")
            if enabled("windsurf") {
                for ch in ["windsurf", "windsurf-next", "windsurf-insiders"] {
                    add(homeDir.appendingPathComponent(".codeium/\(ch)/skills").path, .userCompat, label: "~/.codeium/\(ch)/skills")
                }
            }
            if enabled("kiro") {
                add(homeDir.appendingPathComponent(".kiro/skills").path, .userCompat, label: "~/.kiro/skills")
            }
            if enabled("claude") {
                add(claudeGlobal, .userCompat, label: "~/.claude/skills")
            }
            if enabled("cursor") {
                add(cursorGlobal, .userCompat, label: "~/.cursor/skills")
            }
            if enabled("codex") {
                add(codexGlobal, .userCompat, label: "~/.codex/skills")
            }
            for p in discoverDevinPluginSkillDirs(homeDir: homeDir, fileManager: fileManager) {
                add(p, .plugin, isReadOnly: true, label: L10n.t("Devin 插件", "Devin Plugin"))
            }

        case .commandCode:
            if let projectDir {
                add(projectDir.appendingPathComponent(".commandcode/skills").path, .projectNative, label: ".commandcode/skills")
            }
            add(homeDir.appendingPathComponent(".commandcode/skills").path, .userNative, label: "~/.commandcode/skills")

        case .pi:
            if let projectDir {
                add(projectDir.appendingPathComponent(".pi/skills").path, .projectNative, label: ".pi/skills")
            }
            add(homeDir.appendingPathComponent(".pi/agent/skills").path, .userNative, label: "~/.pi/agent/skills")
        }

        return roots
    }

    /// 读取指定 Agent 配置文件中的禁用规则
    public static func readDisabledRules(
        for agent: SkillAgent,
        homeDir: URL,
        projectDir: URL? = nil,
        fileManager: FileManager = .default
    ) -> AgentDisabledRules {
        switch agent {
        case .codex:
            return readCodexDisabledRules(homeDir: homeDir, projectDir: projectDir)
        case .claudeCode:
            return readClaudeDisabledRules(homeDir: homeDir, projectDir: projectDir)
        case .openCode:
            return readOpenCodeDisabledRules(homeDir: homeDir, projectDir: projectDir)
        default:
            return AgentDisabledRules()
        }
    }

    /// 读取指定 Agent 的跨 Agent 导入状态及可切换项
    public static func readCrossAgentImportStatus(
        for agent: SkillAgent,
        homeDir: URL,
        projectDir: URL? = nil,
        fileManager: FileManager = .default
    ) -> CrossAgentImportStatus {
        switch agent {
        case .claudeCode:
            let cfgPath = homeDir.appendingPathComponent(".claude/settings.json").path
            return CrossAgentImportStatus(
                agent: agent,
                readsOtherAgents: false,
                summary: L10n.t("原生不读取其他 Agent 或公共池 ~/.agents/skills，仅通过 ~/.claude/skills 软链接引入。",
                                "Does not natively read other agents or ~/.agents/skills; only loads skills linked into ~/.claude/skills."),
                configPath: cfgPath,
                configFileExists: fileManager.fileExists(atPath: cfgPath),
                items: []
            )
        case .codex:
            let cfgPath = homeDir.appendingPathComponent(".codex/config.toml").path
            return CrossAgentImportStatus(
                agent: agent,
                readsOtherAgents: true,
                summary: L10n.t("不读其他私有目录，但默认读取跨 Agent 公共池 ~/.agents/skills。",
                                "Does not read private directories of other agents, but natively scans ~/.agents/skills."),
                configPath: cfgPath,
                configFileExists: fileManager.fileExists(atPath: cfgPath),
                items: [
                    CrossAgentImportItem(
                        id: "codex.shared",
                        toolKey: "agents_standard",
                        label: "~/.agents/skills",
                        enabled: true,
                        canToggle: false,
                        configPath: cfgPath,
                        note: L10n.t("公共池固定扫描；可在 config.toml 按条禁用",
                                     "Always scanned; disable individual skills in config.toml")
                    )
                ]
            )
        case .cursor:
            let settingsPath = cursorSettingsURL(homeDir: homeDir).path
            let enabled = readCursorIncludeThirdParty(homeDir: homeDir)
            return CrossAgentImportStatus(
                agent: agent,
                readsOtherAgents: true,
                summary: L10n.t("默认扫描 ~/.agents/skills 与 .claude / .codex 兼容目录；可关闭第三方导入开关。",
                                "Scans ~/.agents/skills plus .claude/.codex compatibility paths; third-party import can be toggled."),
                configPath: settingsPath,
                configFileExists: fileManager.fileExists(atPath: settingsPath),
                items: [
                    CrossAgentImportItem(
                        id: "cursor.thirdParty",
                        toolKey: "includeThirdParty",
                        label: L10n.t("第三方 Skill 与配置（.claude / .codex）", "Third-party Skills (.claude / .codex)"),
                        enabled: enabled,
                        canToggle: true,
                        configPath: settingsPath,
                        note: L10n.t("对应 cursor.agent.includeThirdParty（不影响 ~/.agents/skills）",
                                     "Maps to cursor.agent.includeThirdParty (does not disable ~/.agents/skills)")
                    )
                ]
            )
        case .antigravity:
            let manifestURL = homeDir.appendingPathComponent(".gemini/config/skills.json")
            let claudePath = homeDir.appendingPathComponent(".claude/skills").standardizedFileURL.path
            let entries = readAntigravitySkillsJSONEntries(at: manifestURL, homeDir: homeDir, baseDir: homeDir)
            let mountsClaude = entries.contains { URL(fileURLWithPath: $0.resolvedPath).standardizedFileURL.path == claudePath }
            return CrossAgentImportStatus(
                agent: agent,
                readsOtherAgents: true,
                summary: L10n.t("自动扫描公共池 ~/.agents/skills；~/.claude/skills 仅在 skills.json 显式挂载时加载。",
                                "Automatically scans ~/.agents/skills; ~/.claude/skills loads only when declared in skills.json."),
                configPath: manifestURL.path,
                configFileExists: fileManager.fileExists(atPath: manifestURL.path),
                items: [
                    CrossAgentImportItem(
                        id: "agy.claudeMount",
                        toolKey: "claude",
                        label: L10n.t("挂载 ~/.claude/skills", "Mount ~/.claude/skills"),
                        enabled: mountsClaude,
                        canToggle: true,
                        configPath: manifestURL.path,
                        note: L10n.t("通过 ~/.gemini/config/skills.json 管理显式挂载",
                                     "Managed via ~/.gemini/config/skills.json")
                    )
                ]
            )
        case .openCode:
            let cfgPath = openCodePreferredConfigURL(homeDir: homeDir).path
            return CrossAgentImportStatus(
                agent: agent,
                readsOtherAgents: true,
                summary: L10n.t("默认自动读取 .claude/skills 与 .agents/skills；设环境变量 OPENCODE_DISABLE_CLAUDE_CODE_SKILLS=true 可关闭。",
                                "Reads .claude/skills and .agents/skills by default; set OPENCODE_DISABLE_CLAUDE_CODE_SKILLS=true to disable."),
                configPath: cfgPath,
                configFileExists: fileManager.fileExists(atPath: cfgPath),
                items: [
                    CrossAgentImportItem(
                        id: "opencode.claudeCompat",
                        toolKey: "claude_compat",
                        label: L10n.t("Claude / 公共池兼容扫描", "Claude / Shared Pool Compatibility"),
                        enabled: true,
                        canToggle: false,
                        configPath: nil,
                        note: "OPENCODE_DISABLE_CLAUDE_CODE_SKILLS=true"
                    )
                ]
            )
        case .devin:
            let cfgPath = homeDir.appendingPathComponent(".config/devin/config.json").path
            let flags = readDevinImportFlags(homeDir: homeDir, projectDir: projectDir)
            let keys: [(String, String)] = [
                ("agents_standard", "~/.agents/skills"),
                ("claude", "Claude Code (.claude)"),
                ("cursor", "Cursor (.cursor)"),
                ("codex", "Codex (.codex)"),
                ("windsurf", "Windsurf (.windsurf/.codeium)"),
                ("copilot", "GitHub Copilot (.github)"),
                ("kiro", "Kiro (.kiro)"),
                ("opencode", "OpenCode"),
                ("zed", "Zed"),
            ]
            let items = keys.map { (key, label) in
                CrossAgentImportItem(
                    id: "devin.\(key)",
                    toolKey: key,
                    label: label,
                    enabled: flags[key] ?? true,
                    canToggle: true,
                    configPath: cfgPath,
                    note: "read_config_from.\(key)"
                )
            }
            return CrossAgentImportStatus(
                agent: agent,
                readsOtherAgents: items.contains(where: \.enabled),
                summary: L10n.t("默认导入几乎所有主流 Agent 目录，可通过 ~/.config/devin/config.json 按项开关。",
                                "Imports most major agents by default; toggle each source in ~/.config/devin/config.json."),
                configPath: cfgPath,
                configFileExists: fileManager.fileExists(atPath: cfgPath),
                items: items
            )
        case .commandCode:
            return CrossAgentImportStatus(
                agent: agent,
                readsOtherAgents: false,
                summary: L10n.t("仅读取 ~/.commandcode/skills（通常通过软链接引用公共池）。",
                                "Only reads ~/.commandcode/skills (typically symlinked from ~/.agents/skills)."),
                configPath: nil,
                configFileExists: false,
                items: []
            )
        case .pi:
            return CrossAgentImportStatus(
                agent: agent,
                readsOtherAgents: false,
                summary: L10n.t("仅读取 ~/.pi/agent/skills（通常通过软链接引用公共池）。",
                                "Only reads ~/.pi/agent/skills (typically symlinked from ~/.agents/skills)."),
                configPath: nil,
                configFileExists: false,
                items: []
            )
        }
    }

    // MARK: - JSON / JSONC / TOML 解析辅助

    /// 剥离 JSONC 中的行注释、块注释与尾逗号（保留字符串字面量内容不变）
    public static func stripJSONC(_ raw: String) -> String {
        var out = ""
        out.reserveCapacity(raw.count)
        let chars = Array(raw)
        var i = 0
        let n = chars.count
        var inString = false
        while i < n {
            let c = chars[i]
            let next: Character? = (i + 1 < n) ? chars[i + 1] : nil
            if inString {
                out.append(c)
                if c == "\\" && next != nil {
                    out.append(chars[i + 1])
                    i += 2
                    continue
                }
                if c == "\"" { inString = false }
                i += 1
                continue
            }
            if c == "\"" {
                inString = true
                out.append(c)
                i += 1
                continue
            }
            if c == "/" && next == "/" {
                i += 2
                while i < n && chars[i] != "\n" { i += 1 }
                continue
            }
            if c == "/" && next == "*" {
                i += 2
                while i + 1 < n && !(chars[i] == "*" && chars[i + 1] == "/") { i += 1 }
                i += 2
                continue
            }
            out.append(c)
            i += 1
        }
        // 移除闭合括号 `}` / `]` 前的尾逗号（不在字符串内）
        let passChars = Array(out)
        var clean = ""
        clean.reserveCapacity(passChars.count)
        var j = 0
        inString = false
        while j < passChars.count {
            let c = passChars[j]
            if inString {
                clean.append(c)
                if c == "\\" && j + 1 < passChars.count {
                    clean.append(passChars[j + 1])
                    j += 2
                    continue
                }
                if c == "\"" { inString = false }
                j += 1
                continue
            }
            if c == "\"" {
                inString = true
                clean.append(c)
                j += 1
                continue
            }
            if c == "," {
                var k = j + 1
                while k < passChars.count && passChars[k].isWhitespace { k += 1 }
                if k < passChars.count && (passChars[k] == "}" || passChars[k] == "]") {
                    j += 1
                    continue
                }
            }
            clean.append(c)
            j += 1
        }
        return clean
    }

    static func readJSONDict(at url: URL, allowJSONC: Bool = false) -> [String: Any]? {
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let normalized = allowJSONC ? stripJSONC(raw) : raw
        guard let data = normalized.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return obj
    }

    static func resolveConfigPath(_ raw: String, homeDir: URL, baseDir: URL) -> String {
        if raw.hasPrefix("~/") {
            return homeDir.appendingPathComponent(String(raw.dropFirst(2))).standardizedFileURL.path
        }
        if raw == "~" {
            return homeDir.standardizedFileURL.path
        }
        if raw.hasPrefix("/") {
            return URL(fileURLWithPath: raw).standardizedFileURL.path
        }
        return baseDir.appendingPathComponent(raw).standardizedFileURL.path
    }

    static func openCodePreferredConfigURL(homeDir: URL) -> URL {
        let dir = homeDir.appendingPathComponent(".config/opencode")
        let jsonc = dir.appendingPathComponent("opencode.jsonc")
        if FileManager.default.fileExists(atPath: jsonc.path) { return jsonc }
        return dir.appendingPathComponent("opencode.json")
    }

    // MARK: - 私有配置读取实现

    private struct ManifestEntry {
        let rawPath: String
        let resolvedPath: String
        let exclude: [String]
        let includeOnly: [String]?
    }

    private static func readAntigravitySkillsJSONEntries(at url: URL, homeDir: URL, baseDir: URL) -> [ManifestEntry] {
        guard let json = readJSONDict(at: url),
              let arr = json["entries"] as? [[String: Any]]
        else { return [] }
        var out: [ManifestEntry] = []
        for item in arr {
            guard let rawPath = item["path"] as? String, !rawPath.isEmpty else { continue }
            let resolved = resolveConfigPath(rawPath, homeDir: homeDir, baseDir: baseDir)
            let exclude = item["exclude"] as? [String] ?? []
            let includeOnly = item["include_only"] as? [String]
            out.append(ManifestEntry(rawPath: rawPath, resolvedPath: resolved, exclude: exclude, includeOnly: includeOnly))
        }
        return out
    }

    private static func readCursorIncludeThirdParty(homeDir: URL) -> Bool {
        let url = cursorSettingsURL(homeDir: homeDir)
        guard let json = readJSONDict(at: url, allowJSONC: true) else { return true }
        return (json["cursor.agent.includeThirdParty"] as? Bool) ?? true
    }

    private static func readDevinImportFlags(homeDir: URL, projectDir: URL?) -> [String: Bool] {
        var flags: [String: Bool] = [:]
        let globalURL = homeDir.appendingPathComponent(".config/devin/config.json")
        if let json = readJSONDict(at: globalURL), let map = json["read_config_from"] as? [String: Any] {
            for (k, v) in map {
                if let b = v as? Bool { flags[k] = b }
            }
        }
        if let projectDir {
            let projURL = projectDir.appendingPathComponent(".devin/config.json")
            if let json = readJSONDict(at: projURL), let map = json["read_config_from"] as? [String: Any] {
                for (k, v) in map {
                    if let b = v as? Bool { flags[k] = b }
                }
            }
        }
        return flags
    }

    private static func readOpenCodeSkillPaths(homeDir: URL, projectDir: URL?) -> [String] {
        var urls: [(URL, URL)] = []
        let ocDir = homeDir.appendingPathComponent(".config/opencode")
        urls.append((ocDir.appendingPathComponent("opencode.json"), homeDir))
        urls.append((ocDir.appendingPathComponent("opencode.jsonc"), homeDir))
        if let projectDir {
            urls.append((projectDir.appendingPathComponent("opencode.json"), projectDir))
            urls.append((projectDir.appendingPathComponent("opencode.jsonc"), projectDir))
        }
        var out: [String] = []
        for (url, baseDir) in urls {
            guard let json = readJSONDict(at: url, allowJSONC: true),
                  let skills = json["skills"] as? [String]
            else { continue }
            for raw in skills where !raw.hasPrefix("http://") && !raw.hasPrefix("https://") {
                let resolved = resolveConfigPath(raw, homeDir: homeDir, baseDir: baseDir)
                if !out.contains(resolved) { out.append(resolved) }
            }
        }
        return out
    }

    private static func readCodexDisabledRules(homeDir: URL, projectDir: URL?) -> AgentDisabledRules {
        var names: Set<String> = []
        var paths: Set<String> = []
        var reasons: [String: String] = [:]
        var bundledDisabled = false

        var files: [URL] = [homeDir.appendingPathComponent(".codex/config.toml")]
        if let projectDir {
            files.append(projectDir.appendingPathComponent(".codex/config.toml"))
        }

        // 依次解析，后者（或文件内靠后的条目）覆盖前者
        var nameState: [String: Bool] = [:]
        var pathState: [String: Bool] = [:]

        for url in files {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            enum Section { case none, skillsConfig, skillsBundled }
            var section: Section = .none
            var curName: String?
            var curPath: String?
            var curEnabled: Bool?

            func flush() {
                if section == .skillsConfig, let en = curEnabled {
                    if let n = curName, !n.isEmpty { nameState[n] = en }
                    if let p = curPath, !p.isEmpty {
                        let norm = URL(fileURLWithPath: p).standardizedFileURL.path
                        pathState[norm] = en
                    }
                }
                curName = nil
                curPath = nil
                curEnabled = nil
            }

            for rawLine in text.splitlinesPreservingEmpty() {
                let line = stripTOMLComment(rawLine).trimmingCharacters(in: .whitespaces)
                if line.isEmpty { continue }
                if line.hasPrefix("[[") && line.hasSuffix("]]") {
                    flush()
                    let header = line.dropFirst(2).dropLast(2).trimmingCharacters(in: .whitespaces)
                    section = (header == "skills.config") ? .skillsConfig : .none
                    continue
                }
                if line.hasPrefix("[") && line.hasSuffix("]") {
                    flush()
                    let header = line.dropFirst().dropLast().trimmingCharacters(in: .whitespaces)
                    section = (header == "skills.bundled") ? .skillsBundled : .none
                    continue
                }
                guard let eq = line.firstIndex(of: "=") else { continue }
                let key = line[..<eq].trimmingCharacters(in: .whitespaces)
                let val = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                if section == .skillsConfig {
                    if key == "name" { curName = unquoteTOML(val) }
                    if key == "path" { curPath = unquoteTOML(val) }
                    if key == "enabled" { curEnabled = (val == "true") ? true : (val == "false" ? false : nil) }
                } else if section == .skillsBundled && key == "enabled" {
                    if val == "false" { bundledDisabled = true }
                    else if val == "true" { bundledDisabled = false }
                }
            }
            flush()
        }

        for (n, en) in nameState where !en {
            names.insert(n)
            reasons[n] = "config.toml [[skills.config]]"
        }
        for (p, en) in pathState where !en {
            paths.insert(p)
            reasons[p] = "config.toml [[skills.config]]"
        }
        return AgentDisabledRules(
            disabledSkillNames: names,
            disabledSkillMDPaths: paths,
            disabledReasons: reasons,
            bundledDisabled: bundledDisabled
        )
    }

    private static func readClaudeDisabledRules(homeDir: URL, projectDir: URL?) -> AgentDisabledRules {
        var names: Set<String> = []
        var reasons: [String: String] = [:]
        var files: [URL] = [homeDir.appendingPathComponent(".claude/settings.json")]
        if let projectDir {
            files.append(projectDir.appendingPathComponent(".claude/settings.json"))
            files.append(projectDir.appendingPathComponent(".claude/settings.local.json"))
        }
        for url in files {
            guard let json = readJSONDict(at: url) else { continue }
            if let perms = json["permissions"] as? [String: Any],
               let deny = perms["deny"] as? [String] {
                for entry in deny {
                    let trimmed = entry.trimmingCharacters(in: .whitespaces)
                    if trimmed == "Skill" {
                        names.insert("*")
                        reasons["*"] = "settings.json permissions.deny"
                    } else if trimmed.hasPrefix("Skill(") && trimmed.hasSuffix(")") {
                        let inner = String(trimmed.dropFirst(6).dropLast()).trimmingCharacters(in: .whitespaces)
                        if !inner.isEmpty {
                            names.insert(inner)
                            reasons[inner] = "settings.json permissions.deny"
                        }
                    }
                }
            }
            if let overrides = json["skillOverrides"] as? [String: Any] {
                for (k, v) in overrides {
                    if let b = v as? Bool, !b {
                        names.insert(k)
                        reasons[k] = "settings.local.json skillOverrides"
                    } else if let s = v as? String, ["off", "disabled", "deny", "false"].contains(s.lowercased()) {
                        names.insert(k)
                        reasons[k] = "settings.local.json skillOverrides"
                    }
                }
            }
        }
        return AgentDisabledRules(disabledSkillNames: names, disabledReasons: reasons)
    }

    private static func readOpenCodeDisabledRules(homeDir: URL, projectDir: URL?) -> AgentDisabledRules {
        var rules: [(pattern: String, allow: Bool)] = []
        var reasons: [String: String] = [:]
        let ocDir = homeDir.appendingPathComponent(".config/opencode")
        var files: [URL] = [
            ocDir.appendingPathComponent("opencode.json"),
            ocDir.appendingPathComponent("opencode.jsonc"),
        ]
        if let projectDir {
            files.append(projectDir.appendingPathComponent("opencode.json"))
            files.append(projectDir.appendingPathComponent("opencode.jsonc"))
            files.append(projectDir.appendingPathComponent(".opencode/opencode.json"))
            files.append(projectDir.appendingPathComponent(".opencode/opencode.jsonc"))
        }
        for url in files {
            guard let json = readJSONDict(at: url, allowJSONC: true) else { continue }
            // V2: permissions 数组
            if let perms = json["permissions"] as? [[String: Any]] {
                for item in perms {
                    guard (item["action"] as? String) == "skill",
                          let resource = item["resource"] as? String,
                          let effect = item["effect"] as? String
                    else { continue }
                    let allow = (effect != "deny")
                    rules.append((pattern: resource, allow: allow))
                    if !allow { reasons[resource] = "\(url.lastPathComponent) permissions" }
                }
            }
            // V1: permission.skill 字典
            if let perm = json["permission"] as? [String: Any],
               let skillMap = perm["skill"] as? [String: Any] {
                if let star = skillMap["*"] as? String {
                    let allow = (star != "deny")
                    rules.append((pattern: "*", allow: allow))
                    if !allow { reasons["*"] = "\(url.lastPathComponent) permission.skill" }
                }
                for (k, v) in skillMap.sorted(by: { $0.key < $1.key }) where k != "*" {
                    guard let effect = v as? String else { continue }
                    let allow = (effect != "deny")
                    rules.append((pattern: k, allow: allow))
                    if !allow { reasons[k] = "\(url.lastPathComponent) permission.skill" }
                }
            }
        }
        return AgentDisabledRules(disabledReasons: reasons, orderedSkillRules: rules)
    }

    // MARK: - 插件目录发现

    private static func discoverClaudePluginSkillDirs(homeDir: URL, fileManager: FileManager) -> [String] {
        let base = homeDir.appendingPathComponent(".claude/plugins/cache")
        return discoverChildSkillDirsDeep(under: base, maxDepth: 4, fileManager: fileManager)
    }

    private static func discoverCodexPluginSkillDirs(homeDir: URL, fileManager: FileManager) -> [String] {
        let base = homeDir.appendingPathComponent(".codex/plugins/cache")
        return discoverChildSkillDirsDeep(under: base, maxDepth: 4, fileManager: fileManager)
    }

    private static func discoverDevinPluginSkillDirs(homeDir: URL, fileManager: FileManager) -> [String] {
        let base = homeDir.appendingPathComponent(".local/share/devin/cli/plugins_cache")
        return discoverChildSkillDirsDeep(under: base, maxDepth: 5, fileManager: fileManager)
    }

    private static func discoverChildSkillDirs(under base: URL, fileManager: FileManager) -> [String] {
        guard let children = try? fileManager.contentsOfDirectory(atPath: base.path) else { return [] }
        var out: [String] = []
        for name in children.sorted() where !name.hasPrefix(".") {
            let skillsDir = base.appendingPathComponent(name).appendingPathComponent("skills")
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: skillsDir.path, isDirectory: &isDir), isDir.boolValue {
                out.append(skillsDir.path)
            }
        }
        return out
    }

    private static func discoverChildSkillDirsDeep(under base: URL, maxDepth: Int, fileManager: FileManager) -> [String] {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: base.path, isDirectory: &isDir), isDir.boolValue else { return [] }
        var out: [String] = []
        func walk(_ url: URL, depth: Int) {
            guard depth <= maxDepth,
                  let children = try? fileManager.contentsOfDirectory(atPath: url.path)
            else { return }
            for name in children.sorted() {
                if name.hasPrefix(".") || name == "node_modules" { continue }
                let child = url.appendingPathComponent(name)
                var childIsDir: ObjCBool = false
                guard fileManager.fileExists(atPath: child.path, isDirectory: &childIsDir), childIsDir.boolValue else { continue }
                if name == "skills" {
                    out.append(child.path)
                } else {
                    walk(child, depth: depth + 1)
                }
            }
        }
        walk(base, depth: 1)
        return out
    }

    // MARK: - TOML 行处理辅助

    static func stripTOMLComment(_ line: String) -> String {
        var inSingle = false
        var inDouble = false
        let chars = Array(line)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if inDouble {
                if c == "\\" && i + 1 < chars.count { i += 2; continue }
                if c == "\"" { inDouble = false }
            } else if inSingle {
                if c == "'" { inSingle = false }
            } else {
                if c == "\"" { inDouble = true }
                else if c == "'" { inSingle = true }
                else if c == "#" { return String(chars[..<i]) }
            }
            i += 1
        }
        return line
    }

    static func unquoteTOML(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespaces)
        if t.count >= 2 && ((t.hasPrefix("\"") && t.hasSuffix("\"")) || (t.hasPrefix("'") && t.hasSuffix("'"))) {
            return String(t.dropFirst().dropLast())
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\\\\", with: "\\")
        }
        return t
    }
}

private extension String {
    func splitlinesPreservingEmpty() -> [String] {
        components(separatedBy: CharacterSet.newlines)
    }
}
