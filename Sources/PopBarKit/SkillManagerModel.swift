import Cocoa
import Foundation
import PopBarCore
import PopBarDesign

enum SkillMatrixFilter: Hashable {
    case all
    case sharedPool
    case privateOnly
    case davidOnly
    case issues
}

/// 按 Agent 分布视图的展平列表项（用于单一 LazyVStack 高性能渲染）
enum AgentListFlatRow: Identifiable, Equatable {
    case ruleCard(agent: SkillAgent, status: CrossAgentImportStatus)
    case sectionHeader(key: String, title: String, count: Int)
    case occurrence(occ: AgentSkillOccurrence, isFirstInSection: Bool, isLastInSection: Bool)
    case emptyState(agent: SkillAgent)

    var id: String {
        switch self {
        case .ruleCard(let agent, _): return "rule|\(agent.rawValue)"
        case .sectionHeader(let key, _, _): return "hdr|\(key)"
        case .occurrence(let occ, _, _): return "occ|\(occ.id)"
        case .emptyState(let agent): return "empty|\(agent.rawValue)"
        }
    }
}

/// Deck「Skill 管理」视图模型：
/// 负责异步扫描各 Agent 的 Skill 分布、维护派生列表缓存、项目级透视、
/// 跨 Agent 软链接分发、单条配置屏蔽、跨 Agent 导入开关、体检修复与安全卸载。
@MainActor
final class SkillManagerModel: ObservableObject {
    static let stateChanged = Notification.Name("PopBarSkillManagerStateChanged")

    @Published var snapshot: SkillInventorySnapshot? {
        didSet { rebuildAllCaches() }
    }
    @Published var isScanning = false
    @Published var isMutating = false
    @Published var projectPath: String?
    @Published var banner: (text: String, tone: DSTone)?
    @Published var selectedSkillID: String?
    @Published var selectedAgent: SkillAgent = .claudeCode {
        didSet {
            if selectedAgent != oldValue { rebuildAgentRowsCache() }
        }
    }
    @Published var matrixFilter: SkillMatrixFilter = .all {
        didSet {
            if matrixFilter != oldValue { rebuildMatrixCache() }
        }
    }
    @Published var query = "" {
        didSet {
            if query != oldValue { rebuildMatrixCache() }
        }
    }

    /// 预计算派生列表（展开/折叠行不会触发重算）
    @Published private(set) var cachedFilteredRecords: [GlobalSkillRecord] = []
    @Published private(set) var cachedAgentFlatRows: [AgentListFlatRow] = []
    @Published private(set) var cachedHealthIssues: [SkillHealthIssue] = []
    @Published private(set) var cachedBrokenSymlinkPaths: [String] = []
    @Published private(set) var cachedActiveCounts: [SkillAgent: Int] = [:]

    let homeDir: URL
    private let trashHandler: ((URL) throws -> Void)?
    private var scanTask: Task<Void, Never>?

    init(
        homeDir: URL = FileManager.default.homeDirectoryForCurrentUser,
        trashItem: ((URL) throws -> Void)? = nil
    ) {
        self.homeDir = homeDir
        self.trashHandler = trashItem
    }

    // MARK: - 统计属性

    var totalSkillCount: Int { snapshot?.records.count ?? 0 }
    var sharedPoolCount: Int { snapshot?.sharedPoolCount ?? 0 }
    var installedAgentCount: Int { snapshot?.installedAgents.count ?? 0 }
    var issueCount: Int { snapshot?.actionableIssueCount ?? 0 }

    /// 侧栏角标：有断链或重复副本等可修复异常时提示数量
    var sidebarBadge: Int? {
        issueCount > 0 ? issueCount : nil
    }

    var currentProjectName: String? {
        guard let projectPath else { return nil }
        return URL(fileURLWithPath: projectPath).lastPathComponent
    }

    func activeCount(for agent: SkillAgent) -> Int {
        cachedActiveCounts[agent] ?? 0
    }

    // MARK: - 缓存重建

    private func rebuildAllCaches() {
        var counts: [SkillAgent: Int] = [:]
        if let snap = snapshot {
            for agent in SkillAgent.allCases {
                counts[agent] = snap.activeCount(for: agent)
            }
            cachedHealthIssues = snap.healthIssues
            cachedBrokenSymlinkPaths = snap.brokenSymlinkPaths
        } else {
            cachedHealthIssues = []
            cachedBrokenSymlinkPaths = []
        }
        cachedActiveCounts = counts
        rebuildMatrixCache()
        rebuildAgentRowsCache()
    }

