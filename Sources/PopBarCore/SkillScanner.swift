import Darwin
import Foundation

// MARK: - 扫描数据模型

/// SKILL.md YAML Frontmatter 解析结果
public struct SkillFrontmatter: Equatable, Sendable {
    public let name: String?
    public let description: String?
    public let disableModelInvocation: Bool
    public let triggers: [String]
    public let openCodeAutoInvoke: Bool?

    public init(
        name: String? = nil,
        description: String? = nil,
        disableModelInvocation: Bool = false,
        triggers: [String] = [],
        openCodeAutoInvoke: Bool? = nil
    ) {
        self.name = name
        self.description = description
        self.disableModelInvocation = disableModelInvocation
        self.triggers = triggers
        self.openCodeAutoInvoke = openCodeAutoInvoke
    }
}

/// 单个 Skill 在某个 Agent 下的生效状态
public enum SkillEntryStatus: String, Equatable, Sendable {
    case active
    case disabledByConfig
    case shadowed
    case brokenSymlink
    case disabledFile

    public var label: String {
        switch self {
        case .active: return L10n.t("生效", "Active")
        case .disabledByConfig: return L10n.t("已屏蔽", "Disabled")
        case .shadowed: return L10n.t("被覆盖", "Shadowed")
        case .brokenSymlink: return L10n.t("断链", "Broken Link")
        case .disabledFile: return L10n.t("文件停用", "File Disabled")
        }
    }
}

/// 单个 Agent 在某个扫描根下发现的一条 Skill 记录
public struct AgentSkillOccurrence: Identifiable, Equatable, Sendable {
    public var id: String { "\(agent.rawValue)|\(priority)|\(entryPath)" }
    public let agent: SkillAgent
    public let skillID: String
    public let name: String
    public let description: String
    public let entryPath: String
    public let skillMDPath: String
    public let canonicalPath: String
    public let isSymlink: Bool
    public let symlinkTarget: String?
    public let category: SkillSourceCategory
    public let priority: Int
    public let rootLabel: String
    public let configEntryPath: String?
    public let isReadOnly: Bool
    public let isSharedPool: Bool
    public let disableModelInvocation: Bool
    public let triggers: [String]
    public let openCodeAutoInvoke: Bool?
    public var status: SkillEntryStatus
    public var shadowedByPath: String?
    public var disabledReason: String?
}

/// 某个 Skill 与某个 Agent 的精确加载关系（扫描阶段预计算，消除兼容目录误判）
public enum SkillAgentRelation: Equatable, Sendable {
    case nativeEntity(entryPath: String, status: SkillEntryStatus)
    case nativeSymlink(linkPath: String, status: SkillEntryStatus)
    case sharedPoolAuto(entryPath: String, status: SkillEntryStatus)
    case compatImport(entryPath: String, rootLabel: String, status: SkillEntryStatus)
    case builtInOrPlugin(entryPath: String, rootLabel: String, status: SkillEntryStatus)
    case notLoaded

    public var status: SkillEntryStatus? {
        switch self {
        case .nativeEntity(_, let s),
             .nativeSymlink(_, let s),
             .sharedPoolAuto(_, let s),
             .compatImport(_, _, let s),
             .builtInOrPlugin(_, _, let s):
            return s
        case .notLoaded:
            return nil
        }
    }

    public var isNativeSymlink: Bool {
        if case .nativeSymlink = self { return true }
        return false
    }

    public var entryPath: String? {
        switch self {
        case .nativeEntity(let p, _),
             .nativeSymlink(let p, _),
             .sharedPoolAuto(let p, _),
             .compatImport(let p, _, _),
             .builtInOrPlugin(let p, _, _):
            return p
        case .notLoaded:
            return nil
        }
    }

    public var shortSourceLabel: String {
        switch self {
        case .nativeEntity(_, let status):
            return status == .brokenSymlink
                ? L10n.t("断链", "Broken link")
                : L10n.t("私有实体", "Private entity")
        case .nativeSymlink(_, let status):
            return status == .brokenSymlink
                ? L10n.t("悬空软链", "Broken symlink")
                : L10n.t("软链引入", "Symlinked")
        case .sharedPoolAuto:
            return L10n.t("直读公共池", "Shared pool")
        case .compatImport(_, let rootLabel, _):
            return L10n.t("经 \(rootLabel) 导入", "Via \(rootLabel)")
        case .builtInOrPlugin(_, let rootLabel, _):
            return L10n.t("内置/插件 · \(rootLabel)", "Built-in · \(rootLabel)")
        case .notLoaded:
            return L10n.t("未接入", "Not loaded")
        }
    }
}

