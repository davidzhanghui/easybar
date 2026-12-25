import Foundation

// MARK: - 变更错误与报告

public enum SkillMutationError: LocalizedError, Equatable {
    case readOnlyTarget(String)
    case notASymlink(String)
    case targetAlreadyExists(String)
    case sourceNotFound(String)
    case invalidSkillID(String)
    case configParseFailed(String)
    case unsupportedNativeDisable(SkillAgent, String)
    case unsupportedCrossAgentToggle(SkillAgent)
    case fileOperationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .readOnlyTarget(let path):
            return L10n.t("该 Skill 位于只读或系统内置目录，已禁止删除：\(path)",
                          "Refused to modify read-only or built-in skill: \(path)")
        case .notASymlink(let path):
            return L10n.t("目标不是软链接，已取消移除操作：\(path)",
                          "Target is not a symlink; removal canceled: \(path)")
        case .targetAlreadyExists(let path):
            return L10n.t("目标路径已存在实体文件或目录，请先处理：\(path)",
                          "Target path already exists as a real entry: \(path)")
        case .sourceNotFound(let path):
            return L10n.t("源路径不存在：\(path)", "Source path does not exist: \(path)")
        case .invalidSkillID(let id):
            return L10n.t("非法 Skill 名称，包含路径分隔符或越界字符：\(id)",
                          "Invalid skill identifier (path separator or traversal rejected): \(id)")
        case .configParseFailed(let path):
            return L10n.t("配置文件解析失败，为避免覆盖原内容已取消写入：\(path)",
                          "Failed to parse config file; aborted write to avoid overwriting it: \(path)")
        case .unsupportedNativeDisable(let agent, let detail):
            return L10n.t("\(agent.displayName) 暂不支持原生单条黑名单：\(detail)",
                          "\(agent.displayName) does not support native per-skill disabling: \(detail)")
        case .unsupportedCrossAgentToggle(let agent):
            return L10n.t("\(agent.displayName) 暂不支持直接切换该导入开关",
                          "\(agent.displayName) does not support toggling this import source directly")
        case .fileOperationFailed(let msg):
            return L10n.t("操作失败：\(msg)", "Operation failed: \(msg)")
        }
    }
}

public struct SkillMutationReport: Equatable, Sendable {
    public let summary: String
    public let affectedPaths: [String]
    public let backupPath: String?

    public init(summary: String, affectedPaths: [String] = [], backupPath: String? = nil) {
        self.summary = summary
        self.affectedPaths = affectedPaths
        self.backupPath = backupPath
    }
}

// MARK: - 安全变更执行器

/// 负责全部 Skill 文件操作与 Agent 配置修改：
/// - 实体删除一律进系统废纸篓（支持测试注入）；
/// - 修改任何配置文件前一律先写同目录 `.bak` 备份再原子写回；
/// - 不创建子进程，绝不碰系统内置只读目录。
public struct SkillMutator {
    public let homeDir: URL
    public let fileManager: FileManager
    private let trashHandler: (URL) throws -> Void

    public init(
        homeDir: URL = FileManager.default.homeDirectoryForCurrentUser,
        fileManager: FileManager = .default,
        trashItem: ((URL) throws -> Void)? = nil
    ) {
        self.homeDir = homeDir
        self.fileManager = fileManager
        self.trashHandler = trashItem ?? { url in
            var resulting: NSURL?
            try fileManager.trashItem(at: url, resultingItemURL: &resulting)
        }
    }

    // MARK: - 软链接与卸载

    /// 仅移除软链接（校验确为 symlink，绝不误删真实目录）
    public func removeSymlink(at path: String) throws -> SkillMutationReport {
        guard (try? fileManager.destinationOfSymbolicLink(atPath: path)) != nil else {
            throw SkillMutationError.notASymlink(path)
        }
        try fileManager.removeItem(atPath: path)
        return SkillMutationReport(
            summary: L10n.t("已移除软链接", "Removed symlink"),
            affectedPaths: [path]
        )
    }

    /// 卸载单 Agent 私有目录项：软链接仅删链接（不跟链误伤目标），真实目录/文件移入废纸篓
    public func uninstallPrivateSkill(at path: String, isReadOnly: Bool) throws -> SkillMutationReport {
        if isReadOnly {
            throw SkillMutationError.readOnlyTarget(path)
        }
        if (try? fileManager.destinationOfSymbolicLink(atPath: path)) != nil {
            if isPathInsideProtectedDirectory(path, followSymlink: false) {
                throw SkillMutationError.readOnlyTarget(path)
            }
            return try removeSymlink(at: path)
        }
        if isPathInsideProtectedDirectory(path, followSymlink: true) {
            throw SkillMutationError.readOnlyTarget(path)
        }
        guard fileManager.fileExists(atPath: path) else {
            throw SkillMutationError.sourceNotFound(path)
        }
        try trashHandler(URL(fileURLWithPath: path))
        return SkillMutationReport(
            summary: L10n.t("已移入废纸篓", "Moved to Trash"),
            affectedPaths: [path]
        )
    }

