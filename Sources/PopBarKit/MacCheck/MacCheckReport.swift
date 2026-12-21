import AppKit
import PopBarCore
import PopBarDesign
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 报告公共数据结构与分组辅助

enum MCReportContent {
    struct StatusCounts {
        let pass: Int
        let warning: Int
        let critical: Int
        let other: Int
        var total: Int { pass + warning + critical + other }
    }

    struct AutoSection: Identifiable {
        let category: MCCategory
        let items: [MCCheckItem]
        var id: String { category.id }
    }

    struct InteractiveEntry: Identifiable {
        let id: String
        let title: String
        let item: MCCheckItem?
    }

    struct InteractiveSummary: Equatable {
        let tested: Int
        let skipped: Int
        let unsupported: Int
        let pending: Int
        var total: Int { tested + skipped + unsupported + pending }
        var remainingUnverified: Int { skipped + pending }

        func compactText() -> String {
            var parts = [L10n.t("已实测 \(tested) / \(total)", "\(tested) / \(total) tested")]
            if skipped > 0 { parts.append(L10n.t("跳过 \(skipped)", "\(skipped) skipped")) }
            if unsupported > 0 { parts.append(L10n.t("不适用 \(unsupported)", "\(unsupported) unsupported")) }
            if pending > 0 { parts.append(L10n.t("待测 \(pending)", "\(pending) pending")) }
            return parts.joined(separator: " · ")
        }
    }

    struct AIEvaluation {
        let memoryGB: Int
        let isAppleSilicon: Bool
        let budgetGB: Int
        let sweetSpot: MCAIModelTier?
        let tiers: [MCAIModelTier]
    }

    static func statusCounts(for report: MCReport) -> StatusCounts {
        var pass = 0, warning = 0, critical = 0, other = 0
        for item in report.items {
            switch item.status {
            case .pass: pass += 1
            case .warning: warning += 1
            case .critical: critical += 1
            case .skipped, .unsupported: other += 1
            }
        }
        return StatusCounts(pass: pass, warning: warning, critical: critical, other: other)
    }

    static func autoSections(for report: MCReport) -> [AutoSection] {
        let nonInteractive = report.items.filter { $0.category != .interactive }
        var sections = MCCategory.autoCategories.compactMap { cat -> AutoSection? in
            let matched = nonInteractive.filter { $0.category == cat }
            return matched.isEmpty ? nil : AutoSection(category: cat, items: matched)
        }
        let known = Set(MCCategory.autoCategories)
        let extraCategories = Set(nonInteractive.map(\.category)).subtracting(known)
        for cat in extraCategories.sorted(by: { $0.rawValue < $1.rawValue }) {
            let matched = nonInteractive.filter { $0.category == cat }
            if !matched.isEmpty {
                sections.append(AutoSection(category: cat, items: matched))
            }
        }
        return sections
    }