/// 全局矩阵中按 canonical path 归并后的一条 Skill 实体记录
public struct GlobalSkillRecord: Identifiable, Equatable, Sendable {
    public let id: String
    public let canonicalPath: String
    public let skillID: String
    public let name: String
    public let description: String
    public let isSharedPool: Bool
    public let isReadOnly: Bool
    public let disableModelInvocation: Bool
    public let occurrencesByAgent: [SkillAgent: [AgentSkillOccurrence]]
    public let relationsByAgent: [SkillAgent: SkillAgentRelation]
    public let isDuplicatePhysicalCopy: Bool
    public let hasBrokenSymlink: Bool
    public let hasShadowConflict: Bool
    public let issueDetails: [String]
    public let skillMDPath: String?

    public init(
        id: String,
        canonicalPath: String,
        skillID: String,
        name: String,
        description: String,
        isSharedPool: Bool,
        isReadOnly: Bool,
        disableModelInvocation: Bool,
        occurrencesByAgent: [SkillAgent: [AgentSkillOccurrence]],
        relationsByAgent: [SkillAgent: SkillAgentRelation],
        isDuplicatePhysicalCopy: Bool,
        hasBrokenSymlink: Bool,
        hasShadowConflict: Bool,
        issueDetails: [String] = [],
        skillMDPath: String?
    ) {
        self.id = id
        self.canonicalPath = canonicalPath
        self.skillID = skillID
        self.name = name
        self.description = description
        self.isSharedPool = isSharedPool
        self.isReadOnly = isReadOnly
        self.disableModelInvocation = disableModelInvocation
        self.occurrencesByAgent = occurrencesByAgent
        self.relationsByAgent = relationsByAgent
        self.isDuplicatePhysicalCopy = isDuplicatePhysicalCopy
        self.hasBrokenSymlink = hasBrokenSymlink
        self.hasShadowConflict = hasShadowConflict
        self.issueDetails = issueDetails
        self.skillMDPath = skillMDPath
    }

    public var hasAnyIssue: Bool {
        hasBrokenSymlink || isDuplicatePhysicalCopy || hasShadowConflict
    }

    /// 返回该 Skill 在指定 Agent 下的精确关联关系
    public func relation(for agent: SkillAgent) -> SkillAgentRelation {
        relationsByAgent[agent] ?? .notLoaded
    }

    /// 返回该 Skill 在指定 Agent 下的主状态（优先 active，其次 disabled/shadowed/broken）
    public func effectiveStatus(for agent: SkillAgent) -> SkillEntryStatus? {
        if let relStatus = relation(for: agent).status {
            return relStatus
        }
        guard let list = occurrencesByAgent[agent], !list.isEmpty else { return nil }
        if list.contains(where: { $0.status == .active }) { return .active }
        if list.contains(where: { $0.status == .disabledByConfig }) { return .disabledByConfig }
        if list.contains(where: { $0.status == .disabledFile }) { return .disabledFile }
        if list.contains(where: { $0.status == .shadowed }) { return .shadowed }
        if list.contains(where: { $0.status == .brokenSymlink }) { return .brokenSymlink }
        return list.first?.status
    }

    /// 该 Skill 在指定 Agent 下是否由该 Agent 自身原生目录的软链接引入（排除兼容目录误判）
    public func isSymlinked(in agent: SkillAgent) -> Bool {
        relation(for: agent).isNativeSymlink
    }

    /// 参与覆盖的 Agent 数量
    public var agentCount: Int { occurrencesByAgent.count }
}

/// 体检异常类型
public enum SkillHealthIssueKind: String, Equatable, Sendable {
    case brokenSymlink
    case duplicateCopy
    case shadowConflict
    case sharedPoolToolSpecific

    public var label: String {
        switch self {
        case .brokenSymlink: return L10n.t("悬空断链", "Broken Symlink")
        case .duplicateCopy: return L10n.t("重复副本", "Duplicate Copy")
        case .shadowConflict: return L10n.t("重名覆盖", "Name Shadowing")
        case .sharedPoolToolSpecific: return L10n.t("公共池专属项", "Tool-specific in Shared Pool")
        }
    }
}

/// 单条体检发现
public struct SkillHealthIssue: Identifiable, Equatable, Sendable {
    public let id: String
    public let kind: SkillHealthIssueKind
    public let skillID: String
    public let title: String
    public let detail: String
    public let paths: [String]
    public let agents: [SkillAgent]
    public let suggestedTargetAgent: SkillAgent?
}

/// 一次完整扫描的快照
public struct SkillInventorySnapshot: Equatable, Sendable {
    public let scannedAt: Date
    public let homeDirPath: String
    public let projectDirPath: String?
    public let installedAgents: Set<SkillAgent>
    public let records: [GlobalSkillRecord]
    public let allOccurrences: [AgentSkillOccurrence]
    public let importStatuses: [SkillAgent: CrossAgentImportStatus]
    public let healthIssues: [SkillHealthIssue]