    private func rebuildMatrixCache() {
        guard let snap = snapshot else {
            cachedFilteredRecords = []
            return
        }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filter = matrixFilter
        cachedFilteredRecords = snap.records.filter { rec in
            switch filter {
            case .all: break
            case .sharedPool: guard rec.isSharedPool else { return false }
            case .privateOnly: guard !rec.isSharedPool && !rec.isReadOnly else { return false }
            case .davidOnly: guard rec.skillID.hasPrefix("david-") else { return false }
            case .issues: guard rec.hasAnyIssue else { return false }
            }
            guard !q.isEmpty else { return true }
            return rec.skillID.lowercased().contains(q)
                || rec.name.lowercased().contains(q)
                || rec.description.lowercased().contains(q)
                || rec.canonicalPath.lowercased().contains(q)
        }
    }

    private func rebuildAgentRowsCache() {
        guard let snap = snapshot else {
            cachedAgentFlatRows = []
            return
        }
        let agent = selectedAgent
        var rows: [AgentListFlatRow] = []
        if let status = snap.importStatuses[agent] {
            rows.append(.ruleCard(agent: agent, status: status))
        }
        let occs = snap.occurrences(for: agent)
        if occs.isEmpty {
            rows.append(.emptyState(agent: agent))
            cachedAgentFlatRows = rows
            return
        }

        var order: [String] = []
        var grouped: [String: (title: String, items: [AgentSkillOccurrence])] = [:]
        for o in occs {
            let key = "\(o.priority)|\(o.rootLabel)"
            if grouped[key] == nil {
                order.append(key)
                grouped[key] = ("\(o.category.label) · \(o.rootLabel)", [])
            }
            grouped[key]?.items.append(o)
        }

        for key in order {
            guard let section = grouped[key], !section.items.isEmpty else { continue }
            rows.append(.sectionHeader(key: key, title: section.title, count: section.items.count))
            let lastIdx = section.items.count - 1
            for (idx, occ) in section.items.enumerated() {
                rows.append(.occurrence(occ: occ, isFirstInSection: idx == 0, isLastInSection: idx == lastIdx))
            }
        }
        cachedAgentFlatRows = rows
    }

    // MARK: - 生命周期

    func pageDidAppear() {
        if snapshot == nil {
            refresh()
        }
    }

    // MARK: - 扫描与项目透视