    static func interactiveEntries(for report: MCReport) -> [InteractiveEntry] {
        let byID = Dictionary(report.items.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        var entries = MCInteractiveKind.allCases.map { kind in
            InteractiveEntry(id: kind.resultID, title: kind.title, item: byID[kind.resultID])
        }
        let knownIDs = Set(MCInteractiveKind.allCases.map(\.resultID))
        let extras = report.items.filter { $0.category == .interactive && !knownIDs.contains($0.id) }
        for item in extras {
            entries.append(InteractiveEntry(id: item.id, title: item.title, item: item))
        }
        return entries
    }

    static func interactiveSummary(for report: MCReport) -> InteractiveSummary {
        let entries = interactiveEntries(for: report)
        var tested = 0
        var skipped = 0
        var unsupported = 0
        var pending = 0
        for entry in entries {
            guard let item = entry.item else {
                pending += 1
                continue
            }
            switch item.status {
            case .pass, .warning, .critical:
                tested += 1
            case .skipped:
                skipped += 1
            case .unsupported:
                unsupported += 1
            }
        }
        return InteractiveSummary(tested: tested, skipped: skipped, unsupported: unsupported, pending: pending)
    }

    static func profileRows(for profile: MCDeviceProfile) -> [MCDetailPair] {
        var rows: [MCDetailPair] = [
            MCDetailPair(L10n.t("机型名称", "Model Name"), profile.marketingName),
            MCDetailPair(L10n.t("机型标识", "Model Identifier"), profile.modelIdentifier, mono: true),
            MCDetailPair(L10n.t("芯片", "Chip"), profile.chip),
            MCDetailPair(L10n.t("架构", "Architecture"), profile.architecture),
        ]

        let coreText = profile.coreTopologyDisplay
        if !coreText.isEmpty {
            rows.append(MCDetailPair(L10n.t("处理器核心", "CPU Cores"), coreText))
        }
        rows.append(MCDetailPair(L10n.t("物理内存", "Memory"), profile.memoryDisplay))
        rows.append(MCDetailPair(L10n.t("系统版本", "macOS"), profile.macOSVersion))
        rows.append(MCDetailPair(
            L10n.t("序列号", "Serial Number"),
            profile.serialNumber.isEmpty ? L10n.t("未知", "Unknown") : profile.serialNumber,
            mono: !profile.serialNumber.isEmpty
        ))

        if !profile.serialNumber.isEmpty {
            let decoded = MCSerialDecoder.decode(profile.serialNumber)
            if decoded.isRandomized {
                rows.append(MCDetailPair(
                    L10n.t("序列号特征", "Serial Format"),
                    L10n.t("10 位随机序列号（2021 年后新规，无出厂日期编码）", "10-char randomized serial (post-2021)")
                ))
            } else {
                var parts: [String] = []
                if let y = decoded.estimatedYear {
                    if let w = decoded.estimatedWeek {
                        parts.append(L10n.t("\(y) 年第 \(w) 周", "\(y) W\(w)"))
                    } else {
                        parts.append(L10n.t("\(y) 年", "\(y)"))
                    }
                }
                if let factory = decoded.factory {
                    parts.append(factory)
                }
                if !parts.isEmpty {
                    rows.append(MCDetailPair(L10n.t("序列号反推", "Serial Decode"), parts.joined(separator: " · ")))
                }
            }
        }

        if !profile.modelYear.isEmpty {
            let yearText: String
            if let age = MCSerialDecoder.estimatedAgeText(modelYear: profile.modelYear) {
                yearText = L10n.t("\(profile.modelYear)（\(age)）", "\(profile.modelYear) (\(age))")
            } else {
                yearText = profile.modelYear
            }
            rows.append(MCDetailPair(L10n.t("机型年份", "Model Year"), yearText))
        }

        if !profile.hardwareUUID.isEmpty {
            rows.append(MCDetailPair(L10n.t("硬件 UUID", "Hardware UUID"), profile.hardwareUUID, mono: true))
        }
        rows.append(MCDetailPair(L10n.t("探测耗时", "Scan Elapsed"), "\(profile.scanElapsedMs) ms", mono: true))
        return rows
    }

    static func aiEvaluation(for profile: MCDeviceProfile) -> AIEvaluation {
        let memGB = profile.memoryGB
        let isArm = profile.architecture.contains("Apple Silicon")
        return AIEvaluation(
            memoryGB: memGB,
            isAppleSilicon: isArm,
            budgetGB: MCAIAdvisor.usableBudgetGB(totalMemoryGB: memGB, isAppleSilicon: isArm),
            sweetSpot: MCAIAdvisor.sweetSpot(totalMemoryGB: memGB, isAppleSilicon: isArm),
            tiers: MCAIAdvisor.evaluate(totalMemoryGB: memGB, isAppleSilicon: isArm)
        )
    }
}

// MARK: - Markdown 报告生成器（纯文本，支持全部详细信息）

enum MCReportMarkdown {
    static func render(_ report: MCReport) -> String {
        var lines: [String] = []
        let counts = MCReportContent.statusCounts(for: report)
        let interactive = MCReportContent.interactiveEntries(for: report)
        let interactiveSum = MCReportContent.interactiveSummary(for: report)
        let generatedText = L10n.formatDate(report.generatedAt, date: .abbreviated, time: .shortened)

        lines.append("# " + L10n.t("EasyBar 硬件验机报告", "EasyBar Hardware Inspection Report"))
        lines.append("")
        let scoreScopeNote: String = {
            if interactiveSum.pending > 0 || interactiveSum.skipped > 0 {
                return L10n.t(
                    " · 仅基于已实测项目（交互测试待测 \(interactiveSum.pending) 项，跳过 \(interactiveSum.skipped) 项）",
                    " · Based on verified checks (\(interactiveSum.pending) pending, \(interactiveSum.skipped) skipped)"
                )
            }
            return ""
        }()
        let sep = L10n.colonSeparator
        lines.append("> **" + L10n.t("综合评分", "Score") + "**\(sep)\(report.score) / 100" + L10n.t("（\(report.gradeLabel)\(scoreScopeNote)）", " (\(report.gradeLabel)\(scoreScopeNote))"))
        lines.append("> **" + L10n.t("检测概览", "Summary") + "**\(sep)" + L10n.t(
            "正常 \(counts.pass) · 注意 \(counts.warning) · 严重 \(counts.critical) · 其他 \(counts.other)（共 \(counts.total) 项；\(interactiveSum.compactText())）",
            "\(counts.pass) Passed · \(counts.warning) Warning · \(counts.critical) Critical · \(counts.other) Other (\(L10n.plural(counts.total, "item")) total; \(interactiveSum.compactText()))"
        ))
        lines.append("> **" + L10n.t("生成时间", "Generated") + "**\(sep)\(generatedText) · EasyBar v\(report.appVersion) · " + L10n.t("纯本地离线检测", "Offline Local Inspection"))

        if let profile = report.profile {
            lines.append("")
            lines.append("## " + L10n.t("设备基础档案", "Device Profile"))
            lines.append("")
            lines.append("| " + L10n.t("项目", "Field") + " | " + L10n.t("数值", "Value") + " |")
            lines.append("| --- | --- |")
            for row in MCReportContent.profileRows(for: profile) {
                lines.append("| \(escapeCell(row.key)) | \(formatValueCell(row)) |")
            }
        }

        if !report.criticalRisks.isEmpty {
            let hasCritical = report.criticalRisks.contains(where: { $0.status == .critical })
            let riskHeading = hasCritical
                ? L10n.t("高风险项提示", "Critical Warnings")
                : L10n.t("过户与风险提示", "Transfer & Risk Notices")
            lines.append("")
            lines.append("## " + riskHeading)
            lines.append("")
            for item in report.criticalRisks {
                let reason = (item.riskNotice ?? item.summary).replacingOccurrences(of: "\n", with: " ")
                lines.append(L10n.t("- **\(item.title)**（\(item.status.label)）：\(reason)", "- **\(item.title)** (\(item.status.label)): \(reason)"))
            }
        }

        let sections = MCReportContent.autoSections(for: report)
        if !sections.isEmpty {
            lines.append("")
            lines.append("## " + L10n.t("系统检测明细", "System Inspection Details"))
            for section in sections {
                lines.append("")
                lines.append("### \(section.category.title)")
                for item in section.items {
                    lines.append("")
                    lines.append(L10n.t("#### \(item.title)（\(item.status.label)）", "#### \(item.title) (\(item.status.label))"))
                    if !item.summary.isEmpty {
                        lines.append("")
                        lines.append(item.summary)
                    }
                    if let notice = item.riskNotice, !notice.isEmpty, notice != item.summary {
                        lines.append("")
                        lines.append("> **\(L10n.t("风险提示", "Risk Notice"))**\(sep)\(notice)")
                    }
                    if !item.details.isEmpty {
                        lines.append("")
                        lines.append("| " + L10n.t("检测项", "Metric") + " | " + L10n.t("详细信息", "Detail") + " |")
                        lines.append("| --- | --- |")
                        for pair in item.details {
                            lines.append("| \(escapeCell(pair.key)) | \(formatValueCell(pair)) |")
                        }
                    }
                }
            }
        }

        lines.append("")
        lines.append("## " + L10n.t("硬件交互测试", "Interactive Hardware Tests"))
        lines.append("")
        lines.append(interactiveSum.compactText() + sep)
        lines.append("")
        lines.append("| " + L10n.t("测试项目", "Test") + " | " + L10n.t("状态", "Status") + " | " + L10n.t("结果摘要", "Summary") + " |")
        lines.append("| --- | --- | --- |")
        for entry in interactive {
            let statusText = entry.item?.status.label ?? L10n.t("未测试", "Not Tested")
            let summaryText = entry.item.map { $0.summary.isEmpty ? "—" : escapeCell($0.summary) } ?? "—"
            lines.append("| \(escapeCell(entry.title)) | \(escapeCell(statusText)) | \(summaryText) |")
        }

        let detailedTests = interactive.compactMap(\.item).filter { !$0.details.isEmpty || ($0.riskNotice?.isEmpty == false) }
        for item in detailedTests {
            lines.append("")
            lines.append(L10n.t("### \(item.title)（\(item.status.label)）", "### \(item.title) (\(item.status.label))"))
            if let notice = item.riskNotice, !notice.isEmpty, notice != item.summary {
                lines.append("")
                lines.append("> **\(L10n.t("风险提示", "Risk Notice"))**\(sep)\(notice)")
            }
            if !item.details.isEmpty {
                lines.append("")
                lines.append("| " + L10n.t("测试指标", "Metric") + " | " + L10n.t("详细信息", "Detail") + " |")
                lines.append("| --- | --- |")
                for pair in item.details {
                    lines.append("| \(escapeCell(pair.key)) | \(formatValueCell(pair)) |")
                }
            }
        }

        if let profile = report.profile {
            let ai = MCReportContent.aiEvaluation(for: profile)
            lines.append("")
            lines.append("## " + L10n.t("AI 本地大模型算力评估", "Local LLM Compatibility"))
            lines.append("")
            lines.append(L10n.t(
                "按 Q4_K_M 量化与典型上下文余量估算，本机物理内存 \(ai.memoryGB) GB，安全可用模型内存约 \(ai.budgetGB) GB。",
                "Estimated at Q4_K_M quantization: \(ai.memoryGB) GB total RAM with ~\(ai.budgetGB) GB usable model budget."
            ))
            if let sweet = ai.sweetSpot {
                lines.append("")
                lines.append("- **" + L10n.t("推荐甜点档", "Sweet Spot") + "**\(sep)\(sweet.name)" + L10n.t("（\(sweet.params) · \(sweet.examples)）", " (\(sweet.params) · \(sweet.examples))"))
            }
            if !ai.isAppleSilicon {
                lines.append("- **" + L10n.t("架构提醒", "Architecture Note") + "**\(sep)" + L10n.t(
                    "当前为 Intel 架构，缺少统一内存与 Apple GPU 加速，本地推理速度会明显偏慢，建议优先尝试 8B 以内小模型",
                    "Intel Mac lacks unified memory and Apple GPU acceleration; stick to models under 8B"
                ))
            }
            lines.append("")
            lines.append("| " + [
                L10n.t("档位", "Tier"),
                L10n.t("参数规模", "Params"),
                L10n.t("量化", "Quant"),
                L10n.t("需求内存", "Required RAM"),
                L10n.t("适配评估", "Fit"),
                L10n.t("代表模型", "Examples"),
                L10n.t("建议说明", "Notes"),
            ].joined(separator: " | ") + " |")
            lines.append("| --- | --- | --- | --- | --- | --- | --- |")
            for tier in ai.tiers {
                let tierName = (ai.sweetSpot?.id == tier.id) ? "\(tier.name) ★" : tier.name
                let cols = [
                    escapeCell(tierName),
                    escapeCell(tier.params),
                    "`\(escapeCell(tier.quantization))`",
                    "\(tier.requiredMemoryGB) GB",
                    escapeCell(tier.fit.label),
                    escapeCell(tier.examples),
                    escapeCell(tier.note),
                ]
                lines.append("| " + cols.joined(separator: " | ") + " |")
            }
        }

        lines.append("")
        lines.append("---")
        lines.append(L10n.t("由 EasyBar v\(report.appVersion) 生成 · 纯本地离线检测",
                            "Generated by EasyBar v\(report.appVersion) · Offline Local Inspection"))
        lines.append("")
        return lines.joined(separator: "\n")
    }