    public func occurrences(for agent: SkillAgent) -> [AgentSkillOccurrence] {
        allOccurrences
            .filter { $0.agent == agent }
            .sorted {
                if $0.priority != $1.priority { return $0.priority < $1.priority }
                return $0.skillID.localizedCaseInsensitiveCompare($1.skillID) == .orderedAscending
            }
    }

    public func activeCount(for agent: SkillAgent) -> Int {
        allOccurrences.filter { $0.agent == agent && $0.status == .active }.count
    }

    public var sharedPoolCount: Int {
        records.filter { $0.isSharedPool && !$0.hasBrokenSymlink }.count
    }

    public var actionableIssueCount: Int {
        healthIssues.filter { $0.kind == .brokenSymlink || $0.kind == .duplicateCopy }.count
    }

    public var brokenSymlinkPaths: [String] {
        Array(Set(healthIssues.filter { $0.kind == .brokenSymlink }.flatMap(\.paths))).sorted()
    }
}

// MARK: - 扫描引擎

public enum SkillScanner {
    /// 执行全量扫描（纯只读，无子进程，可在后台线程安全运行）
    public static func scan(
        homeDir: URL,
        projectDir: URL? = nil,
        fileManager: FileManager = .default
    ) -> SkillInventorySnapshot {
        let installed = SkillRuleRegistry.detectInstalledAgents(homeDir: homeDir, fileManager: fileManager)
        let sharedPoolPath = SkillRuleRegistry.sharedPoolURL(homeDir: homeDir).standardizedFileURL.path
        let sharedPoolResolved = URL(fileURLWithPath: sharedPoolPath).resolvingSymlinksInPath().standardizedFileURL.path

        var allOccurrences: [AgentSkillOccurrence] = []
        var importStatuses: [SkillAgent: CrossAgentImportStatus] = [:]

        for agent in SkillAgent.allCases {
            importStatuses[agent] = SkillRuleRegistry.readCrossAgentImportStatus(
                for: agent,
                homeDir: homeDir,
                projectDir: projectDir,
                fileManager: fileManager
            )
            let roots = SkillRuleRegistry.scanRoots(
                for: agent,
                homeDir: homeDir,
                projectDir: projectDir,
                fileManager: fileManager
            )
            let disabledRules = SkillRuleRegistry.readDisabledRules(
                for: agent,
                homeDir: homeDir,
                projectDir: projectDir,
                fileManager: fileManager
            )

            var agentItems: [AgentSkillOccurrence] = []
            for root in roots {
                let found = scanRoot(
                    root,
                    agent: agent,
                    disabledRules: disabledRules,
                    sharedPoolResolved: sharedPoolResolved,
                    fileManager: fileManager
                )
                agentItems.append(contentsOf: found)
            }

            // 同 Agent 内按优先级解析重名覆盖（同一 canonical 路径来自重复挂载时保留高优先级那条或标记被覆盖）
            var winnerBySkillID: [String: AgentSkillOccurrence] = [:]
            var seenCanonicalForID: Set<String> = []
            var dedupedItems: [AgentSkillOccurrence] = []

            for var item in agentItems.sorted(by: { $0.priority < $1.priority }) {
                if item.status == .brokenSymlink {
                    dedupedItems.append(item)
                    continue
                }
                let exactKey = "\(item.skillID)|\(item.canonicalPath)"
                if item.status == .active {
                    if let winner = winnerBySkillID[item.skillID] {
                        if winner.canonicalPath == item.canonicalPath && seenCanonicalForID.contains(exactKey) {
                            // 同一物理实体被不同目录重复引用（如 Antigravity 同时扫描公共池与挂载的 ~/.claude/skills）
                            item.status = .shadowed
                            item.shadowedByPath = winner.entryPath
                        } else {
                            item.status = .shadowed
                            item.shadowedByPath = winner.entryPath
                        }
                    } else {
                        winnerBySkillID[item.skillID] = item
                        seenCanonicalForID.insert(exactKey)
                    }
                }
                dedupedItems.append(item)
            }

            allOccurrences.append(contentsOf: dedupedItems)
        }

        // 按 canonicalPath 归并成全局矩阵
        var grouped: [String: [AgentSkillOccurrence]] = [:]
        for occ in allOccurrences {
            let key: String
            if occ.status == .brokenSymlink {
                key = "broken::\(occ.skillID)::\(occ.entryPath)"
            } else {
                key = occ.canonicalPath
            }
            grouped[key, default: []].append(occ)
        }

        // 统计非系统/非插件实体下，同 skillID 是否出现多个不同真实路径（重复物理副本）
        var physicalPathsBySkillID: [String: Set<String>] = [:]
        for occ in allOccurrences {
            if occ.status == .brokenSymlink || occ.isReadOnly { continue }
            if occ.category == .plugin || occ.category == .systemBuiltin { continue }
            if occ.category.isProjectScoped { continue }
            physicalPathsBySkillID[occ.skillID, default: []].insert(occ.canonicalPath)
        }

        let homeStd = homeDir.standardizedFileURL.path
        let homeRes = homeDir.resolvingSymlinksInPath().standardizedFileURL.path
        let shortenPath: (String) -> String = { p in
            if p.hasPrefix(homeStd + "/") { return "~" + String(p.dropFirst(homeStd.count)) }
            if p.hasPrefix(homeRes + "/") { return "~" + String(p.dropFirst(homeRes.count)) }
            return p
        }

        let records: [GlobalSkillRecord] = grouped.compactMap { key, occs in
            guard let rep = occs.first(where: { $0.status == .active }) ?? occs.first else { return nil }
            var byAgent: [SkillAgent: [AgentSkillOccurrence]] = [:]
            for o in occs {
                byAgent[o.agent, default: []].append(o)
            }
            var relationsByAgent: [SkillAgent: SkillAgentRelation] = [:]
            for agent in SkillAgent.allCases {
                relationsByAgent[agent] = Self.computeRelation(for: byAgent[agent] ?? [])
            }
            let brokenOccs = occs.filter { $0.status == .brokenSymlink }
            let hasBroken = !brokenOccs.isEmpty
            let realShadowOccs = occs.filter(Self.isRealShadowConflict)
            let hasShadow = !realShadowOccs.isEmpty
            let dupPaths = physicalPathsBySkillID[rep.skillID] ?? []
            let dupCount = dupPaths.count
            let isDup = !hasBroken && !rep.isReadOnly && !rep.category.isProjectScoped && dupCount > 1

            var issueDetails: [String] = []
            if hasBroken {
                let agentList = Array(Set(brokenOccs.map(\.agent))).sorted { $0.rawValue < $1.rawValue }
                let agentsZH = agentList.map(\.shortName).joined(separator: "、")
                let agentsEN = agentList.map(\.shortName).joined(separator: ", ")
                let targets = Array(Set(brokenOccs.compactMap(\.symlinkTarget).map(shortenPath))).sorted().joined(separator: "、")
                issueDetails.append(L10n.t(
                    "悬空软链：\(agentsZH) 中的软链接指向不存在的目标（\(targets)）",
                    "Broken symlink in \(agentsEN): missing target (\(targets))"
                ))
            }
            if isDup {
                let others = dupPaths.filter { $0 != rep.canonicalPath }.sorted().map(shortenPath)
                let othersZH = others.joined(separator: "、")
                let othersEN = others.joined(separator: ", ")
                issueDetails.append(L10n.t(
                    "重复物理副本：存在 \(dupCount) 份独立目录，另见 \(othersZH)",
                    "Duplicate physical copies (\(dupCount)): also at \(othersEN)"
                ))
            }
            if hasShadow {
                let agentList = Array(Set(realShadowOccs.map(\.agent))).sorted { $0.rawValue < $1.rawValue }
                let agentsZH = agentList.map(\.shortName).joined(separator: "、")
                let agentsEN = agentList.map(\.shortName).joined(separator: ", ")
                let winners = Array(Set(realShadowOccs.compactMap(\.shadowedByPath).map(shortenPath))).sorted()
                let winnersZH = winners.joined(separator: "、")
                let winnersEN = winners.joined(separator: ", ")
                issueDetails.append(L10n.t(
                    "重名覆盖：在 \(agentsZH) 中被更高优先级同名 Skill 覆盖（\(winnersZH)）",
                    "Name shadowing in \(agentsEN): overridden by \(winnersEN)"
                ))
            }

            return GlobalSkillRecord(
                id: key,
                canonicalPath: rep.canonicalPath,
                skillID: rep.skillID,
                name: rep.name,
                description: rep.description,
                isSharedPool: occs.contains(where: \.isSharedPool),
                isReadOnly: occs.allSatisfy(\.isReadOnly),
                disableModelInvocation: rep.disableModelInvocation,
                occurrencesByAgent: byAgent,
                relationsByAgent: relationsByAgent,
                isDuplicatePhysicalCopy: isDup,
                hasBrokenSymlink: hasBroken,
                hasShadowConflict: hasShadow,
                issueDetails: issueDetails,
                skillMDPath: hasBroken ? nil : rep.skillMDPath
            )
        }
        .sorted {
            if $0.isSharedPool != $1.isSharedPool { return $0.isSharedPool }
            return $0.skillID.localizedCaseInsensitiveCompare($1.skillID) == .orderedAscending
        }

        let issues = buildHealthIssues(
            allOccurrences: allOccurrences,
            physicalPathsBySkillID: physicalPathsBySkillID,
            records: records
        )

        return SkillInventorySnapshot(
            scannedAt: Date(),
            homeDirPath: homeDir.standardizedFileURL.path,
            projectDirPath: projectDir?.standardizedFileURL.path,
            installedAgents: installed,
            records: records,
            allOccurrences: allOccurrences,
            importStatuses: importStatuses,
            healthIssues: issues
        )
    }