    /// 全局卸载：将实体移入废纸篓，自动清理全机 8 个 Agent 可写目录中指向它的软链接，
    /// 并在确认公共池内已无同名实体时同步移除 `~/.agents/.skill-lock.json` 中的对应记录
    public func uninstallGlobally(
        canonicalPath: String,
        skillID: String? = nil,
        isReadOnly: Bool
    ) throws -> SkillMutationReport {
        if isReadOnly || isPathInsideProtectedDirectory(canonicalPath, followSymlink: true) {
            throw SkillMutationError.readOnlyTarget(canonicalPath)
        }
        let targetResolved = URL(fileURLWithPath: canonicalPath).resolvingSymlinksInPath().standardizedFileURL.path
        let pointingLinks = findSymlinksPointing(to: targetResolved)
        let isGlobal = isInsideUserGlobalSkillsRoot(targetResolved)

        guard fileManager.fileExists(atPath: canonicalPath) else {
            throw SkillMutationError.sourceNotFound(canonicalPath)
        }
        try trashHandler(URL(fileURLWithPath: canonicalPath))

        var affected = [canonicalPath]
        var cleaned = 0
        for linkPath in pointingLinks {
            if (try? fileManager.destinationOfSymbolicLink(atPath: linkPath)) != nil {
                try? fileManager.removeItem(atPath: linkPath)
                affected.append(linkPath)
                cleaned += 1
            }
        }

        var lockResult: SkillLockCleanupResult = .notApplicable
        if isGlobal {
            let candidates = skillLockCandidateKeys(canonicalPath: canonicalPath, targetResolved: targetResolved, skillID: skillID)
            let sharedDir = homeDir.appendingPathComponent(".agents/skills")
            let resolvedSharedDir = sharedDir.resolvingSymlinksInPath().standardizedFileURL
            let removableKeys = candidates.filter { key in
                !sharedPoolEntryExists(key: key, in: sharedDir)
                    && !sharedPoolEntryExists(key: key, in: resolvedSharedDir)
            }
            if !removableKeys.isEmpty {
                lockResult = removeSkillLockEntriesIfPresent(keys: removableKeys)
            }
        }

        var partsZH = ["已移入废纸篓"]
        var partsEN = ["Moved to Trash"]
        if cleaned > 0 {
            partsZH.append("清理 \(cleaned) 条关联软链接")
            partsEN.append("cleaned \(cleaned) symlink(s)")
        }
        switch lockResult {
        case .removed(let lockPath):
            affected.append(lockPath)
            partsZH.append("同步清理 .skill-lock.json 记录")
            partsEN.append("removed .skill-lock.json entry")
        case .skippedCorrupt:
            partsZH.append(".skill-lock.json 解析失败已跳过")
            partsEN.append("skipped corrupt .skill-lock.json")
        case .skippedUnsafeSymlink:
            partsZH.append(".skill-lock.json 软链越界已跳过")
            partsEN.append("skipped unsafe .skill-lock.json symlink")
        case .skippedWriteFailed:
            partsZH.append(".skill-lock.json 写入失败已跳过")
            partsEN.append("failed to update .skill-lock.json")
        case .notApplicable:
            break
        }
        let summary = L10n.t(partsZH.joined(separator: "，"), partsEN.joined(separator: ", "))
        return SkillMutationReport(summary: summary, affectedPaths: affected)
    }

    /// 将指定 Skill 软链接分发到目标 Agent 的原生可写全局目录
    public func linkSkillToAgent(canonicalPath: String, skillID: String, targetAgent: SkillAgent) throws -> SkillMutationReport {
        try validateSkillID(skillID)
        guard fileManager.fileExists(atPath: canonicalPath) else {
            throw SkillMutationError.sourceNotFound(canonicalPath)
        }
        let destDir = homeDir.appendingPathComponent(targetAgent.nativeGlobalSkillsRelativePath)
        let destURL = destDir.appendingPathComponent(skillID)
        guard destURL.standardizedFileURL.deletingLastPathComponent().path == destDir.standardizedFileURL.path else {
            throw SkillMutationError.invalidSkillID(skillID)
        }
        try fileManager.createDirectory(at: destDir, withIntermediateDirectories: true)
        let srcResolved = URL(fileURLWithPath: canonicalPath).resolvingSymlinksInPath().standardizedFileURL.path

        if let existingLink = try? fileManager.destinationOfSymbolicLink(atPath: destURL.path) {
            let existingResolved = URL(fileURLWithPath: existingLink, relativeTo: destDir).resolvingSymlinksInPath().standardizedFileURL.path
            if existingResolved == srcResolved {
                return SkillMutationReport(
                    summary: L10n.t("\(targetAgent.displayName) 已存在指向该 Skill 的软链接", "\(targetAgent.displayName) already links to this skill"),
                    affectedPaths: [destURL.path]
                )
            }
            throw SkillMutationError.targetAlreadyExists(destURL.path)
        }
        if fileManager.fileExists(atPath: destURL.path) {
            let curResolved = destURL.resolvingSymlinksInPath().standardizedFileURL.path
            if curResolved == srcResolved {
                return SkillMutationReport(
                    summary: L10n.t("Skill 已位于 \(targetAgent.displayName) 原生目录", "Skill is already in \(targetAgent.displayName)'s native directory"),
                    affectedPaths: [destURL.path]
                )
            }
            throw SkillMutationError.targetAlreadyExists(destURL.path)
        }

        try fileManager.createSymbolicLink(atPath: destURL.path, withDestinationPath: srcResolved)
        return SkillMutationReport(
            summary: L10n.t("已软链到 \(targetAgent.displayName)", "Linked to \(targetAgent.displayName)"),
            affectedPaths: [destURL.path]
        )
    }