    func refresh() {
        scanTask?.cancel()
        isScanning = true
        let home = homeDir
        let project = projectPath.map { URL(fileURLWithPath: $0) }

        scanTask = Task { [weak self] in
            let snap = await Task.detached(priority: .userInitiated) {
                SkillScanner.scan(homeDir: home, projectDir: project)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.snapshot = snap
            self.isScanning = false
            NotificationCenter.default.post(name: Self.stateChanged, object: self)
        }
    }

    func chooseProjectDirectory() {
        NSApp.activateForUI()
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.prompt = L10n.t("选择项目目录", "Choose Project")
        panel.message = L10n.t("选择仓库根目录以透视项目级 Skill 覆盖关系（不修改项目文件）",
                               "Choose a repository root to inspect project-level skill overrides (read-only)")
        if panel.runModal() == .OK, let url = panel.url {
            projectPath = url.path
            banner = (L10n.t("已开启项目透视：\(url.lastPathComponent)",
                             "Inspecting project: \(url.lastPathComponent)"), .accent)
            refresh()
        }
    }

    func clearProjectDirectory() {
        guard projectPath != nil else { return }
        projectPath = nil
        banner = nil
        refresh()
    }

    // MARK: - 文件与剪贴板快捷操作

    func revealInFinder(_ path: String) {
        let url = URL(fileURLWithPath: path)
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func openFile(_ path: String) {
        let url = URL(fileURLWithPath: path)
        NSWorkspace.shared.open(url)
    }

    func copyText(_ text: String, notice: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        banner = (notice, .neutral)
    }

    // MARK: - 精确矩阵动作与软链接操作

    /// 为指定 Agent 创建指向该 Skill 正文的软链接
    func createSymlink(for record: GlobalSkillRecord, agent: SkillAgent) {
        runMutation { mutator in
            try mutator.linkSkillToAgent(
                canonicalPath: record.canonicalPath,
                skillID: record.skillID,
                targetAgent: agent
            )
        }
    }

    /// 仅移除目标 Agent 自身原生目录下的软链接（绝不误删兼容来源软链）
    func removeNativeSymlink(for record: GlobalSkillRecord, agent: SkillAgent) {
        guard case .nativeSymlink(let linkPath, _) = record.relation(for: agent) else {
            banner = (L10n.t("该 Agent 并未通过自身原生目录软链引入此 Skill",
                             "This agent does not load this skill via its own symlink"), .warning)
            return
        }
        runMutation { mutator in
            try mutator.removeSymlink(at: linkPath)
        }
    }

    /// 直接在全局矩阵展开卡片中屏蔽/恢复单个 Skill
    func toggleDisableFromMatrix(for record: GlobalSkillRecord, agent: SkillAgent) {
        guard let occ = record.occurrencesByAgent[agent]?.first(where: {
            $0.category == .userShared || $0.category == .declared || $0.category == .userNative
        }) ?? record.occurrencesByAgent[agent]?.first else { return }
        setSkillDisabled(occ.status != .disabledByConfig, occurrence: occ)
    }

    /// 从全局矩阵卸载某个 Agent 的私有实体目录
    func uninstallNativeEntityFromMatrix(for record: GlobalSkillRecord, agent: SkillAgent) {
        guard case .nativeEntity(let entryPath, _) = record.relation(for: agent),
              let occ = record.occurrencesByAgent[agent]?.first(where: { $0.entryPath == entryPath })
        else { return }
        confirmUninstallPrivate(occ)
    }

    func toggleSymlink(for record: GlobalSkillRecord, agent: SkillAgent) {
        if record.isSymlinked(in: agent) {
            removeNativeSymlink(for: record, agent: agent)
        } else {
            createSymlink(for: record, agent: agent)
        }
    }

    func removeSymlink(at path: String, skillID: String, agent: SkillAgent) {
        runMutation { mutator in
            try mutator.removeSymlink(at: path)
        }
    }

    func confirmUninstallPrivate(_ occ: AgentSkillOccurrence) {
        if occ.isSymlink {
            removeSymlink(at: occ.entryPath, skillID: occ.skillID, agent: occ.agent)
            return
        }
        guard confirmAction(
            title: L10n.t("卸载「\(occ.skillID)」？", "Uninstall \"\(occ.skillID)\"?"),
            message: L10n.t("将把该私有目录移入系统废纸篓，可随时从废纸篓恢复：\n\(occ.entryPath)",
                            "This private skill directory will be moved to Trash:\n\(occ.entryPath)"),
            confirmTitle: L10n.t("移入废纸篓", "Move to Trash"),
            destructive: true
        ) else { return }

        runMutation { mutator in
            try mutator.uninstallPrivateSkill(at: occ.entryPath, isReadOnly: occ.isReadOnly)
        }
    }

    func confirmUninstallGlobally(_ record: GlobalSkillRecord) {
        guard !record.isReadOnly else {
            banner = (L10n.t("系统内置或插件只读 Skill 禁止卸载",
                             "Built-in or read-only plugin skills cannot be uninstalled"), .warning)
            return
        }
        guard confirmAction(
            title: L10n.t("全局卸载「\(record.skillID)」？", "Globally uninstall \"\(record.skillID)\"?"),
            message: L10n.t("将把实体目录移入废纸篓，自动清理全机指向它的软链接，并同步移除 .skill-lock.json 中对应记录（如有）：\n\(record.canonicalPath)",
                            "This will move the skill directory to Trash, clean up all symlinks pointing to it, and remove its .skill-lock.json entry if present:\n\(record.canonicalPath)"),
            confirmTitle: L10n.t("全局卸载", "Uninstall Globally"),
            destructive: true
        ) else { return }

        runMutation { mutator in
            try mutator.uninstallGlobally(canonicalPath: record.canonicalPath, skillID: record.skillID, isReadOnly: record.isReadOnly)
        }
    }

    func confirmMoveSharedToPrivate(canonicalPath: String, skillID: String, targetAgent: SkillAgent) {
        guard confirmAction(
            title: L10n.t("迁至 \(targetAgent.displayName) 私有目录？",
                          "Move to \(targetAgent.displayName) private directory?"),
            message: L10n.t("将把「\(skillID)」从公共池移入 \(targetAgent.nativeGlobalSkillsRelativePath)，并清理其他 Agent 指向旧公共路径的软链接。",
                            "Moves \"\(skillID)\" from ~/.agents/skills into \(targetAgent.nativeGlobalSkillsRelativePath) and cleans up stale symlinks."),
            confirmTitle: L10n.t("迁移", "Move"),
            destructive: false
        ) else { return }

        runMutation { mutator in
            try mutator.moveSharedSkillToPrivate(
                canonicalPath: canonicalPath,
                skillID: skillID,
                targetAgent: targetAgent
            )
        }
    }

    // MARK: - 配置屏蔽与导入开关

    func setSkillDisabled(_ disabled: Bool, occurrence: AgentSkillOccurrence) {
        runMutation { mutator in
            try mutator.setSkillDisabled(
                disabled,
                skillID: occurrence.skillID,
                skillMDPath: occurrence.skillMDPath,
                for: occurrence.agent,
                antigravityConfigEntryPath: occurrence.configEntryPath
            )
        }
    }

    func toggleCrossAgentImport(_ item: CrossAgentImportItem, for agent: SkillAgent) {
        let next = !item.enabled
        runMutation { mutator in
            try mutator.setCrossAgentImport(enabled: next, for: agent, toolKey: item.toolKey)
        }
    }

    // MARK: - 体检修复

    func cleanBrokenSymlinks(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        runMutation { mutator in
            try mutator.cleanBrokenSymlinks(paths: paths)
        }
    }

    func confirmDeduplicateCopies(issue: SkillHealthIssue, keepPath: String, replaceWithSymlink: Bool) {
        let removePaths = issue.paths.filter { $0 != keepPath }
        guard !removePaths.isEmpty else { return }
        let msg = replaceWithSymlink
            ? L10n.t("保留：\n\(keepPath)\n\n其余 \(removePaths.count) 份移入废纸篓并替换为指向保留项的软链接。",
                     "Keep:\n\(keepPath)\n\nMove \(removePaths.count) other copy/copies to Trash and replace with symlinks.")
            : L10n.t("保留：\n\(keepPath)\n\n其余 \(removePaths.count) 份将移入废纸篓。",
                     "Keep:\n\(keepPath)\n\nMove \(removePaths.count) other copy/copies to Trash.")
        guard confirmAction(
            title: L10n.t("去重「\(issue.skillID)」？", "Deduplicate \"\(issue.skillID)\"?"),
            message: msg,
            confirmTitle: L10n.t("执行去重", "Deduplicate"),
            destructive: true
        ) else { return }

        runMutation { mutator in
            try mutator.deduplicatePhysicalCopies(
                keepPath: keepPath,
                removePaths: removePaths,
                replaceWithSymlink: replaceWithSymlink
            )
        }
    }

    // MARK: - 内部执行辅助

    func runMutationSync(_ operation: (SkillMutator) throws -> SkillMutationReport) -> Bool {
        let mutator = SkillMutator(homeDir: homeDir, trashItem: trashHandler)
        do {
            let report = try operation(mutator)
            let suffix = report.backupPath != nil
                ? L10n.t("（已自动备份原配置）", " (backup saved)")
                : ""
            banner = (report.summary + suffix, .success)
            snapshot = SkillScanner.scan(
                homeDir: homeDir,
                projectDir: projectPath.map { URL(fileURLWithPath: $0) }
            )
            NotificationCenter.default.post(name: Self.stateChanged, object: self)
            return true
        } catch {
            banner = (error.localizedDescription, .danger)
            return false
        }
    }

    private func runMutation(_ operation: @escaping @Sendable (SkillMutator) throws -> SkillMutationReport) {
        guard !isMutating else { return }
        isMutating = true
        let home = homeDir
        let project = projectPath.map { URL(fileURLWithPath: $0) }
        let trash = trashHandler

        Task { [weak self] in
            let outcome = await Task.detached(priority: .userInitiated) { () -> (Result<SkillMutationReport, Error>, SkillInventorySnapshot?) in
                let mutator = SkillMutator(homeDir: home, trashItem: trash)
                do {
                    let report = try operation(mutator)
                    let snap = SkillScanner.scan(homeDir: home, projectDir: project)
                    return (.success(report), snap)
                } catch {
                    return (.failure(error), nil)
                }
            }.value
            guard let self else { return }
            self.isMutating = false
            switch outcome.0 {
            case .success(let report):
                let suffix = report.backupPath != nil
                    ? L10n.t("（已自动备份原配置）", " (backup saved)")
                    : ""
                self.banner = (report.summary + suffix, .success)
                if let snap = outcome.1 {
                    self.snapshot = snap
                    NotificationCenter.default.post(name: Self.stateChanged, object: self)
                }
            case .failure(let err):
                self.banner = (err.localizedDescription, .danger)
            }
        }
    }

    private func confirmAction(title: String, message: String, confirmTitle: String, destructive: Bool) -> Bool {
        NSApp.activateForUI()
        let alert = NSAlert()
        alert.alertStyle = destructive ? .warning : .informational
        alert.messageText = title
        alert.informativeText = message
        let confirm = alert.addButton(withTitle: confirmTitle)
        if destructive { confirm.hasDestructiveAction = true }
        alert.addButton(withTitle: L10n.t("取消", "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }
}