    // MARK: - 精确关联计算

    private static func computeRelation(for occs: [AgentSkillOccurrence]) -> SkillAgentRelation {
        guard !occs.isEmpty else { return .notLoaded }
        let sorted = occs.sorted {
            if $0.priority != $1.priority { return $0.priority < $1.priority }
            return statusRank($0.status) < statusRank($1.status)
        }
        func best(in list: [AgentSkillOccurrence]) -> AgentSkillOccurrence? {
            list.min { a, b in
                let ra = statusRank(a.status)
                let rb = statusRank(b.status)
                if ra != rb { return ra < rb }
                return a.priority < b.priority
            }
        }

        // 1. 优先识别 Agent 原生私有目录（区分软链与实体）
        let native = sorted.filter { $0.category == .userNative || $0.category == .projectNative }
        if let picked = best(in: native) {
            if picked.isSymlink {
                return .nativeSymlink(linkPath: picked.entryPath, status: picked.status)
            }
            return .nativeEntity(entryPath: picked.entryPath, status: picked.status)
        }

        // 2. 公共池自动直读
        let shared = sorted.filter { $0.category == .userShared || $0.category == .projectShared }
        if let picked = best(in: shared) {
            return .sharedPoolAuto(entryPath: picked.entryPath, status: picked.status)
        }

        // 3. 兼容目录或显式配置挂载导入
        let compat = sorted.filter { $0.category == .userCompat || $0.category == .projectCompat || $0.category == .declared }
        if let picked = best(in: compat) {
            return .compatImport(entryPath: picked.entryPath, rootLabel: picked.rootLabel, status: picked.status)
        }

        // 4. 系统内置或插件只读
        let builtin = sorted.filter { $0.category == .systemBuiltin || $0.category == .plugin }
        if let picked = best(in: builtin) {
            return .builtInOrPlugin(entryPath: picked.entryPath, rootLabel: picked.rootLabel, status: picked.status)
        }

        return .notLoaded
    }