    /// 将公共池 Skill 迁出到指定 Agent 的私有目录，并清理其他目录中指向旧公共路径的软链接
    public func moveSharedSkillToPrivate(canonicalPath: String, skillID: String, targetAgent: SkillAgent) throws -> SkillMutationReport {
        try validateSkillID(skillID)
        if isPathInsideProtectedDirectory(canonicalPath, followSymlink: true) {
            throw SkillMutationError.readOnlyTarget(canonicalPath)
        }
        guard fileManager.fileExists(atPath: canonicalPath) else {
            throw SkillMutationError.sourceNotFound(canonicalPath)
        }
        let srcURL = URL(fileURLWithPath: canonicalPath)
        let srcResolved = srcURL.resolvingSymlinksInPath().standardizedFileURL.path
        let destDir = homeDir.appendingPathComponent(targetAgent.nativeGlobalSkillsRelativePath)
        let destURL = destDir.appendingPathComponent(skillID)
        guard destURL.standardizedFileURL.deletingLastPathComponent().path == destDir.standardizedFileURL.path else {
            throw SkillMutationError.invalidSkillID(skillID)
        }

        if srcResolved == destURL.standardizedFileURL.path {
            return SkillMutationReport(
                summary: L10n.t("Skill 已位于 \(targetAgent.displayName) 私有目录", "Skill is already in \(targetAgent.displayName)'s private directory"),
                affectedPaths: [destURL.path]
            )
        }

        try fileManager.createDirectory(at: destDir, withIntermediateDirectories: true)

        // 若目标位置是指向旧公共实体的软链接，先删软链再移入实体；移动失败时回滚原软链
        var removedExistingLinkTarget: String?
        if let existingLink = try? fileManager.destinationOfSymbolicLink(atPath: destURL.path) {
            let existingResolved = URL(fileURLWithPath: existingLink, relativeTo: destDir).resolvingSymlinksInPath().standardizedFileURL.path
            if existingResolved == srcResolved {
                try fileManager.removeItem(atPath: destURL.path)
                removedExistingLinkTarget = existingLink
            } else {
                throw SkillMutationError.targetAlreadyExists(destURL.path)
            }
        } else if fileManager.fileExists(atPath: destURL.path) {
            throw SkillMutationError.targetAlreadyExists(destURL.path)
        }

        let staleLinks = findSymlinksPointing(to: srcResolved)
        do {
            try fileManager.moveItem(at: srcURL, to: destURL)
        } catch {
            if let oldTarget = removedExistingLinkTarget {
                try? fileManager.createSymbolicLink(atPath: destURL.path, withDestinationPath: oldTarget)
            }
            throw error
        }

        var affected = [srcURL.path, destURL.path]
        var cleaned = 0
        for linkPath in staleLinks where linkPath != destURL.path {
            if (try? fileManager.destinationOfSymbolicLink(atPath: linkPath)) != nil {
                try? fileManager.removeItem(atPath: linkPath)
                affected.append(linkPath)
                cleaned += 1
            }
        }
        let summary = cleaned > 0
            ? L10n.t("已迁至 \(targetAgent.displayName) 私有目录，并清理 \(cleaned) 条旧软链接",
                     "Moved to \(targetAgent.displayName) private directory and cleaned \(cleaned) old symlink(s)")
            : L10n.t("已迁至 \(targetAgent.displayName) 私有目录",
                     "Moved to \(targetAgent.displayName) private directory")
        return SkillMutationReport(summary: summary, affectedPaths: affected)
    }

    // MARK: - 体检修复

