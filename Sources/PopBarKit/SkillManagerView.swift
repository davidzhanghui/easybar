import Cocoa
import SwiftUI
import PopBarCore
import PopBarDesign

private enum SkillManagerTab: Hashable {
    case matrix
    case byAgent
    case health
}

/// Deck「Skill 管理」页面
/// - 使用 `DSPageShell(scrolls: false)` + 每 Tab 单一 `ScrollView { LazyVStack }`，确保 175+ Skill 流畅滚动；
/// - 全部 Agent 状态与展开操作区采用标志性矢量图标 + 清晰中文动作文案，彻底消除截断与语义混淆。
struct SkillManagerPage: View {
    @ObservedObject var model: SkillManagerModel
    @State private var tab: SkillManagerTab = .matrix

    var body: some View {
        DSPageShell(
            L10n.t("Skill 管理", "Skills"),
            subtitle: L10n.t("统一查看 8 个 AI Agent 的 Skill 分布、覆盖优先级、冲突体检与安全卸载",
                             "Inspect skill distribution, precedence, health issues, and safe uninstall across 8 AI agents"),
            scrolls: false
        ) {
            projectButton

            if model.isScanning || model.isMutating {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(model.isMutating ? L10n.t("处理中…", "Working…") : L10n.t("扫描中…", "Scanning…"))
                        .font(DS.font(12, .medium))
                        .foregroundStyle(DS.muted)
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
            } else {
                DSButton(L10n.t("重新扫描", "Rescan"), icon: "refresh-cw", kind: .secondary, iconSpacing: 5) {
                    model.refresh()
                }
            }
        } pinned: {
            VStack(alignment: .leading, spacing: 10) {
                overviewStrip

                HStack(spacing: 12) {
                    DSSegmented(
                        selection: $tab,
                        options: [
                            (.matrix, L10n.t("全局矩阵", "Global Matrix")),
                            (.byAgent, L10n.t("按 Agent 分布", "By Agent")),
                            (.health, healthTabTitle),
                        ]
                    )
                    Spacer(minLength: 0)
                    if let name = model.currentProjectName {
                        DSChip(L10n.t("透视项目：\(name)", "Project: \(name)"), tone: .accent, icon: "folder-open")
                    }
                }

                if let banner = model.banner {
                    bannerView(text: banner.text, tone: banner.tone)
                }
            }
        } content: {
            if model.snapshot == nil && model.isScanning {
                DSEmptyState(
                    icon: "puzzle",
                    title: L10n.t("正在扫描本机 Skill 目录…", "Scanning local skill directories…"),
                    message: L10n.t("纯只读解析目录结构与 SKILL.md，不修改任何文件",
                                    "Read-only scan of skill folders and SKILL.md files")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .dsCardBackground()
            } else {
                switch tab {
                case .matrix:
                    matrixSection
                case .byAgent:
                    byAgentSection
                case .health:
                    healthSection
                }
            }
        }
    }

    private var healthTabTitle: String {
        let count = model.cachedHealthIssues.count
        return count > 0
            ? L10n.t("体检中心（\(count)）", "Health (\(count))")
            : L10n.t("体检中心", "Health")
    }

    @ViewBuilder
    private var projectButton: some View {
        if let name = model.currentProjectName {
            HStack(spacing: 4) {
                DSButton(name, icon: "folder-open", kind: .secondary) {
                    model.chooseProjectDirectory()
                }
                DSIconButton("x", help: L10n.t("清除项目透视", "Clear project view"), size: 28) {
                    model.clearProjectDirectory()
                }
            }
        } else {
            DSButton(L10n.t("透视项目", "Inspect Project"), icon: "folder-open", kind: .ghost) {
                model.chooseProjectDirectory()
            }
        }
    }

    private var overviewStrip: some View {
        HStack(spacing: 12) {
            statCard(L10n.t("全局 Skill", "Global Skills"), value: "\(model.totalSkillCount)", detail: L10n.t("按真实路径归并", "By canonical path"))
            statCard(L10n.t("公共池", "Shared Pool"), value: "\(model.sharedPoolCount)", detail: "~/.agents/skills")
            statCard(L10n.t("已装 Agent", "Installed Agents"), value: "\(model.installedAgentCount)/\(SkillAgent.allCases.count)", detail: L10n.t("自动探测配置目录", "Detected locally"))
            statCard(
                L10n.t("待处理异常", "Actionable Issues"),
                value: "\(model.issueCount)",
                detail: model.issueCount > 0 ? L10n.t("断链或重复副本", "Broken links / duplicates") : L10n.t("状态健康", "Healthy")
            )
        }
    }

    private func statCard(_ label: String, value: String, detail: String) -> some View {
        DSCard(padding: 12) {
            DSStat(label, value: value, detail: detail)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func bannerView(text: String, tone: DSTone) -> some View {
        let colors: (Color, Color) = {
            switch tone {
            case .success: return (DS.successSoft, DS.success)
            case .warning: return (DS.warningSoft, DS.warning)
            case .danger: return (DS.dangerSoft, DS.danger)
            case .accent: return (DS.accentSoft, DS.accent)
            case .neutral: return (DS.surface2, DS.text2)
            }
        }()
        return HStack(spacing: 8) {
            Icon(tone == .danger ? "triangle-alert" : (tone == .success ? "circle-check" : "info"),
                 size: 14, color: colors.1)
            Text(text)
                .font(DS.font(12, .medium))
                .foregroundStyle(colors.1)
                .lineLimit(3)
            Spacer(minLength: 0)
            DSIconButton("x", help: L10n.t("关闭提示", "Dismiss"), size: 22) {
                model.banner = nil
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(colors.0))
    }

    // MARK: - Tab 1: 全局矩阵（固定工具条 + 单一 LazyVStack 滚动）

    private var matrixSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                DSSegmented(
                    selection: $model.matrixFilter,
                    options: [
                        (.all, L10n.t("全部", "All")),
                        (.sharedPool, L10n.t("公共池", "Shared")),
                        (.privateOnly, L10n.t("私有", "Private")),
                        (.davidOnly, "david-*"),
                        (.issues, L10n.t("异常", "Issues")),
                    ]
                )
                Spacer(minLength: 8)
                DSSearchField(L10n.t("搜索 Skill 名称、ID 或描述", "Search name, ID, or description"), text: $model.query)
                    .frame(maxWidth: 280)
            }

            let items = model.cachedFilteredRecords
            if items.isEmpty {
                DSEmptyState(
                    icon: "search",
                    title: L10n.t("没有匹配的 Skill", "No matching skills"),
                    message: L10n.t("可以切换筛选条件或点击右上角重新扫描",
                                    "Try a different filter or rescan")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .dsCardBackground()
            } else {
                VStack(spacing: 0) {
                    // 固定矩阵列头：与每行右侧 8 个 24×24 图标槽严格对齐
                    matrixHeaderBar
                    DSDivider()

                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { idx, rec in
                                if idx > 0 { DSDivider(inset: 16) }
                                let isExpanded = (model.selectedSkillID == rec.id)
                                GlobalSkillRow(
                                    record: rec,
                                    expanded: isExpanded,
                                    onToggleExpand: {
                                        model.selectedSkillID = isExpanded ? nil : rec.id
                                    },
                                    onCreateSymlink: { agent in
                                        model.createSymlink(for: rec, agent: agent)
                                    },
                                    onRemoveSymlink: { agent in
                                        model.removeNativeSymlink(for: rec, agent: agent)
                                    },
                                    onToggleDisable: { agent in
                                        model.toggleDisableFromMatrix(for: rec, agent: agent)
                                    },
                                    onUninstallEntity: { agent in
                                        model.uninstallNativeEntityFromMatrix(for: rec, agent: agent)
                                    },
                                    onCopyPath: {
                                        model.copyText(rec.canonicalPath,
                                                       notice: L10n.t("已复制路径：\(rec.canonicalPath)", "Copied path: \(rec.canonicalPath)"))
                                    },
                                    onReveal: { model.revealInFinder(rec.canonicalPath) },
                                    onOpenMD: {
                                        if let md = rec.skillMDPath { model.openFile(md) }
                                    },
                                    onMoveToPrivate: { agent in
                                        model.confirmMoveSharedToPrivate(
                                            canonicalPath: rec.canonicalPath,
                                            skillID: rec.skillID,
                                            targetAgent: agent
                                        )
                                    },
                                    onGlobalUninstall: { model.confirmUninstallGlobally(rec) }
                                )
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                .dsCardBackground()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var matrixHeaderBar: some View {
        HStack(spacing: 12) {
            Text(L10n.t("Skill（共 \(model.cachedFilteredRecords.count) 项）",
                        "Skill (\(model.cachedFilteredRecords.count))"))
                .font(DS.font(11.5, .medium))
                .foregroundStyle(DS.muted)

            Spacer(minLength: 8)

            HStack(spacing: 5) {
                ForEach(SkillAgent.allCases) { agent in
                    AgentBrandIcon(agent: agent, size: 13)
                        .frame(width: 24, height: 18)
                        .dsFastHelp(agent.displayName)
                }
            }
            // 与每行右侧展开箭头宽度对齐
            Color.clear.frame(width: 14, height: 1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(DS.surface2.opacity(0.45))
    }

    // MARK: - Tab 2: 按 Agent 分布（固定图标选择器 + 单一展平 LazyVStack）

    private var byAgentSection: some View {
        let rows = model.cachedAgentFlatRows

        return VStack(alignment: .leading, spacing: 10) {
            // 横向 Agent 选择胶囊栏（带标志性图标，永不截断）
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(SkillAgent.allCases) { agent in
                        let selected = (model.selectedAgent == agent)
                        let installed = model.snapshot?.installedAgents.contains(agent) ?? false
                        let count = model.activeCount(for: agent)
                        Button {
                            model.selectedAgent = agent
                        } label: {
                            HStack(spacing: 6) {
                                AgentBrandIcon(agent: agent, size: 14, monochrome: !installed && !selected)
                                Text(agent.shortName)
                                    .font(DS.font(12, selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? DS.text : (installed ? DS.text2 : DS.faint))
                                Text("\(count)")
                                    .font(DS.font(11, .medium))
                                    .foregroundStyle(selected ? agent.brandColor : DS.muted)
                                    .monospacedDigit()
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                            .background(
                                RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                                    .fill(selected ? DS.surface : DS.surface2.opacity(0.65))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                                    .strokeBorder(selected ? agent.brandColor.opacity(0.55) : DS.border, lineWidth: selected ? 1.2 : 0.8)
                            )
                        }
                        .buttonStyle(.plain)
                        .dsFastHelp(agent.displayName)
                    }
                }
                .padding(.vertical, 1)
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows) { row in
                        switch row {
                        case .ruleCard(let agent, let status):
                            agentRuleCard(agent: agent, status: status)
                                .padding(.bottom, 12)

                        case .emptyState(let agent):
                            DSEmptyState(
                                icon: "layers",
                                title: L10n.t("\(agent.displayName) 当前未发现任何 Skill",
                                              "No skills found for \(agent.displayName)"),
                                message: agent.singleDisableHint
                            )
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 40)
                            .dsCardBackground()

                        case .sectionHeader(_, let title, let count):
                            DSSectionHeader("\(title)（\(count)）") {}
                                .padding(.top, 10)
                                .padding(.bottom, 6)

                        case .occurrence(let occ, let isFirst, let isLast):
                            VStack(spacing: 0) {
                                if !isFirst { DSDivider(inset: 16) }
                                AgentSkillOccurrenceRow(
                                    occ: occ,
                                    onReveal: { model.revealInFinder(occ.entryPath) },
                                    onOpenMD: {
                                        if occ.status != .brokenSymlink { model.openFile(occ.skillMDPath) }
                                    },
                                    onRemoveSymlink: {
                                        model.removeSymlink(at: occ.entryPath, skillID: occ.skillID, agent: occ.agent)
                                    },
                                    onUninstallPrivate: {
                                        model.confirmUninstallPrivate(occ)
                                    },
                                    onToggleDisable: {
                                        model.setSkillDisabled(occ.status != .disabledByConfig, occurrence: occ)
                                    },
                                    onMoveToPrivate: {
                                        model.confirmMoveSharedToPrivate(
                                            canonicalPath: occ.canonicalPath,
                                            skillID: occ.skillID,
                                            targetAgent: occ.agent
                                        )
                                    },
                                    onGlobalUninstall: {
                                        if let rec = model.snapshot?.records.first(where: { $0.canonicalPath == occ.canonicalPath }) {
                                            model.confirmUninstallGlobally(rec)
                                        }
                                    }
                                )
                            }
                            .background(DS.surface)
                            .clipShape(sectionRowShape(isFirst: isFirst, isLast: isLast))
                            .overlay(sectionRowBorder(isFirst: isFirst, isLast: isLast))
                            .padding(.bottom, isLast ? 4 : 0)
                        }
                    }
                }
                .padding(.bottom, 16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func sectionRowShape(isFirst: Bool, isLast: Bool) -> UnevenRoundedRectangle {
        let r = Theme.Radius.card
        return UnevenRoundedRectangle(
            topLeadingRadius: isFirst ? r : 0,
            bottomLeadingRadius: isLast ? r : 0,
            bottomTrailingRadius: isLast ? r : 0,
            topTrailingRadius: isFirst ? r : 0,
            style: .continuous
        )
    }

    private func sectionRowBorder(isFirst: Bool, isLast: Bool) -> some View {
        let r = Theme.Radius.card
        return UnevenRoundedRectangle(
            topLeadingRadius: isFirst ? r : 0,
            bottomLeadingRadius: isLast ? r : 0,
            bottomTrailingRadius: isLast ? r : 0,
            topTrailingRadius: isFirst ? r : 0,
            style: .continuous
        )
        .strokeBorder(DS.border.opacity(0.65), lineWidth: 0.5)
    }

    private func agentRuleCard(agent: SkillAgent, status: CrossAgentImportStatus) -> some View {
        DSCard(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    AgentBrandIcon(agent: agent, size: 18)
                    Text(agent.displayName).font(DS.font(13.5, .semibold)).foregroundStyle(DS.text)
                    DSChip(
                        status.readsOtherAgents
                            ? L10n.t("读取其他 Agent / 公共池", "Reads external sources")
                            : L10n.t("独立目录（不自动串读）", "Isolated"),
                        tone: status.readsOtherAgents ? .warning : .success
                    )
                    Spacer(minLength: 0)
                    if let cfg = status.configPath, status.configFileExists {
                        DSButton(L10n.t("打开配置", "Open Config"), icon: "file-text", kind: .ghost) {
                            model.openFile(cfg)
                        }
                    }
                }
                Text(status.summary).font(DS.small).foregroundStyle(DS.muted)
                Text(agent.singleDisableHint).font(DS.small).foregroundStyle(DS.faint)

                if !status.items.isEmpty {
                    DSDivider()
                    VStack(spacing: 6) {
                        ForEach(status.items) { item in
                            HStack(spacing: 10) {
                                Text(item.label).font(DS.font(12, .medium)).foregroundStyle(DS.text)
                                Text(item.note).font(DS.caption).foregroundStyle(DS.faint).lineLimit(1)
                                Spacer(minLength: 0)
                                if item.canToggle {
                                    DSButton(
                                        item.enabled ? L10n.t("关闭导入", "Disable") : L10n.t("开启导入", "Enable"),
                                        kind: item.enabled ? .secondary : .primary
                                    ) {
                                        model.toggleCrossAgentImport(item, for: agent)
                                    }
                                } else {
                                    DSChip(item.enabled ? L10n.t("已启用", "On") : L10n.t("已关闭", "Off"),
                                           tone: item.enabled ? .neutral : .success)
                                    if item.note.contains("=") {
                                        DSButton(L10n.t("复制环境变量", "Copy Env"), icon: "copy", kind: .ghost) {
                                            model.copyText("export \(item.note)",
                                                           notice: L10n.t("已复制环境变量设置命令", "Copied export command"))
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Tab 3: 体检中心（固定批量清理条 + 单一 LazyVStack 滚动）

    private var healthSection: some View {
        let issues = model.cachedHealthIssues
        let brokenPaths = model.cachedBrokenSymlinkPaths

        return VStack(alignment: .leading, spacing: 10) {
            if !brokenPaths.isEmpty {
                HStack {
                    Text(L10n.t("检测到 \(brokenPaths.count) 条悬空软链接，可一键安全清理",
                                "Detected \(brokenPaths.count) broken symlink(s) ready to clean"))
                        .font(DS.font(12.5, .medium))
                        .foregroundStyle(DS.text2)
                    Spacer(minLength: 0)
                    DSButton(L10n.t("一键清理全部断链（\(brokenPaths.count)）", "Clean All Broken (\(brokenPaths.count))"),
                             icon: "trash-2", kind: .primary) {
                        model.cleanBrokenSymlinks(brokenPaths)
                    }
                }
            }

            if issues.isEmpty {
                DSEmptyState(
                    icon: "shield-check",
                    title: L10n.t("未发现断链、重复副本或冲突", "No broken links, duplicates, or conflicts"),
                    message: L10n.t("本机 Skill 目录结构整洁健康", "Your local skill directories look clean")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .dsCardBackground()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(issues.enumerated()), id: \.element.id) { idx, issue in
                            if idx > 0 { DSDivider(inset: 16) }
                            HealthIssueRow(
                                issue: issue,
                                onCleanBroken: { model.cleanBrokenSymlinks(issue.paths) },
                                onDeduplicate: { keep, replace in
                                    model.confirmDeduplicateCopies(issue: issue, keepPath: keep, replaceWithSymlink: replace)
                                },
                                onMoveSuggested: { target in
                                    if let path = issue.paths.first {
                                        model.confirmMoveSharedToPrivate(canonicalPath: path, skillID: issue.skillID, targetAgent: target)
                                    }
                                },
                                onReveal: { path in model.revealInFinder(path) }
                            )
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                .dsCardBackground()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: - 行组件：全局矩阵（含重设计的 4×2 Agent 分布与操作卡片网格）

private struct GlobalSkillRow: View {
    let record: GlobalSkillRecord
    let expanded: Bool
    let onToggleExpand: () -> Void
    let onCreateSymlink: (SkillAgent) -> Void
    let onRemoveSymlink: (SkillAgent) -> Void
    let onToggleDisable: (SkillAgent) -> Void
    let onUninstallEntity: (SkillAgent) -> Void
    let onCopyPath: () -> Void
    let onReveal: () -> Void
    let onOpenMD: () -> Void
    let onMoveToPrivate: (SkillAgent) -> Void
    let onGlobalUninstall: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 折叠态主行
            Button(action: onToggleExpand) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(record.skillID)
                                .font(DS.font(13, .semibold))
                                .foregroundStyle(DS.text)
                                .lineLimit(1)
                            if record.isSharedPool {
                                DSChip(L10n.t("公共池", "Shared"), tone: .accent)
                            } else if record.isReadOnly {
                                DSChip(L10n.t("内置/只读", "Read-only"), tone: .neutral)
                            } else {
                                DSChip(L10n.t("私有", "Private"), tone: .neutral)
                            }
                            if record.hasBrokenSymlink {
                                DSChip(L10n.t("断链", "Broken"), tone: .danger)
                            }
                            if record.isDuplicatePhysicalCopy {
                                DSChip(L10n.t("重复副本", "Duplicate"), tone: .warning)
                            }
                            if record.hasShadowConflict {
                                DSChip(L10n.t("重名覆盖", "Shadowed"), tone: .warning)
                            }
                            if record.disableModelInvocation {
                                DSChip(L10n.t("仅手动", "Manual only"), tone: .neutral)
                            }
                        }
                        if !record.description.isEmpty {
                            Text(record.description)
                                .font(DS.small)
                                .foregroundStyle(DS.muted)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 8)

                    // 固定 8 列 24×24 标志性图标槽，纵向对齐、永不截断
                    HStack(spacing: 5) {
                        ForEach(SkillAgent.allCases) { agent in
                            AgentStatusBadge(agent: agent, relation: record.relation(for: agent))
                        }
                    }
                    .fixedSize()

                    Icon(expanded ? "chevron-down" : "chevron-right", size: 14, color: DS.faint)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // 展开态（重新设计的清晰详情与 4×2 Agent 卡片网格）
            if expanded {
                expandedDetailView
            }
        }
    }

    private var expandedDetailView: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !record.issueDetails.isEmpty {
                let tint = record.hasBrokenSymlink ? DS.danger : DS.warning
                let fill = record.hasBrokenSymlink ? DS.dangerSoft : DS.warningSoft
                HStack(alignment: .top, spacing: 8) {
                    Icon("alert-triangle", size: 14, color: tint)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.t("异常原因", "Issue Details"))
                            .font(DS.font(12, .semibold))
                            .foregroundStyle(tint)
                        ForEach(Array(record.issueDetails.enumerated()), id: \.offset) { _, reason in
                            Text(reason)
                                .font(DS.small)
                                .foregroundStyle(DS.text)
                                .textSelection(.enabled)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(fill)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(tint.opacity(0.28), lineWidth: 1)
                        )
                )
            }

            // 第一层：正文路径 + 快捷工具栏
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Icon("folder", size: 12, color: DS.faint)
                    Text(record.canonicalPath)
                        .font(DS.mono)
                        .foregroundStyle(DS.text2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    DSIconButton("copy", help: L10n.t("复制路径", "Copy path"), size: 22, action: onCopyPath)
                }
                Spacer(minLength: 8)
                DSButton(L10n.t("在 Finder 显示", "Reveal"), icon: "folder-open", kind: .secondary, action: onReveal)
                if record.skillMDPath != nil {
                    DSButton(L10n.t("打开 SKILL.md", "SKILL.md"), icon: "file-text", kind: .secondary, action: onOpenMD)
                }
                if record.isSharedPool && !record.isReadOnly {
                    Menu(L10n.t("迁至私有", "Move Private")) {
                        ForEach(SkillAgent.allCases.filter { $0 != .codex }) { target in
                            Button(target.displayName) { onMoveToPrivate(target) }
                        }
                    }
                    .frame(width: 100)
                }
                if !record.isReadOnly {
                    DSButton(L10n.t("全局卸载", "Uninstall"), icon: "trash-2", kind: .danger, action: onGlobalUninstall)
                }
            }

            // 第二层：8 Agent 接入分布与操作卡片网格（自适应 2~4 列，绝不截断）
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.t("各 Agent 接入状态与操作", "Per-agent status & actions"))
                    .font(DS.caption)
                    .foregroundStyle(DS.muted)

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 158, maximum: 260), spacing: 8)],
                    spacing: 8
                ) {
                    ForEach(SkillAgent.allCases) { agent in
                        AgentDistributionCard(
                            agent: agent,
                            relation: record.relation(for: agent),
                            record: record,
                            onCreateSymlink: { onCreateSymlink(agent) },
                            onRemoveSymlink: { onRemoveSymlink(agent) },
                            onToggleDisable: { onToggleDisable(agent) },
                            onUninstallEntity: { onUninstallEntity(agent) }
                        )
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(DS.surface2.opacity(0.42))
    }
}

/// 展开区内单个 Agent 的状态与操作卡片
private struct AgentDistributionCard: View {
    let agent: SkillAgent
    let relation: SkillAgentRelation
    let record: GlobalSkillRecord
    let onCreateSymlink: () -> Void
    let onRemoveSymlink: () -> Void
    let onToggleDisable: () -> Void
    let onUninstallEntity: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                AgentBrandIcon(agent: agent, size: 15, monochrome: relation == .notLoaded)
                Text(agent.displayName)
                    .font(DS.font(12, .semibold))
                    .foregroundStyle(relation == .notLoaded ? DS.muted : DS.text)
                    .lineLimit(1)
                Spacer(minLength: 2)
                statusIndicatorDot
            }

            Text(sourceDescription)
                .font(DS.caption)
                .foregroundStyle(DS.muted)
                .lineLimit(1)
                .dsFastHelp(sourceTooltip)

            actionArea
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(cardBorder, lineWidth: 0.75)
        )
    }

    private var statusIndicatorDot: some View {
        let color: Color = {
            switch relation.status {
            case .active: return relation.isNativeSymlink ? DS.accent : DS.success
            case .disabledByConfig, .disabledFile: return DS.muted
            case .shadowed: return DS.warning
            case .brokenSymlink: return DS.danger
            case nil: return DS.borderStrong
            }
        }()
        return Circle().fill(color).frame(width: 6.5, height: 6.5)
    }

    private var cardBackground: Color {
        guard let status = relation.status else { return DS.surface.opacity(0.65) }
        switch status {
        case .active: return DS.surface
        case .disabledByConfig, .disabledFile: return DS.surface2.opacity(0.85)
        case .shadowed: return DS.warningSoft.opacity(0.55)
        case .brokenSymlink: return DS.dangerSoft.opacity(0.55)
        }
    }

    private var cardBorder: Color {
        guard let status = relation.status else { return DS.border.opacity(0.7) }
        switch status {
        case .active: return agent.brandColor.opacity(0.28)
        case .shadowed: return DS.warning.opacity(0.35)
        case .brokenSymlink: return DS.danger.opacity(0.38)
        case .disabledByConfig, .disabledFile: return DS.border
        }
    }

    private var sourceDescription: String {
        switch relation {
        case .notLoaded:
            return L10n.t("未接入此 Skill", "Not loaded")
        case .nativeSymlink(_, let status):
            return status == .brokenSymlink
                ? L10n.t("原生目录悬空软链", "Broken native symlink")
                : L10n.t("原生目录软链引入", "Via native symlink")
        case .nativeEntity:
            return L10n.t("正文位于私有目录", "Entity in private dir")
        case .sharedPoolAuto(_, let status):
            return status == .disabledByConfig
                ? L10n.t("公共池 · 已配置屏蔽", "Shared · Disabled")
                : L10n.t("直读公共池自动生效", "Auto from shared pool")
        case .compatImport(_, let rootLabel, _):
            return L10n.t("经 \(rootLabel) 导入", "Via \(rootLabel)")
        case .builtInOrPlugin(_, let rootLabel, _):
            return L10n.t("只读内置 · \(rootLabel)", "Read-only · \(rootLabel)")
        }
    }

    private var sourceTooltip: String {
        switch relation {
        case .compatImport(let path, let rootLabel, _):
            return L10n.t("通过兼容目录 \(rootLabel) 间接读取：\n\(path)\n如需关闭请在「按 Agent 分布」切换导入开关。",
                          "Loaded indirectly via \(rootLabel):\n\(path)\nUse By Agent tab to toggle external imports.")
        default:
            return relation.entryPath ?? agent.displayName
        }
    }

    @ViewBuilder
    private var actionArea: some View {
        switch relation {
        case .notLoaded:
            if !record.isReadOnly && !record.hasBrokenSymlink {
                Button(action: onCreateSymlink) {
                    Label(L10n.t("创建软链", "Link"), systemImage: "link")
                        .font(DS.font(11.5, .medium))
                        .frame(maxWidth: .infinity)
                        .frame(height: 24)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .dsFastHelp(L10n.t("在 \(agent.nativeGlobalSkillsRelativePath) 创建指向正文的软链接",
                                   "Create a symlink in \(agent.nativeGlobalSkillsRelativePath)"))
            } else {
                readonlyHintTag(L10n.t("不可分发", "Unavailable"))
            }

        case .nativeSymlink:
            Button(action: onRemoveSymlink) {
                Label(L10n.t("移除软链", "Unlink"), systemImage: "link.badge.plus")
                    .font(DS.font(11.5, .medium))
                    .foregroundStyle(DS.text)
                    .frame(maxWidth: .infinity)
                    .frame(height: 24)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .dsFastHelp(L10n.t("仅删除 \(agent.nativeGlobalSkillsRelativePath) 中的软链接，保留正文",
                               "Removes only the symlink in \(agent.nativeGlobalSkillsRelativePath)"))

        case .sharedPoolAuto(_, let status):
            if agent.supportsNativeSingleDisable && agent != .antigravity {
                let isDisabled = (status == .disabledByConfig)
                Button(action: onToggleDisable) {
                    Label(
                        isDisabled ? L10n.t("恢复启用", "Enable") : L10n.t("在此屏蔽", "Disable"),
                        systemImage: isDisabled ? "checkmark.circle" : "nosign"
                    )
                    .font(DS.font(11.5, .medium))
                    .frame(maxWidth: .infinity)
                    .frame(height: 24)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(isDisabled ? DS.accent : nil)
                .dsFastHelp(L10n.t("写入 \(agent.displayName) 配置文件以单条屏蔽或恢复（自动备份）",
                                   "Toggle per-skill rule in \(agent.displayName) config (with backup)"))
            } else {
                readonlyHintTag(L10n.t("公共池自动生效", "Auto-loaded"))
            }

        case .compatImport:
            readonlyHintTag(L10n.t("兼容目录间接导入", "Indirect import"))

        case .nativeEntity:
            if !record.isReadOnly {
                Button(role: .destructive, action: onUninstallEntity) {
                    Label(L10n.t("卸载私有", "Uninstall"), systemImage: "trash")
                        .font(DS.font(11.5, .medium))
                        .frame(maxWidth: .infinity)
                        .frame(height: 24)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .dsFastHelp(L10n.t("将该私有目录移入废纸篓", "Move this private directory to Trash"))
            } else {
                readonlyHintTag(L10n.t("只读实体", "Read-only"))
            }

        case .builtInOrPlugin:
            readonlyHintTag(L10n.t("系统只读", "Built-in"))
        }
    }

    private func readonlyHintTag(_ text: String) -> some View {
        Text(text)
            .font(DS.font(11, .medium))
            .foregroundStyle(DS.faint)
            .frame(maxWidth: .infinity)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(DS.surface2.opacity(0.65)))
    }
}

// MARK: - 行组件：单 Agent 分布

private struct AgentSkillOccurrenceRow: View {
    let occ: AgentSkillOccurrence
    let onReveal: () -> Void
    let onOpenMD: () -> Void
    let onRemoveSymlink: () -> Void
    let onUninstallPrivate: () -> Void
    let onToggleDisable: () -> Void
    let onMoveToPrivate: () -> Void
    let onGlobalUninstall: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(occ.skillID)
                        .font(DS.font(13, .semibold))
                        .foregroundStyle(DS.text)
                    DSChip(occ.status.label, tone: statusTone)
                    if occ.isSymlink {
                        DSChip(L10n.t("软链", "Symlink"), tone: .accent, icon: "link")
                    }
                    if occ.isReadOnly {
                        DSChip(L10n.t("只读", "Read-only"), tone: .neutral)
                    }
                }
                Text(occ.description.isEmpty ? occ.entryPath : occ.description)
                    .font(DS.small)
                    .foregroundStyle(DS.muted)
                    .lineLimit(1)
                if let reason = occ.disabledReason {
                    Text(reason).font(DS.caption).foregroundStyle(DS.faint)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                DSIconButton("folder-open", help: L10n.t("在 Finder 显示", "Reveal in Finder"), size: 26, action: onReveal)
                if occ.status != .brokenSymlink {
                    DSIconButton("file-text", help: L10n.t("打开 SKILL.md", "Open SKILL.md"), size: 26, action: onOpenMD)
                }

                if occ.isReadOnly {
                    EmptyView()
                } else if occ.isSymlink {
                    DSButton(L10n.t("移除链接", "Unlink"), kind: .secondary, action: onRemoveSymlink)
                } else if occ.category == .userNative {
                    DSButton(L10n.t("卸载", "Uninstall"), icon: "trash-2", kind: .danger, action: onUninstallPrivate)
                } else if occ.category == .userShared || occ.category == .declared {
                    if canNativeDisable {
                        DSButton(
                            occ.status == .disabledByConfig ? L10n.t("恢复启用", "Enable") : L10n.t("在此屏蔽", "Disable"),
                            icon: occ.status == .disabledByConfig ? "check" : "ban",
                            kind: occ.status == .disabledByConfig ? .primary : .secondary,
                            action: onToggleDisable
                        )
                    } else if occ.agent != .codex {
                        DSButton(L10n.t("迁至私有", "Move Private"), kind: .secondary, action: onMoveToPrivate)
                    }
                    DSIconButton("trash-2", help: L10n.t("全局卸载", "Uninstall globally"), size: 26, action: onGlobalUninstall)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var canNativeDisable: Bool {
        if occ.agent == .antigravity { return occ.configEntryPath != nil }
        return occ.agent.supportsNativeSingleDisable
    }

    private var statusTone: DSTone {
        switch occ.status {
        case .active: return .success
        case .disabledByConfig, .disabledFile: return .neutral
        case .shadowed: return .warning
        case .brokenSymlink: return .danger
        }
    }
}

// MARK: - 行组件：体检中心

private struct HealthIssueRow: View {
    let issue: SkillHealthIssue
    let onCleanBroken: () -> Void
    let onDeduplicate: (String, Bool) -> Void
    let onMoveSuggested: (SkillAgent) -> Void
    let onReveal: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                DSChip(issue.kind.label, tone: issueTone)
                Text(issue.title)
                    .font(DS.font(13, .semibold))
                    .foregroundStyle(DS.text)
                if !issue.agents.isEmpty {
                    HStack(spacing: 3) {
                        ForEach(issue.agents.prefix(5)) { a in
                            AgentBrandIcon(agent: a, size: 13)
                                .dsFastHelp(a.displayName)
                        }
                    }
                }
                Spacer(minLength: 0)
                if issue.kind == .brokenSymlink {
                    DSButton(L10n.t("清理断链", "Remove"), icon: "trash-2", kind: .danger, action: onCleanBroken)
                } else if issue.kind == .sharedPoolToolSpecific, let target = issue.suggestedTargetAgent {
                    DSButton(L10n.t("迁至 \(target.shortName) 私有", "Move to \(target.shortName)"),
                             kind: .secondary) {
                        onMoveSuggested(target)
                    }
                }
            }

            if issue.kind == .duplicateCopy {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(issue.paths, id: \.self) { path in
                        HStack(spacing: 8) {
                            Text(path).font(DS.mono).foregroundStyle(DS.muted).lineLimit(1)
                            Spacer(minLength: 0)
                            DSIconButton("folder-open", help: L10n.t("定位", "Reveal"), size: 22) {
                                onReveal(path)
                            }
                            DSButton(L10n.t("仅保留此份", "Keep Only"), kind: .secondary) {
                                onDeduplicate(path, false)
                            }
                        }
                    }
                }
            } else {
                Text(issue.detail)
                    .font(DS.small)
                    .foregroundStyle(DS.muted)
                    .lineLimit(3)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var issueTone: DSTone {
        switch issue.kind {
        case .brokenSymlink: return .danger
        case .duplicateCopy: return .warning
        case .shadowConflict: return .warning
        case .sharedPoolToolSpecific: return .accent
        }
    }
}