    private static func statusRank(_ status: SkillEntryStatus) -> Int {
        switch status {
        case .active: return 0
        case .disabledByConfig: return 1
        case .disabledFile: return 2
        case .shadowed: return 3
        case .brokenSymlink: return 4
        }
    }

    // MARK: - 单个扫描根遍历

    private static func scanRoot(
        _ root: SkillScanRoot,
        agent: SkillAgent,
        disabledRules: AgentDisabledRules,
        sharedPoolResolved: String,
        fileManager: FileManager
    ) -> [AgentSkillOccurrence] {
        guard let entries = try? fileManager.contentsOfDirectory(atPath: root.path) else {
            return []
        }

        var out: [AgentSkillOccurrence] = []
        for entryName in entries.sorted() {
            if entryName.hasPrefix(".") || entryName == "node_modules" || entryName == "synced" {
                continue
            }
            if !shouldInclude(entryName: entryName, root: root) {
                continue
            }

            let entryURL = URL(fileURLWithPath: root.path).appendingPathComponent(entryName)
            let entryPath = entryURL.path

            // 1. 判断是否符号链接（使用 lstat，悬空断链也能准确识别）
            let linkTarget = try? fileManager.destinationOfSymbolicLink(atPath: entryPath)
            let isSymlink = (linkTarget != nil)

            // 2. 处理悬空断链
            if isSymlink && !fileManager.fileExists(atPath: entryPath) {
                out.append(AgentSkillOccurrence(
                    agent: agent,
                    skillID: entryName,
                    name: entryName,
                    description: L10n.t("软链接目标不存在：\(linkTarget ?? "")", "Symlink target missing: \(linkTarget ?? "")"),
                    entryPath: entryPath,
                    skillMDPath: entryURL.appendingPathComponent("SKILL.md").path,
                    canonicalPath: entryPath,
                    isSymlink: true,
                    symlinkTarget: linkTarget,
                    category: root.category,
                    priority: root.priority,
                    rootLabel: root.label,
                    configEntryPath: root.configEntryPath,
                    isReadOnly: root.isReadOnly,
                    isSharedPool: false,
                    disableModelInvocation: false,
                    triggers: [],
                    openCodeAutoInvoke: nil,
                    status: .brokenSymlink,
                    shadowedByPath: nil,
                    disabledReason: nil
                ))
                continue
            }

            // 3. OpenCode 根目录 *.md 单文件 Skill
            if root.supportsRootMarkdown && entryName.hasSuffix(".md") {
                var isDir: ObjCBool = false
                if fileManager.fileExists(atPath: entryPath, isDirectory: &isDir), !isDir.boolValue {
                    let skillID = String(entryName.dropLast(3))
                    let raw = (try? String(contentsOf: entryURL, encoding: .utf8)) ?? ""
                    let fm = parseFrontmatter(raw)
                    let canonical = entryURL.resolvingSymlinksInPath().standardizedFileURL.path
                    let disabled = disabledRules.isDisabled(skillID: skillID, skillMDPath: entryPath, category: root.category)
                    out.append(AgentSkillOccurrence(
                        agent: agent,
                        skillID: skillID,
                        name: fm.name?.nonEmptyOrNil ?? skillID,
                        description: fm.description ?? "",
                        entryPath: entryPath,
                        skillMDPath: entryPath,
                        canonicalPath: canonical,
                        isSymlink: isSymlink,
                        symlinkTarget: linkTarget,
                        category: root.category,
                        priority: root.priority,
                        rootLabel: root.label,
                        configEntryPath: root.configEntryPath,
                        isReadOnly: root.isReadOnly,
                        isSharedPool: isInSharedPool(canonical: canonical, sharedPoolResolved: sharedPoolResolved),
                        disableModelInvocation: fm.disableModelInvocation,
                        triggers: fm.triggers,
                        openCodeAutoInvoke: fm.openCodeAutoInvoke,
                        status: disabled ? .disabledByConfig : .active,
                        shadowedByPath: nil,
                        disabledReason: disabled ? disabledReasonText(skillID: skillID, skillMDPath: entryPath, rules: disabledRules) : nil
                    ))
                    continue
                }
            }

            // 4. 标准目录型 Skill（含 SKILL.md 或 SKILL.md.disabled）
            let activeMD = entryURL.appendingPathComponent("SKILL.md")
            let disabledMD = entryURL.appendingPathComponent("SKILL.md.disabled")
            let hasActiveMD = fileManager.fileExists(atPath: activeMD.path)
            let hasDisabledMD = !hasActiveMD && fileManager.fileExists(atPath: disabledMD.path)

            guard hasActiveMD || hasDisabledMD else {
                continue
            }

            let mdURL = hasActiveMD ? activeMD : disabledMD
            let raw = (try? String(contentsOf: mdURL, encoding: .utf8)) ?? ""
            let fm = parseFrontmatter(raw)
            let skillID = entryName.hasSuffix(".disabled") ? String(entryName.dropLast(9)) : entryName
            let canonical = entryURL.resolvingSymlinksInPath().standardizedFileURL.path
            let inSharedPool = isInSharedPool(canonical: canonical, sharedPoolResolved: sharedPoolResolved)

            let status: SkillEntryStatus
            var reason: String?
            if hasDisabledMD || entryName.hasSuffix(".disabled") {
                status = .disabledFile
                reason = L10n.t("已重命名为 .disabled", "Renamed to .disabled")
            } else if disabledRules.isDisabled(skillID: skillID, skillMDPath: mdURL.path, category: root.category) {
                status = .disabledByConfig
                reason = disabledReasonText(skillID: skillID, skillMDPath: mdURL.path, rules: disabledRules)
            } else {
                status = .active
            }

            out.append(AgentSkillOccurrence(
                agent: agent,
                skillID: skillID,
                name: fm.name?.nonEmptyOrNil ?? skillID,
                description: fm.description ?? "",
                entryPath: entryPath,
                skillMDPath: mdURL.path,
                canonicalPath: canonical,
                isSymlink: isSymlink,
                symlinkTarget: linkTarget,
                category: root.category,
                priority: root.priority,
                rootLabel: root.label,
                configEntryPath: root.configEntryPath,
                isReadOnly: root.isReadOnly,
                isSharedPool: inSharedPool,
                disableModelInvocation: fm.disableModelInvocation,
                triggers: fm.triggers,
                openCodeAutoInvoke: fm.openCodeAutoInvoke,
                status: status,
                shadowedByPath: nil,
                disabledReason: reason
            ))
        }
        return out
    }