    /// 批量清理悬空断链（逐条校验确为断链软链接）
    public func cleanBrokenSymlinks(paths: [String]) throws -> SkillMutationReport {
        var cleaned: [String] = []
        for path in paths {
            guard (try? fileManager.destinationOfSymbolicLink(atPath: path)) != nil else { continue }
            guard !fileManager.fileExists(atPath: path) else { continue }
            try fileManager.removeItem(atPath: path)
            cleaned.append(path)
        }
        return SkillMutationReport(
            summary: L10n.t("已清理 \(cleaned.count) 条悬空软链接", "Cleaned \(cleaned.count) broken symlink(s)"),
            affectedPaths: cleaned
        )
    }

    /// 重复物理副本去重：保留 `keepPath`，将 `removePaths` 移入废纸篓，可选重建指向 `keepPath` 的软链
    public func deduplicatePhysicalCopies(
        keepPath: String,
        removePaths: [String],
        replaceWithSymlink: Bool
    ) throws -> SkillMutationReport {
        guard fileManager.fileExists(atPath: keepPath) else {
            throw SkillMutationError.sourceNotFound(keepPath)
        }
        let keepResolved = URL(fileURLWithPath: keepPath).resolvingSymlinksInPath().standardizedFileURL.path
        var affected: [String] = []
        for path in removePaths {
            // 软链接不属于物理副本，跳过避免误送废纸篓
            if (try? fileManager.destinationOfSymbolicLink(atPath: path)) != nil { continue }
            let candResolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
            // 绝不自删保留项（即使传入路径写法不同，如包含 /..）
            if candResolved == keepResolved { continue }
            if isPathInsideProtectedDirectory(path, followSymlink: true) {
                throw SkillMutationError.readOnlyTarget(path)
            }
            guard fileManager.fileExists(atPath: path) else { continue }
            try trashHandler(URL(fileURLWithPath: path))
            affected.append(path)
            if replaceWithSymlink {
                try fileManager.createSymbolicLink(atPath: path, withDestinationPath: keepResolved)
            }
        }
        let summary = replaceWithSymlink
            ? L10n.t("已去重 \(affected.count) 份副本并替换为软链接", "Deduplicated \(affected.count) copy/copies and replaced with symlinks")
            : L10n.t("已将 \(affected.count) 份重复副本移入废纸篓", "Moved \(affected.count) duplicate copy/copies to Trash")
        return SkillMutationReport(summary: summary, affectedPaths: affected)
    }

    // MARK: - 单 Skill 配置文件屏蔽

    /// 在对应 Agent 配置文件中屏蔽或恢复单个 Skill（写前自动生成 `.bak` 备份）
    public func setSkillDisabled(
        _ disabled: Bool,
        skillID: String,
        skillMDPath: String,
        for agent: SkillAgent,
        antigravityConfigEntryPath: String? = nil
    ) throws -> SkillMutationReport {
        switch agent {
        case .codex:
            return try updateCodexSkillDisabled(disabled, skillID: skillID, skillMDPath: skillMDPath)
        case .claudeCode:
            return try updateClaudeSkillDisabled(disabled, skillID: skillID)
        case .openCode:
            return try updateOpenCodeSkillDisabled(disabled, skillID: skillID)
        case .antigravity:
            guard let entryPath = antigravityConfigEntryPath, !entryPath.isEmpty else {
                throw SkillMutationError.unsupportedNativeDisable(
                    .antigravity,
                    L10n.t("该目录为自动发现路径，skills.json 的 exclude 仅对显式挂载目录生效",
                           "This path is auto-discovered; exclude in skills.json only applies to explicitly mounted entries")
                )
            }
            return try updateAntigravityEntryExclude(disabled, skillID: skillID, rawEntryPath: entryPath)
        default:
            throw SkillMutationError.unsupportedNativeDisable(agent, agent.singleDisableHint)
        }
    }

    // MARK: - 跨 Agent 导入开关