    static func escapeCell(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n", with: "<br>")
            .replacingOccurrences(of: "|", with: "\\|")
    }

    private static func formatValueCell(_ pair: MCDetailPair) -> String {
        let escaped = escapeCell(pair.value)
        if pair.mono && !pair.value.isEmpty && !pair.value.contains("\n") && !pair.value.contains("`") {
            return "`\(escaped)`"
        }
        return escaped
    }
}

// MARK: - 报告导出文档视图（用于 ImageRenderer 渲染 PNG 长图或矢量 PDF）

struct MCReportDocumentView: View {
    let report: MCReport

    var body: some View {
        let counts = MCReportContent.statusCounts(for: report)
        let sections = MCReportContent.autoSections(for: report)
        let interactive = MCReportContent.interactiveEntries(for: report)
        let interactiveSum = MCReportContent.interactiveSummary(for: report)

        VStack(alignment: .leading, spacing: 18) {
            // 顶部标题与评分
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(L10n.t("EasyBar 硬件验机报告", "EasyBar Hardware Inspection Report"))
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(Color(nsColor: NSColor(srgbRed: 0.11, green: 0.11, blue: 0.10, alpha: 1)))
                        if let p = report.profile {
                            Text("\(p.marketingName) · \(p.chip) · \(p.memoryDisplay)")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.secondary)
                            Text(L10n.t("序列号：\(p.serialNumber.isEmpty ? "未知" : p.serialNumber) · \(p.macOSVersion)",
                                        "Serial: \(p.serialNumber.isEmpty ? "Unknown" : p.serialNumber) · \(p.macOSVersion)"))
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("\(report.score)")
                            .font(.system(size: 36, weight: .heavy, design: .rounded))
                            .foregroundStyle(scoreColor)
                        Text(report.gradeLabel)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(scoreColor)
                    }
                }
                Rectangle().fill(Color.black.opacity(0.08)).frame(height: 1)
                HStack(spacing: 16) {
                    statBadge(L10n.t("正常 \(counts.pass)", "\(counts.pass) Passed"), color: Color(red: 0.18, green: 0.62, blue: 0.42))
                    statBadge(L10n.t("注意 \(counts.warning)", "\(counts.warning) Warning"), color: counts.warning > 0 ? .orange : .secondary)
                    statBadge(L10n.t("严重 \(counts.critical)", "\(counts.critical) Critical"), color: counts.critical > 0 ? .red : .secondary)
                    statBadge(interactiveSum.compactText(), color: .secondary)
                    Spacer()
                }
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: NSColor(srgbRed: 0.97, green: 0.96, blue: 0.95, alpha: 1))))

            // 设备基础档案
            if let profile = report.profile {
                sectionBox(title: L10n.t("设备基础档案", "Device Profile")) {
                    detailPairsTable(MCReportContent.profileRows(for: profile))
                }
            }

            // 重大风险与过户提醒
            if !report.criticalRisks.isEmpty {
                let hasCritical = report.criticalRisks.contains(where: { $0.status == .critical })
                VStack(alignment: .leading, spacing: 8) {
                    Text(hasCritical
                        ? L10n.t("高风险项提示", "Critical Warnings")
                        : L10n.t("过户与风险提示", "Transfer & Risk Notices"))
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(hasCritical ? Color.red : Color.orange)
                    ForEach(report.criticalRisks) { item in
                        let isCrit = item.status == .critical
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title).font(.system(size: 12.5, weight: .semibold))
                            Text(item.riskNotice ?? item.summary)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8).fill((isCrit ? Color.red : Color.orange).opacity(0.08)))
                    }
                }
            }

            // 系统检测全量明细（含所有分类与键值参数）
            if !sections.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text(L10n.t("系统检测全量明细", "System Inspection Details"))
                        .font(.system(size: 13.5, weight: .bold))
                    ForEach(sections) { section in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(section.category.title)
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(.secondary)
                            VStack(spacing: 0) {
                                ForEach(Array(section.items.enumerated()), id: \.element.id) { idx, item in
                                    if idx > 0 {
                                        Rectangle().fill(Color.black.opacity(0.08)).frame(height: 1)
                                    }
                                    detailedCheckRow(item)
                                }
                            }
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.black.opacity(0.1), lineWidth: 1))
                        }
                    }
                }
            }

            // 硬件交互测试（全部 10 项）
            sectionBox(title: L10n.t("硬件交互测试（\(interactiveSum.compactText())）",
                                     "Interactive Hardware Tests (\(interactiveSum.compactText()))")) {
                VStack(spacing: 0) {
                    ForEach(Array(interactive.enumerated()), id: \.element.id) { idx, entry in
                        if idx > 0 {
                            Rectangle().fill(Color.black.opacity(0.08)).frame(height: 1)
                        }
                        if let item = entry.item {
                            detailedCheckRow(item)
                        } else {
                            HStack(spacing: 12) {
                                Text(entry.title)
                                    .font(.system(size: 12, weight: .semibold))
                                Spacer()
                                Text(L10n.t("未测试", "Not Tested"))
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                        }
                    }
                }
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.black.opacity(0.1), lineWidth: 1))
            }

            // AI 本地大模型算力评估
            if let profile = report.profile {
                let ai = MCReportContent.aiEvaluation(for: profile)
                sectionBox(title: L10n.t("AI 本地大模型算力评估（\(ai.memoryGB) GB 内存 · 可用约 \(ai.budgetGB) GB）",
                                         "Local LLM Compatibility (\(ai.memoryGB) GB RAM · ~\(ai.budgetGB) GB usable)")) {
                    VStack(alignment: .leading, spacing: 8) {
                        if let sweet = ai.sweetSpot {
                            Text(L10n.t("推荐甜点档：\(sweet.name)（\(sweet.params) · \(sweet.examples)）",
                                        "Sweet Spot: \(sweet.name) (\(sweet.params) · \(sweet.examples))"))
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(Color(red: 0.33, green: 0.27, blue: 0.81))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if !ai.isAppleSilicon {
                            Text(L10n.t("当前为 Intel 架构，缺少统一内存与 Apple GPU 加速，本地推理速度会明显偏慢，建议优先尝试 8B 以内小模型",
                                        "Intel Mac lacks unified memory and Apple GPU acceleration; stick to models under 8B"))
                                .font(.system(size: 11))
                                .foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        VStack(spacing: 0) {
                            ForEach(Array(ai.tiers.enumerated()), id: \.element.id) { idx, tier in
                                if idx > 0 {
                                    Rectangle().fill(Color.black.opacity(0.08)).frame(height: 1)
                                }
                                HStack(alignment: .top, spacing: 10) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(tier.name).font(.system(size: 11.5, weight: .semibold))
                                            Text("\(tier.params) · \(tier.quantization) · \(tier.requiredMemoryGB) GB")
                                                .font(.system(size: 10.5, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                        }
                                        Text(tier.examples)
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                        Text(tier.note)
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    Spacer(minLength: 8)
                                    Text(tier.fit.label)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(aiFitColor(tier.fit))
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                            }
                        }
                        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.black.opacity(0.1), lineWidth: 1))
                    }
                }
            }

            // 页脚
            HStack {
                Text(L10n.t("生成时间：\(L10n.formatDate(report.generatedAt, date: .abbreviated, time: .shortened))",
                            "Generated: \(L10n.formatDate(report.generatedAt, date: .abbreviated, time: .shortened))"))
                Spacer()
                Text("EasyBar v\(report.appVersion) · " + L10n.t("纯本地离线检测", "Offline Local Inspection"))
            }
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
        }
        .padding(28)
        .frame(width: 720)
        .background(Color.white)
        .environment(\.colorScheme, .light)
    }

    @ViewBuilder
    private func sectionBox<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 13.5, weight: .bold))
            content()
        }
    }

    @ViewBuilder
    private func detailPairsTable(_ pairs: [MCDetailPair]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(pairs.enumerated()), id: \.offset) { idx, pair in
                if idx > 0 {
                    Rectangle().fill(Color.black.opacity(0.06)).frame(height: 1)
                }
                HStack(alignment: .top, spacing: 12) {
                    Text(pair.key)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(width: 155, alignment: .leading)
                    Text(pair.value)
                        .font(pair.mono ? .system(size: 11, design: .monospaced) : .system(size: 11))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.black.opacity(0.1), lineWidth: 1))
    }

    @ViewBuilder
    private func detailedCheckRow(_ item: MCCheckItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.system(size: 12, weight: .semibold))
                    if !item.summary.isEmpty {
                        Text(item.summary)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                Text(item.status.label)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(statusColor(item.status))
            }

            if let notice = item.riskNotice, !notice.isEmpty, notice != item.summary {
                Text(notice)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Color.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.red.opacity(0.07)))
            }

            if !item.details.isEmpty {
                VStack(spacing: 4) {
                    ForEach(Array(item.details.enumerated()), id: \.offset) { _, pair in
                        HStack(alignment: .top, spacing: 10) {
                            Text(pair.key)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                                .frame(width: 145, alignment: .leading)
                            Text(pair.value)
                                .font(pair.mono ? .system(size: 10.5, design: .monospaced) : .system(size: 10.5))
                                .foregroundStyle(.primary)
                                .frame(maxWidth: .infinity, alignment: .trailing)
                                .multilineTextAlignment(.trailing)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.03)))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    @ViewBuilder
    private func statBadge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(color)
    }

    private var scoreColor: Color {
        if report.score < 60 { return .red }
        if report.score < 88 { return .orange }
        return Color(red: 0.18, green: 0.62, blue: 0.42)
    }

    private func statusColor(_ s: MCStatus) -> Color {
        switch s {
        case .pass: return Color(red: 0.18, green: 0.62, blue: 0.42)
        case .warning: return .orange
        case .critical: return .red
        case .skipped, .unsupported: return .secondary
        }
    }

    private func aiFitColor(_ fit: MCAIFitLevel) -> Color {
        switch fit {
        case .smooth: return Color(red: 0.18, green: 0.62, blue: 0.42)
        case .tight: return .orange
        case .insufficient: return .secondary
        }
    }
}