    private static func isInSharedPool(canonical: String, sharedPoolResolved: String) -> Bool {
        canonical.hasPrefix(sharedPoolResolved + "/")
    }

    private static func shouldInclude(entryName: String, root: SkillScanRoot) -> Bool {
        let entryPath = URL(fileURLWithPath: root.path).appendingPathComponent(entryName).path
        if let allowList = root.includeOnlyPatterns, !allowList.isEmpty {
            let matched = allowList.contains { pattern in
                if pattern.contains("/") { return entryPath.hasSuffix(pattern) }
                return entryName == pattern
            }
            if !matched { return false }
        }
        for pattern in root.excludePatterns {
            if pattern.contains("/") {
                if entryPath.hasSuffix(pattern) { return false }
            } else if entryName == pattern {
                return false
            }
        }
        return true
    }

    private static func disabledReasonText(skillID: String, skillMDPath: String, rules: AgentDisabledRules) -> String {
        let norm = URL(fileURLWithPath: skillMDPath).standardizedFileURL.path
        return rules.disabledReasons[norm]
            ?? rules.disabledReasons[skillID]
            ?? rules.disabledReasons["*"]
            ?? L10n.t("已被配置文件屏蔽", "Disabled by config")
    }

    private static func isRealShadowConflict(_ occ: AgentSkillOccurrence) -> Bool {
        guard occ.status == .shadowed, let winnerPath = occ.shadowedByPath else { return false }
        let winnerResolved = URL(fileURLWithPath: winnerPath).resolvingSymlinksInPath().standardizedFileURL.path
        return winnerResolved != occ.canonicalPath
    }