    /// 切换指定 Agent 的跨 Agent 导入开关（写前自动 `.bak` 备份）
    public func setCrossAgentImport(enabled: Bool, for agent: SkillAgent, toolKey: String) throws -> SkillMutationReport {
        switch agent {
        case .devin:
            let url = homeDir.appendingPathComponent(".config/devin/config.json")
            var json = try loadJSONDictSafely(at: url, defaultValue: ["version": 1])
            var map = json["read_config_from"] as? [String: Any] ?? [:]
            map[toolKey] = enabled
            json["read_config_from"] = map
            let backup = try writeJSONWithBackup(json, to: url)
            return SkillMutationReport(
                summary: enabled
                    ? L10n.t("已开启 Devin 导入 \(toolKey)", "Enabled Devin import for \(toolKey)")
                    : L10n.t("已关闭 Devin 导入 \(toolKey)", "Disabled Devin import for \(toolKey)"),
                affectedPaths: [url.path],
                backupPath: backup
            )

        case .cursor:
            let url = SkillRuleRegistry.cursorSettingsURL(homeDir: homeDir)
            var json = try loadJSONDictSafely(at: url, allowJSONC: true, defaultValue: [:])
            json["cursor.agent.includeThirdParty"] = enabled
            let backup = try writeJSONWithBackup(json, to: url)
            return SkillMutationReport(
                summary: enabled
                    ? L10n.t("已开启 Cursor 第三方 Skill 导入", "Enabled Cursor third-party skill imports")
                    : L10n.t("已关闭 Cursor 第三方 Skill 导入", "Disabled Cursor third-party skill imports"),
                affectedPaths: [url.path],
                backupPath: backup
            )

        case .antigravity where toolKey == "claude":
            let url = homeDir.appendingPathComponent(".gemini/config/skills.json")
            let claudePath = homeDir.appendingPathComponent(".claude/skills").standardizedFileURL.path
            var json = try loadJSONDictSafely(at: url, defaultValue: [:])
            var entries = json["entries"] as? [[String: Any]] ?? []
            if enabled {
                let exists = entries.contains {
                    guard let p = $0["path"] as? String else { return false }
                    return SkillRuleRegistry.resolveConfigPath(p, homeDir: homeDir, baseDir: homeDir) == claudePath
                }
                if !exists {
                    entries.append(["path": claudePath, "exclude": ["synced"]])
                }
            } else {
                entries.removeAll {
                    guard let p = $0["path"] as? String else { return false }
                    return SkillRuleRegistry.resolveConfigPath(p, homeDir: homeDir, baseDir: homeDir) == claudePath
                }
            }
            json["entries"] = entries
            let backup = try writeJSONWithBackup(json, to: url)
            return SkillMutationReport(
                summary: enabled
                    ? L10n.t("已在 Antigravity 中挂载 ~/.claude/skills", "Mounted ~/.claude/skills in Antigravity")
                    : L10n.t("已从 Antigravity 移除 ~/.claude/skills 挂载", "Removed ~/.claude/skills mount from Antigravity"),
                affectedPaths: [url.path],
                backupPath: backup
            )

        default:
            throw SkillMutationError.unsupportedCrossAgentToggle(agent)
        }
    }

    // MARK: - 私有配置更新器

    private func updateCodexSkillDisabled(_ disabled: Bool, skillID: String, skillMDPath: String) throws -> SkillMutationReport {
        let url = homeDir.appendingPathComponent(".codex/config.toml")
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let normTarget = URL(fileURLWithPath: skillMDPath).standardizedFileURL.path
        let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let backup = try backupIfExists(url)

        // 按 [[...]] / [...] 拆分保留原有注释与内容
        var resultLines: [String] = []
        let lines = existing.isEmpty ? [] : existing.components(separatedBy: "\n")
        var i = 0
        while i < lines.count {
            let trimmed = SkillRuleRegistry.stripTOMLComment(lines[i]).trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[[") && trimmed.hasSuffix("]]") {
                let header = trimmed.dropFirst(2).dropLast(2).trimmingCharacters(in: .whitespaces)
                if header == "skills.config" {
                    var block: [String] = [lines[i]]
                    var j = i + 1
                    while j < lines.count {
                        let nextT = SkillRuleRegistry.stripTOMLComment(lines[j]).trimmingCharacters(in: .whitespaces)
                        if nextT.hasPrefix("[") && nextT.hasSuffix("]") { break }
                        block.append(lines[j])
                        j += 1
                    }
                    if tomlBlockMatches(block, targetPath: normTarget, targetName: skillID) {
                        // 跳过旧匹配块（若是禁用，会在末尾统一追加干净的 enabled = false 块）
                        i = j
                        continue
                    }
                    resultLines.append(contentsOf: block)
                    i = j
                    continue
                }
            }
            resultLines.append(lines[i])
            i += 1
        }