// MARK: - 导出器

@MainActor
enum MCReportExporter {
    enum Format { case png, pdf, markdown }

    enum ExportError: LocalizedError {
        case renderFailed

        var errorDescription: String? {
            switch self {
            case .renderFailed:
                return L10n.t("生成报告图像或 PDF 数据失败", "Failed to render report image or PDF")
            }
        }
    }

    static func renderMarkdown(_ report: MCReport) -> String {
        MCReportMarkdown.render(report)
    }

    static func export(_ report: MCReport, format: Format, onResult: ((Result<URL, Error>) -> Void)? = nil) {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd-HHmm"
        let stamp = fmt.string(from: report.generatedAt)
        let baseName = L10n.t("EasyBar-硬件验机报告-\(stamp)", "EasyBar-MacCheck-\(stamp)")

        switch format {
        case .markdown:
            let md = MCReportMarkdown.render(report)
            let data = Data(md.utf8)
            let mdType = UTType(filenameExtension: "md") ?? .plainText
            saveData(data, suggestedName: baseName + ".md", contentType: mdType, onResult: onResult)
        case .png:
            let renderer = ImageRenderer(content: MCReportDocumentView(report: report))
            renderer.scale = 2.0
            guard let img = renderer.nsImage,
                  let tiff = img.tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff),
                  let data = rep.representation(using: .png, properties: [:]) else {
                onResult?(.failure(ExportError.renderFailed))
                return
            }
            saveData(data, suggestedName: baseName + ".png", contentType: .png, onResult: onResult)
        case .pdf:
            let renderer = ImageRenderer(content: MCReportDocumentView(report: report))
            renderer.scale = 2.0
            let pdfData = NSMutableData()
            var rendered = false
            renderer.render { size, draw in
                var box = CGRect(origin: .zero, size: size)
                guard let consumer = CGDataConsumer(data: pdfData),
                      let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return }
                ctx.beginPDFPage(nil)
                draw(ctx)
                ctx.endPDFPage()
                ctx.closePDF()
                rendered = true
            }
            guard rendered, pdfData.length > 0 else {
                onResult?(.failure(ExportError.renderFailed))
                return
            }
            saveData(pdfData as Data, suggestedName: baseName + ".pdf", contentType: .pdf, onResult: onResult)
        }
    }

    private static func saveData(_ data: Data, suggestedName: String, contentType: UTType, onResult: ((Result<URL, Error>) -> Void)?) {
        NSApp.activateForUI()
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.allowedContentTypes = [contentType]
        panel.canCreateDirectories = true
        panel.begin { resp in
            guard resp == .OK, let url = panel.url else { return }
            do {
                try data.write(to: url, options: .atomic)
                onResult?(.success(url))
            } catch {
                onResult?(.failure(error))
            }
        }
    }
}