    // MARK: - 体检问题聚合

    private static func buildHealthIssues(
        allOccurrences: [AgentSkillOccurrence],
        physicalPathsBySkillID: [String: Set<String>],
        records: [GlobalSkillRecord]
    ) -> [SkillHealthIssue] {
        var issues: [SkillHealthIssue] = []

        // 1. 悬空断链
        for occ in allOccurrences where occ.status == .brokenSymlink {
            issues.append(SkillHealthIssue(
                id: "broken|\(occ.entryPath)",
                kind: .brokenSymlink,
                skillID: occ.skillID,
                title: L10n.t("\(occ.agent.displayName) 中的悬空软链接：\(occ.skillID)",
                              "Broken symlink in \(occ.agent.displayName): \(occ.skillID)"),
                detail: L10n.t("指向不存在的目标：\(occ.symlinkTarget ?? "")",
                               "Points to missing target: \(occ.symlinkTarget ?? "")"),
                paths: [occ.entryPath],
                agents: [occ.agent],
                suggestedTargetAgent: nil
            ))
        }

        // 2. 重复物理副本
        for (skillID, paths) in physicalPathsBySkillID.sorted(by: { $0.key < $1.key }) where paths.count > 1 {
            let sortedPaths = paths.sorted()
            let agents = Array(Set(allOccurrences.filter { $0.skillID == skillID && sortedPaths.contains($0.canonicalPath) }.map(\.agent)))
                .sorted { $0.rawValue < $1.rawValue }
            issues.append(SkillHealthIssue(
                id: "dup|\(skillID)",
                kind: .duplicateCopy,
                skillID: skillID,
                title: L10n.t("存在 \(sortedPaths.count) 份独立副本：\(skillID)",
                              "\(sortedPaths.count) duplicate copies found: \(skillID)"),
                detail: sortedPaths.joined(separator: "\n"),
                paths: sortedPaths,
                agents: agents,
                suggestedTargetAgent: nil
            ))
        }

        // 3. 重名覆盖冲突（排除同一 canonical 路径的重复挂载）
        let realShadows = allOccurrences.filter(Self.isRealShadowConflict)
        var shadowByID: [String: [AgentSkillOccurrence]] = [:]
        for occ in realShadows {
            shadowByID[occ.skillID, default: []].append(occ)
        }
        for (skillID, occs) in shadowByID.sorted(by: { $0.key < $1.key }) {
            let agents = Array(Set(occs.map(\.agent))).sorted { $0.rawValue < $1.rawValue }
            let paths = Array(Set(occs.flatMap { [$0.entryPath, $0.shadowedByPath].compactMap { $0 } })).sorted()
            issues.append(SkillHealthIssue(
                id: "shadow|\(skillID)",
                kind: .shadowConflict,
                skillID: skillID,
                title: L10n.t("存在重名覆盖：\(skillID)", "Name shadowing detected: \(skillID)"),
                detail: L10n.t("在 \(agents.map(\.shortName).joined(separator: "、")) 中有更高优先级同名 Skill 覆盖了低优先级版本",
                               "Shadowed by a higher-priority skill with the same ID in \(agents.map(\.shortName).joined(separator: ", "))"),
                paths: paths,
                agents: agents,
                suggestedTargetAgent: nil
            ))
        }

        // 4. 公共池里的单 Agent 专属 Skill 提示
        for rec in records where rec.isSharedPool && !rec.hasBrokenSymlink {
            if let owner = SkillRuleRegistry.knownToolSpecificSkills[rec.skillID] {
                issues.append(SkillHealthIssue(
                    id: "tool|\(rec.skillID)",
                    kind: .sharedPoolToolSpecific,
                    skillID: rec.skillID,
                    title: L10n.t("疑似 \(owner.displayName) 专属 Skill 放在了公共池：\(rec.skillID)",
                                  "Likely \(owner.displayName)-specific skill in shared pool: \(rec.skillID)"),
                    detail: L10n.t("建议迁至 \(owner.nativeGlobalSkillsRelativePath)，避免污染 Codex / Antigravity / OpenCode",
                                   "Consider moving it to \(owner.nativeGlobalSkillsRelativePath) to avoid polluting other agents"),
                    paths: [rec.canonicalPath],
                    agents: Array(rec.occurrencesByAgent.keys).sorted { $0.rawValue < $1.rawValue },
                    suggestedTargetAgent: owner
                ))
            }
        }

        return issues
    }