        // 移除末尾多余空行
        while let last = resultLines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            resultLines.removeLast()
        }

        if disabled {
            if !resultLines.isEmpty { resultLines.append("") }
            resultLines.append("[[skills.config]]")
            resultLines.append("path = \"\(escapeTOML(normTarget))\"")
            resultLines.append("enabled = false")
        }

        let output = resultLines.isEmpty ? "" : resultLines.joined(separator: "\n") + "\n"
        try output.write(to: url, atomically: true, encoding: .utf8)
        return SkillMutationReport(
            summary: disabled
                ? L10n.t("已在 Codex 中屏蔽 \(skillID)（重启会话生效）", "Disabled \(skillID) in Codex (restart session to apply)")
                : L10n.t("已在 Codex 中恢复 \(skillID)（重启会话生效）", "Re-enabled \(skillID) in Codex (restart session to apply)"),
            affectedPaths: [url.path],
            backupPath: backup
        )
    }

    private func tomlBlockMatches(_ block: [String], targetPath: String, targetName: String) -> Bool {
        let targetStd = URL(fileURLWithPath: targetPath).standardizedFileURL.path
        let targetResolved = URL(fileURLWithPath: targetPath).resolvingSymlinksInPath().standardizedFileURL.path
        for raw in block.dropFirst() {
            let line = SkillRuleRegistry.stripTOMLComment(raw).trimmingCharacters(in: .whitespaces)
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            let val = SkillRuleRegistry.unquoteTOML(String(line[line.index(after: eq)...]))
            if key == "path" {
                let expanded = SkillRuleRegistry.resolveConfigPath(val, homeDir: homeDir, baseDir: homeDir)
                let expandedResolved = URL(fileURLWithPath: expanded).resolvingSymlinksInPath().standardizedFileURL.path
                if expanded == targetStd || expandedResolved == targetResolved { return true }
            } else if key == "name" && val == targetName {
                return true
            }
        }
        return false
    }

    private func escapeTOML(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    private func updateClaudeSkillDisabled(_ disabled: Bool, skillID: String) throws -> SkillMutationReport {
        let url = homeDir.appendingPathComponent(".claude/settings.json")
        var json = try loadJSONDictSafely(at: url, defaultValue: [:])
        var perms = json["permissions"] as? [String: Any] ?? [:]
        var deny = perms["deny"] as? [String] ?? []
        let token = "Skill(\(skillID))"
        if disabled {
            if !deny.contains(token) { deny.append(token) }
        } else {
            deny.removeAll { $0 == token }
        }
        perms["deny"] = deny
        json["permissions"] = perms
        let backup = try writeJSONWithBackup(json, to: url)
        return SkillMutationReport(
            summary: disabled
                ? L10n.t("已在 Claude Code 中屏蔽 \(skillID)", "Disabled \(skillID) in Claude Code")
                : L10n.t("已在 Claude Code 中恢复 \(skillID)", "Re-enabled \(skillID) in Claude Code"),
            affectedPaths: [url.path],
            backupPath: backup
        )
    }

    private func updateOpenCodeSkillDisabled(_ disabled: Bool, skillID: String) throws -> SkillMutationReport {
        let url = SkillRuleRegistry.openCodePreferredConfigURL(homeDir: homeDir)
        var json = try loadJSONDictSafely(
            at: url,
            allowJSONC: true,
            defaultValue: ["$schema": "https://opencode.ai/config.json"]
        )
        // 优先兼容现有 V1 permission.skill 结构，否则使用 V2 permissions 数组
        if var perm = json["permission"] as? [String: Any], var skillMap = perm["skill"] as? [String: Any] {
            if disabled {
                if skillMap["*"] == nil { skillMap["*"] = "allow" }
                skillMap[skillID] = "deny"
            } else {
                skillMap.removeValue(forKey: skillID)
            }
            perm["skill"] = skillMap
            json["permission"] = perm
        } else {
            var perms = json["permissions"] as? [[String: Any]] ?? []
            perms.removeAll { ($0["action"] as? String) == "skill" && ($0["resource"] as? String) == skillID }
            if disabled {
                let hasStar = perms.contains { ($0["action"] as? String) == "skill" && ($0["resource"] as? String) == "*" }
                if !hasStar {
                    perms.append(["action": "skill", "resource": "*", "effect": "allow"])
                }
                perms.append(["action": "skill", "resource": skillID, "effect": "deny"])
            }
            json["permissions"] = perms
        }
        let backup = try writeJSONWithBackup(json, to: url)
        return SkillMutationReport(
            summary: disabled
                ? L10n.t("已在 OpenCode 中屏蔽 \(skillID)", "Disabled \(skillID) in OpenCode")
                : L10n.t("已在 OpenCode 中恢复 \(skillID)", "Re-enabled \(skillID) in OpenCode"),
            affectedPaths: [url.path],
            backupPath: backup
        )
    }

    private func updateAntigravityEntryExclude(_ disabled: Bool, skillID: String, rawEntryPath: String) throws -> SkillMutationReport {
        let url = homeDir.appendingPathComponent(".gemini/config/skills.json")
        var json = try loadJSONDictSafely(at: url, defaultValue: [:])
        var entries = json["entries"] as? [[String: Any]] ?? []
        let targetNorm = SkillRuleRegistry.resolveConfigPath(rawEntryPath, homeDir: homeDir, baseDir: homeDir)
        guard let idx = entries.firstIndex(where: {
            guard let p = $0["path"] as? String else { return false }
            return p == rawEntryPath || SkillRuleRegistry.resolveConfigPath(p, homeDir: homeDir, baseDir: homeDir) == targetNorm
        }) else {
            throw SkillMutationError.unsupportedNativeDisable(
                .antigravity,
                L10n.t("未在 skills.json 中找到匹配挂载条目", "Matching mount entry not found in skills.json")
            )
        }
        var exclude = entries[idx]["exclude"] as? [String] ?? []
        if disabled {
            if !exclude.contains(skillID) { exclude.append(skillID) }
        } else {
            exclude.removeAll { $0 == skillID }
        }
        entries[idx]["exclude"] = exclude
        json["entries"] = entries
        let backup = try writeJSONWithBackup(json, to: url)
        return SkillMutationReport(
            summary: disabled
                ? L10n.t("已在 Antigravity skills.json 中排除 \(skillID)", "Excluded \(skillID) in Antigravity skills.json")
                : L10n.t("已从 Antigravity skills.json 恢复 \(skillID)", "Restored \(skillID) in Antigravity skills.json"),
            affectedPaths: [url.path],
            backupPath: backup
        )
    }

    // MARK: - 通用辅助

    private func validateSkillID(_ skillID: String) throws {
        let trimmed = skillID.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty
            || skillID != trimmed
            || skillID == "."
            || skillID == ".."
            || skillID.contains("/")
            || skillID.contains("\\")
            || skillID.contains("\0")
        {
            throw SkillMutationError.invalidSkillID(skillID)
        }
    }

    private func loadJSONDictSafely(
        at url: URL,
        allowJSONC: Bool = false,
        defaultValue: [String: Any] = [:]
    ) throws -> [String: Any] {
        guard fileManager.fileExists(atPath: url.path) else {
            return defaultValue
        }
        let raw: String
        do {
            raw = try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw SkillMutationError.fileOperationFailed(error.localizedDescription)
        }
        if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return defaultValue
        }
        guard let parsed = SkillRuleRegistry.readJSONDict(at: url, allowJSONC: allowJSONC) else {
            throw SkillMutationError.configParseFailed(url.path)
        }
        return parsed
    }

    private func writeJSONWithBackup(_ json: [String: Any], to url: URL) throws -> String? {
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let backup = try backupIfExists(url)
        let data = try JSONSerialization.data(
            withJSONObject: json,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        try data.write(to: url, options: .atomic)
        return backup
    }

    private enum SkillLockCleanupResult {
        case notApplicable
        case removed(path: String)
        case skippedCorrupt
        case skippedUnsafeSymlink
        case skippedWriteFailed
    }

    private func sharedPoolEntryExists(key: String, in dir: URL) -> Bool {
        for name in [key, "\(key).disabled", "\(key).md"] {
            let path = dir.appendingPathComponent(name).path
            if fileManager.fileExists(atPath: path)
                || (try? fileManager.destinationOfSymbolicLink(atPath: path)) != nil
            {
                return true
            }
        }
        return false
    }

    private func isInsideUserGlobalSkillsRoot(_ resolvedPath: String) -> Bool {
        let relRoots = Set(SkillAgent.allCases.map(\.nativeGlobalSkillsRelativePath) + [".agents/skills"])
        for rel in relRoots {
            let rootURL = homeDir.appendingPathComponent(rel)
            let stdRoot = rootURL.standardizedFileURL.path
            let resRoot = rootURL.resolvingSymlinksInPath().standardizedFileURL.path
            if resolvedPath.hasPrefix(stdRoot + "/") || resolvedPath.hasPrefix(resRoot + "/") {
                return true
            }
        }
        return false
    }

    private func skillLockCandidateKeys(canonicalPath: String, targetResolved: String, skillID: String?) -> [String] {
        var keys: [String] = []
        for raw in [skillID, URL(fileURLWithPath: targetResolved).lastPathComponent, URL(fileURLWithPath: canonicalPath).lastPathComponent] {
            if let k = raw, !k.isEmpty, !keys.contains(k), (try? validateSkillID(k)) != nil {
                keys.append(k)
            }
        }
        return keys
    }

    /// 校验候选文件若为软链接，其目标（含悬空软链）是否严格位于 `dirResolvedPrefix` 内
    private func isSafeInsideDir(_ url: URL, dirResolvedPrefix: String) -> Bool {
        guard let dest = try? fileManager.destinationOfSymbolicLink(atPath: url.path) else {
            return true
        }
        let targetURL = URL(fileURLWithPath: dest, relativeTo: url.deletingLastPathComponent()).standardizedFileURL
        // 若目标不存在（悬空软链），直接视作不安全
        guard fileManager.fileExists(atPath: targetURL.path) else {
            return false
        }
        let resolved = targetURL.resolvingSymlinksInPath().standardizedFileURL.path
        return resolved.hasPrefix(dirResolvedPrefix)
    }

    private func removeSkillLockEntriesIfPresent(keys: [String]) -> SkillLockCleanupResult {
        let agentsDir = homeDir.appendingPathComponent(".agents")
        let agentsResolvedPrefix = agentsDir.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        let lockURL = agentsDir.appendingPathComponent(".skill-lock.json")
        guard fileManager.fileExists(atPath: lockURL.path)
            || (try? fileManager.destinationOfSymbolicLink(atPath: lockURL.path)) != nil
        else {
            return .notApplicable
        }
        if !isSafeInsideDir(lockURL, dirResolvedPrefix: agentsResolvedPrefix) {
            return .skippedUnsafeSymlink
        }
        // 目录内合法软链时写回真实目标，避免原子替换破坏软链本身
        let targetLockURL = ((try? fileManager.destinationOfSymbolicLink(atPath: lockURL.path)) != nil)
            ? lockURL.resolvingSymlinksInPath().standardizedFileURL
            : lockURL
        guard fileManager.fileExists(atPath: targetLockURL.path) else {
            return .notApplicable
        }
        var json: [String: Any]
        do {
            json = try loadJSONDictSafely(at: targetLockURL)
        } catch {
            return .skippedCorrupt
        }
        guard var skills = json["skills"] as? [String: Any] else {
            return .notApplicable
        }
        var changed = false
        for key in keys where skills.removeValue(forKey: key) != nil {
            changed = true
        }
        guard changed else {
            return .notApplicable
        }
        let backupURL = targetLockURL.deletingLastPathComponent().appendingPathComponent(targetLockURL.lastPathComponent + ".bak")
        if !isSafeInsideDir(backupURL, dirResolvedPrefix: agentsResolvedPrefix) {
            return .skippedUnsafeSymlink
        }
        json["skills"] = skills
        do {
            _ = try writeJSONWithBackup(json, to: targetLockURL)
            return .removed(path: targetLockURL.path)
        } catch {
            return .skippedWriteFailed
        }
    }

    private func backupIfExists(_ url: URL) throws -> String? {
        guard fileManager.fileExists(atPath: url.path) else { return nil }
        let backupURL = url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + ".bak")
        if fileManager.fileExists(atPath: backupURL.path) {
            try fileManager.removeItem(at: backupURL)
        }
        try fileManager.copyItem(at: url, to: backupURL)
        return backupURL.path
    }

    private func findSymlinksPointing(to resolvedTarget: String) -> [String] {
        var found: Set<String> = []
        let writableDirs = Array(Set(SkillAgent.allCases.map {
            homeDir.appendingPathComponent($0.nativeGlobalSkillsRelativePath)
        }))
        for dir in writableDirs {
            guard let children = try? fileManager.contentsOfDirectory(atPath: dir.path) else { continue }
            for name in children where !name.hasPrefix(".") {
                let candidate = dir.appendingPathComponent(name)
                guard let dest = try? fileManager.destinationOfSymbolicLink(atPath: candidate.path) else { continue }
                let resolved = URL(fileURLWithPath: dest, relativeTo: dir).resolvingSymlinksInPath().standardizedFileURL.path
                if resolved == resolvedTarget {
                    found.insert(candidate.path)
                }
            }
        }
        return found.sorted()
    }

    private func isPathInsideProtectedDirectory(_ path: String, followSymlink: Bool) -> Bool {
        let rawNorm = URL(fileURLWithPath: path).standardizedFileURL.path
        let homeNorm = homeDir.standardizedFileURL.path
        let resolvedHome = homeDir.resolvingSymlinksInPath().standardizedFileURL.path

        var candidates = [rawNorm]
        if followSymlink {
            let resolvedNorm = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
            if resolvedNorm != rawNorm { candidates.append(resolvedNorm) }
        }

        // 绝不允许删除/移动文件系统根目录、用户主目录、或任一 Agent 的 skills 根目录本身
        var exactProtected: Set<String> = ["/", homeNorm, resolvedHome]
        let relativeSkillsRoots = Set(SkillAgent.allCases.map(\.nativeGlobalSkillsRelativePath) + [".agents/skills"])
        for rel in relativeSkillsRoots {
            exactProtected.insert(homeDir.appendingPathComponent(rel).standardizedFileURL.path)
            exactProtected.insert(homeDir.appendingPathComponent(rel).resolvingSymlinksInPath().standardizedFileURL.path)
        }

        // 只读内置目录及插件缓存目录（及其所有子路径）
        let protectedSubpaths = [
            ".codex/skills/.system",
            ".cursor/skills-cursor",
            ".gemini/antigravity/builtin/skills",
            ".claude/plugins/cache",
            ".codex/plugins/cache",
            ".gemini/config/plugins",
            ".local/share/devin/cli/plugins_cache",
        ]
        var protectedPrefixes: Set<String> = ["/etc/codex/skills", "/private/etc/codex/skills"]
        for sub in protectedSubpaths {
            protectedPrefixes.insert(homeDir.appendingPathComponent(sub).standardizedFileURL.path)
            protectedPrefixes.insert(homeDir.appendingPathComponent(sub).resolvingSymlinksInPath().standardizedFileURL.path)
        }

        for cand in candidates {
            if exactProtected.contains(cand) { return true }
            if protectedPrefixes.contains(where: { cand == $0 || cand.hasPrefix($0 + "/") }) {
                return true
            }
        }
        return false
    }
}