    // MARK: - SKILL.md YAML Frontmatter 解析

    public static func parseFrontmatter(_ markdown: String) -> SkillFrontmatter {
        let lines = markdown.components(separatedBy: CharacterSet.newlines)
        guard let firstNonEmpty = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
              lines[firstNonEmpty].trimmingCharacters(in: .whitespaces) == "---"
        else {
            return SkillFrontmatter()
        }

        var endIndex: Int?
        for idx in (firstNonEmpty + 1)..<lines.count {
            if lines[idx].trimmingCharacters(in: .whitespaces) == "---" {
                endIndex = idx
                break
            }
        }
        guard let end = endIndex else { return SkillFrontmatter() }
        let block = Array(lines[(firstNonEmpty + 1)..<end])

        var name: String?
        var description: String?
        var disableModelInvocation = false
        var triggers: [String] = []
        var openCodeAutoInvoke: Bool?

        var i = 0
        var inMetadata = false
        while i < block.count {
            let line = block[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                i += 1
                continue
            }
            let leadingSpaces = line.prefix(while: { $0 == " " || $0 == "\t" }).count
            if leadingSpaces == 0 { inMetadata = false }

            guard let colon = trimmed.firstIndex(of: ":") else {
                i += 1
                continue
            }
            let key = trimmed[..<colon].trimmingCharacters(in: .whitespaces)
            let rawVal = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)

            if leadingSpaces == 0 {
                switch key {
                case "name":
                    name = stripQuotes(rawVal)
                case "description":
                    if rawVal == ">" || rawVal == ">-" || rawVal == "|" || rawVal == "|-" {
                        var collected: [String] = []
                        var j = i + 1
                        while j < block.count {
                            let nextLine = block[j]
                            let nextTrim = nextLine.trimmingCharacters(in: .whitespaces)
                            if nextTrim.isEmpty {
                                collected.append("")
                                j += 1
                                continue
                            }
                            let nextIndent = nextLine.prefix(while: { $0 == " " || $0 == "\t" }).count
                            if nextIndent == 0 { break }
                            collected.append(nextTrim)
                            j += 1
                        }
                        let joined = collected
                            .filter { !$0.isEmpty }
                            .joined(separator: " ")
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        description = joined
                        i = j
                        continue
                    } else {
                        description = stripQuotes(rawVal)
                    }
                case "disable-model-invocation":
                    disableModelInvocation = (rawVal.lowercased() == "true")
                case "triggers":
                    triggers = parseInlineList(rawVal)
                case "metadata":
                    inMetadata = true
                default:
                    break
                }
            } else if inMetadata && key == "opencode/autoinvoke" {
                let low = rawVal.lowercased()
                if low == "false" { openCodeAutoInvoke = false }
                else if low == "true" { openCodeAutoInvoke = true }
            }
            i += 1
        }

        return SkillFrontmatter(
            name: name,
            description: description,
            disableModelInvocation: disableModelInvocation,
            triggers: triggers,
            openCodeAutoInvoke: openCodeAutoInvoke
        )
    }

    private static func stripQuotes(_ s: String) -> String {
        if s.count >= 2 && ((s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'"))) {
            return String(s.dropFirst().dropLast())
        }
        return s
    }

    private static func parseInlineList(_ raw: String) -> [String] {
        var s = raw.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("[") && s.hasSuffix("]") {
            s = String(s.dropFirst().dropLast())
        }
        return s.split(separator: ",")
            .map { stripQuotes($0.trimmingCharacters(in: .whitespaces)) }
            .filter { !$0.isEmpty }
    }
}

private extension String {
    var nonEmptyOrNil: String? {
        let t = trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }
}
