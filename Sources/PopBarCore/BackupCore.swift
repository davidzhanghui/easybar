import Foundation

// MARK: - 配置与数据目录自动迁移（PopBar → EasyBar）

public enum StorageDirectoryMigration {
    public enum Result: Equatable, Sendable {
        case moved
        case skippedNoLegacy
        case skippedTargetNotEmpty
    }

    /// 首次启动时将旧版 `PopBar` 数据目录无痛迁移到 `EasyBar`。
    /// - 若旧目录不存在：跳过。
    /// - 若目标目录不存在或仅为空目录（可含 `.DS_Store`）：直接移动旧目录，并修正显式指向旧 `todo` 路径的配置。
    /// - 若目标目录已有有效数据：保持原样绝不覆盖。
    @discardableResult
    public static func migrateIfNeeded(
        from legacyDir: URL,
        to newDir: URL,
        fileManager fm: FileManager = .default
    ) throws -> Result {
        var isLegacyDir: ObjCBool = false
        guard fm.fileExists(atPath: legacyDir.path, isDirectory: &isLegacyDir), isLegacyDir.boolValue else {
            return .skippedNoLegacy
        }

        if fm.fileExists(atPath: newDir.path) {
            let children = ((try? fm.contentsOfDirectory(atPath: newDir.path)) ?? [])
                .filter { $0 != ".DS_Store" }
            guard children.isEmpty else {
                return .skippedTargetNotEmpty
            }
            try fm.removeItem(at: newDir)
        } else {
            try fm.createDirectory(at: newDir.deletingLastPathComponent(), withIntermediateDirectories: true)
        }

        try fm.moveItem(at: legacyDir, to: newDir)
        rewriteLegacyTodoDirIfNeeded(in: newDir, legacyDir: legacyDir, fileManager: fm)
        return .moved
    }

    /// 如果老配置把 `todo.dir` 显式写成了旧的 `PopBar/todo`，迁移后重置为空串以自动跟随新目录。
    private static func rewriteLegacyTodoDirIfNeeded(
        in newDir: URL,
        legacyDir: URL,
        fileManager fm: FileManager
    ) {
        let configURL = newDir.appendingPathComponent("config.json")
        guard let data = try? Data(contentsOf: configURL),
              var json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              var todo = json["todo"] as? [String: Any],
              let rawDir = todo["dir"] as? String else { return }

        let trimmed = rawDir.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let expanded = (trimmed as NSString).expandingTildeInPath
        let normalizedTodo = URL(fileURLWithPath: expanded).standardizedFileURL.path
        let legacyTodo = legacyDir.appendingPathComponent("todo").standardizedFileURL.path
        guard normalizedTodo == legacyTodo else { return }

        todo["dir"] = ""
        json["todo"] = todo
        guard let updated = try? JSONSerialization.data(
            withJSONObject: json,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ) else { return }
        try? updated.write(to: configURL, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
    }
}

// MARK: - 全局一键备份与恢复核心

public enum BackupCore {
    public static let currentFormatVersion = 1
    public static let archiveRootName = "EasyBar-Backup"

    public struct Manifest: Codable, Equatable, Sendable {
        public var formatVersion: Int
        public var appName: String
        public var appVersion: String
        public var schemaVersion: Int
        public var createdAt: String
        public var includesPreferences: Bool
        public var entries: [String]
        public var fileCount: Int

        public init(
            formatVersion: Int,
            appName: String,
            appVersion: String,
            schemaVersion: Int,
            createdAt: String,
            includesPreferences: Bool,
            entries: [String],
            fileCount: Int
        ) {
            self.formatVersion = formatVersion
            self.appName = appName
            self.appVersion = appVersion
            self.schemaVersion = schemaVersion
            self.createdAt = createdAt
            self.includesPreferences = includesPreferences
            self.entries = entries
            self.fileCount = fileCount
        }
    }

    public struct InspectResult: Equatable, Sendable {
        public var manifest: Manifest
        public var archiveBytes: Int64

        public init(manifest: Manifest, archiveBytes: Int64) {
            self.manifest = manifest
            self.archiveBytes = archiveBytes
        }
    }

    public struct RestoreResult: Equatable, Sendable {
        public var manifest: Manifest
        public var previousBackupURL: URL?
        public var preferencesPlistData: Data?

        public init(manifest: Manifest, previousBackupURL: URL?, preferencesPlistData: Data?) {
            self.manifest = manifest
            self.previousBackupURL = previousBackupURL
            self.preferencesPlistData = preferencesPlistData
        }
    }

    public enum BackupError: LocalizedError, Equatable, Sendable {
        case archiveCreationFailed(String)
        case invalidArchive(String)
        case printOnlyArchive
        case unsupportedFormatVersion(Int)
        case unsafeArchiveEntry(String)
        case restoreFailed(String)

        public var errorDescription: String? {
            switch self {
            case .archiveCreationFailed(let detail):
                return detail.isEmpty
                    ? L10n.t("创建备份压缩包失败。", "Failed to create backup archive.")
                    : L10n.t("创建备份压缩包失败：\(detail)", "Failed to create backup archive: \(detail)")
            case .invalidArchive(let detail):
                return detail.isEmpty
                    ? L10n.t("所选文件不是有效的 EasyBar 备份归档。", "Selected file is not a valid EasyBar backup archive.")
                    : L10n.t("备份文件无效：\(detail)", "Invalid backup archive: \(detail)")
            case .printOnlyArchive:
                return L10n.t(
                    "这是「打印管理」模块的单独备份，请前往「打印 → 管理」页面恢复。",
                    "This is a Print-only backup archive. Please restore it in Print → Manage."
                )
            case .unsupportedFormatVersion(let v):
                return L10n.t(
                    "不支持的备份格式版本（v\(v)），请更新 EasyBar 后再试。",
                    "Unsupported backup format version (v\(v)). Please update EasyBar and try again."
                )
            case .unsafeArchiveEntry(let entry):
                return L10n.t(
                    "备份归档包含不安全的路径或链接（\(entry)），已拒绝恢复。",
                    "Backup archive contains an unsafe path or link (\(entry)); restore refused."
                )
            case .restoreFailed(let detail):
                return detail.isEmpty
                    ? L10n.t("恢复备份失败，已保持原有数据不变。", "Restore failed; existing data was kept intact.")
                    : L10n.t("恢复备份失败：\(detail)", "Restore failed: \(detail)")
            }
        }
    }

    // MARK: - 创建备份

    /// 将 `dataDirectory` 全部有效数据与可选偏好 plist 打包为 `.tar.gz` 归档（权限 `0600`）。
    @discardableResult
    public static func createBackup(
        dataDirectory: URL,
        destinationURL: URL,
        appVersion: String,
        schemaVersion: Int = ConfigMigration.currentVersion,
        preferencesPlistData: Data? = nil,
        now: Date = Date()
    ) throws -> Manifest {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory.appendingPathComponent("easybar-backup-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: workDir.path)
        defer { try? fm.removeItem(at: workDir) }

        let rootDir = workDir.appendingPathComponent(archiveRootName, isDirectory: true)
        let dataOutDir = rootDir.appendingPathComponent("data", isDirectory: true)
        try fm.createDirectory(at: dataOutDir, withIntermediateDirectories: true)

        var entries: [String] = []
        var fileCount = 0
        if fm.fileExists(atPath: dataDirectory.path) {
            let stats = try copyDataDirectory(from: dataDirectory, to: dataOutDir, fileManager: fm)
            entries = stats.entries
            fileCount = stats.fileCount
        }

        let includesPreferences: Bool
        if let plistData = preferencesPlistData, !plistData.isEmpty {
            let plistURL = rootDir.appendingPathComponent("preferences.plist")
            try plistData.write(to: plistURL, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: plistURL.path)
            includesPreferences = true
        } else {
            includesPreferences = false
        }

        let iso = ISO8601DateFormatter()
        iso.timeZone = TimeZone(secondsFromGMT: 0)
        iso.formatOptions = [.withInternetDateTime]

        let manifest = Manifest(
            formatVersion: currentFormatVersion,
            appName: "EasyBar",
            appVersion: appVersion,
            schemaVersion: schemaVersion,
            createdAt: iso.string(from: now),
            includesPreferences: includesPreferences,
            entries: entries,
            fileCount: fileCount
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let manifestData = try encoder.encode(manifest)
        let manifestURL = rootDir.appendingPathComponent("manifest.json")
        try manifestData.write(to: manifestURL, options: .atomic)

        let tempArchive = workDir.appendingPathComponent("archive.tar.gz")
        let tarResult = Shell.exec(Shell.Request(
            "/usr/bin/tar",
            ["-czf", tempArchive.path, "-C", workDir.path, archiveRootName],
            environment: ["COPYFILE_DISABLE": "1"],
            timeout: 300
        ))
        guard tarResult.ok else {
            throw BackupError.archiveCreationFailed(tarResult.error)
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tempArchive.path)

        let destParent = destinationURL.deletingLastPathComponent()
        try fm.createDirectory(at: destParent, withIntermediateDirectories: true)
        if fm.fileExists(atPath: destinationURL.path) {
            _ = try fm.replaceItemAt(destinationURL, withItemAt: tempArchive)
        } else {
            try fm.moveItem(at: tempArchive, to: destinationURL)
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destinationURL.path)

        return manifest
    }

    // MARK: - 归档预检

    /// 校验归档完整性、路径安全性与结构，并读取其中的 `manifest.json`。
    public static func inspect(archiveURL: URL) throws -> InspectResult {
        let fm = FileManager.default
        guard fm.fileExists(atPath: archiveURL.path) else {
            throw BackupError.invalidArchive(L10n.t("文件不存在", "File does not exist"))
        }
        let attrs = try? fm.attributesOfItem(atPath: archiveURL.path)
        let archiveBytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

        // 1. 类型防软硬链接检查
        let verboseOut = Shell.run("/usr/bin/tar", ["-tvzf", archiveURL.path], timeout: 60)
        guard verboseOut.ok else {
            throw BackupError.invalidArchive(verboseOut.error)
        }
        for rawLine in verboseOut.text.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            guard let first = line.first else { continue }
            if first != "-" && first != "d" {
                throw BackupError.unsafeArchiveEntry(line)
            }
        }

        // 2. 路径防穿越与结构检查
        let listOut = Shell.run("/usr/bin/tar", ["-tzf", archiveURL.path], timeout: 60)
        guard listOut.ok else {
            throw BackupError.invalidArchive(listOut.error)
        }
        let rawEntries = listOut.text
            .split(whereSeparator: \.isNewline)
            .map { String($0) }
            .filter { !$0.isEmpty }
        guard !rawEntries.isEmpty else {
            throw BackupError.invalidArchive(L10n.t("归档内容为空", "Archive is empty"))
        }

        var normalizedEntries: [String] = []
        normalizedEntries.reserveCapacity(rawEntries.count)
        for raw in rawEntries {
            if raw.hasPrefix("/") {
                throw BackupError.unsafeArchiveEntry(raw)
            }
            let normalized = raw.hasPrefix("./") ? String(raw.dropFirst(2)) : raw
            let parts = normalized.split(separator: "/", omittingEmptySubsequences: false)
            if parts.contains("..") {
                throw BackupError.unsafeArchiveEntry(raw)
            }
            normalizedEntries.append(normalized)
        }

        // 识别 Print 模块单独备份
        if normalizedEntries.allSatisfy({ $0 == "Print" || $0 == "Print/" || $0.hasPrefix("Print/") }) {
            throw BackupError.printOnlyArchive
        }

        let rootPrefix = archiveRootName + "/"
        guard normalizedEntries.allSatisfy({ $0 == archiveRootName || $0 == rootPrefix || $0.hasPrefix(rootPrefix) }) else {
            throw BackupError.invalidArchive(L10n.t("归档目录结构不符合 EasyBar 备份规范", "Archive layout does not match EasyBar backup format"))
        }

        let manifestEntryName = "\(archiveRootName)/manifest.json"
        let hasManifest = rawEntries.contains { raw in
            let norm = raw.hasPrefix("./") ? String(raw.dropFirst(2)) : raw
            return norm == manifestEntryName
        }
        guard hasManifest else {
            throw BackupError.invalidArchive(L10n.t("缺少清单文件 manifest.json", "Missing manifest.json"))
        }

        // 3. 读取并校验 manifest.json
        let manifestEntryPath = rawEntries.first { raw in
            let norm = raw.hasPrefix("./") ? String(raw.dropFirst(2)) : raw
            return norm == manifestEntryName
        } ?? manifestEntryName

        let manifestOut = Shell.run("/usr/bin/tar", ["-xOzf", archiveURL.path, manifestEntryPath], timeout: 60)
        guard manifestOut.ok else {
            throw BackupError.invalidArchive(manifestOut.error)
        }
        let manifest: Manifest
        do {
            manifest = try JSONDecoder().decode(Manifest.self, from: manifestOut.stdout)
        } catch {
            throw BackupError.invalidArchive(L10n.t("清单文件格式损坏", "Corrupted manifest.json"))
        }
        guard manifest.formatVersion >= 1 && manifest.formatVersion <= currentFormatVersion else {
            throw BackupError.unsupportedFormatVersion(manifest.formatVersion)
        }

        return InspectResult(manifest: manifest, archiveBytes: archiveBytes)
    }

    // MARK: - 恢复备份

    /// 解压校验后原子替换 `dataDirectory`，原数据保留为 `EasyBar.bak-<时间>`，失败时自动回滚。
    @discardableResult
    public static func restoreBackup(
        archiveURL: URL,
        dataDirectory: URL,
        now: Date = Date()
    ) throws -> RestoreResult {
        let inspected = try inspect(archiveURL: archiveURL)
        let fm = FileManager.default
        let parentDir = dataDirectory.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)

        // 同卷创建暂存目录，确保后续 moveItem 为同文件系统原子改名
        let stagingDir = parentDir.appendingPathComponent(".EasyBar-restore-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stagingDir.path)
        defer { try? fm.removeItem(at: stagingDir) }

        let extractOut = Shell.run("/usr/bin/tar", ["-xzf", archiveURL.path, "-C", stagingDir.path], timeout: 300)
        guard extractOut.ok else {
            throw BackupError.restoreFailed(extractOut.error)
        }

        let extractedRoot = stagingDir.appendingPathComponent(archiveRootName, isDirectory: true)
        let stagingData = extractedRoot.appendingPathComponent("data", isDirectory: true)
        var isDataDir: ObjCBool = false
        if !fm.fileExists(atPath: stagingData.path, isDirectory: &isDataDir) {
            try fm.createDirectory(at: stagingData, withIntermediateDirectories: true)
        } else if !isDataDir.boolValue {
            throw BackupError.invalidArchive(L10n.t("备份里的 data 不是目录", "Backup data entry is not a directory"))
        }

        // 校验并收紧敏感文件权限
        let configURL = stagingData.appendingPathComponent("config.json")
        if fm.fileExists(atPath: configURL.path) {
            guard let configData = try? Data(contentsOf: configURL),
                  (try? JSONSerialization.jsonObject(with: configData)) is [String: Any] else {
                throw BackupError.invalidArchive(L10n.t("备份内的 config.json 已损坏", "config.json inside backup is malformed"))
            }
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configURL.path)
        }
        tightenSensitivePermissions(in: stagingData, fileManager: fm)

        let plistURL = extractedRoot.appendingPathComponent("preferences.plist")
        let preferencesData: Data? = fm.fileExists(atPath: plistURL.path) ? (try? Data(contentsOf: plistURL)) : nil

        // 原子替换与失败回滚
        var previousBackupURL: URL?
        if fm.fileExists(atPath: dataDirectory.path) {
            let bakURL = uniqueBackupURL(in: parentDir, baseName: dataDirectory.lastPathComponent, now: now, fileManager: fm)
            do {
                try fm.moveItem(at: dataDirectory, to: bakURL)
                previousBackupURL = bakURL
            } catch {
                throw BackupError.restoreFailed(error.localizedDescription)
            }
        }

        do {
            try fm.moveItem(at: stagingData, to: dataDirectory)
        } catch {
            if let bak = previousBackupURL, fm.fileExists(atPath: bak.path), !fm.fileExists(atPath: dataDirectory.path) {
                try? fm.moveItem(at: bak, to: dataDirectory)
            }
            throw BackupError.restoreFailed(error.localizedDescription)
        }

        return RestoreResult(
            manifest: inspected.manifest,
            previousBackupURL: previousBackupURL,
            preferencesPlistData: preferencesData
        )
    }

    // MARK: - 内部辅助

    private static func copyDataDirectory(
        from sourceRoot: URL,
        to destRoot: URL,
        fileManager fm: FileManager
    ) throws -> (entries: [String], fileCount: Int) {
        let topNames = (try fm.contentsOfDirectory(atPath: sourceRoot.path)).sorted()
        var keptEntries: [String] = []
        var totalFiles = 0

        for name in topNames {
            if name == ".DS_Store" || name.hasPrefix("EasyBar.bak-") || name.hasPrefix("Print.bak-") {
                continue
            }
            let srcItem = sourceRoot.appendingPathComponent(name)
            let dstItem = destRoot.appendingPathComponent(name)
            guard let attrs = try? fm.attributesOfItem(atPath: srcItem.path),
                  let fileType = attrs[.type] as? FileAttributeType else {
                continue
            }
            if fileType == .typeSymbolicLink { continue }

            let copiedCount = try copyItemSkippingExcluded(
                from: srcItem,
                to: dstItem,
                relativePath: name,
                fileManager: fm
            )
            if copiedCount > 0 || fileType == .typeDirectory {
                keptEntries.append(name)
                totalFiles += copiedCount
            }
        }
        return (keptEntries.sorted(), totalFiles)
    }

    private static func copyItemSkippingExcluded(
        from src: URL,
        to dst: URL,
        relativePath: String,
        fileManager fm: FileManager
    ) throws -> Int {
        guard let attrs = try? fm.attributesOfItem(atPath: src.path),
              let fileType = attrs[.type] as? FileAttributeType else { return 0 }
        if fileType == .typeSymbolicLink { return 0 }

        if fileType == .typeRegular {
            try fm.copyItem(at: src, to: dst)
            return 1
        }
        guard fileType == .typeDirectory else { return 0 }

        // 排除 Print/staging 与 Print/Print.bak-*
        if relativePath == "Print/staging" || relativePath.hasPrefix("Print/Print.bak-") {
            return 0
        }

        try fm.createDirectory(at: dst, withIntermediateDirectories: true)
        if let perms = attrs[.posixPermissions] as? Int {
            try? fm.setAttributes([.posixPermissions: perms & 0o777], ofItemAtPath: dst.path)
        }

        let children = (try fm.contentsOfDirectory(atPath: src.path)).sorted()
        var count = 0
        for child in children {
            if child == ".DS_Store" { continue }
            let childRel = "\(relativePath)/\(child)"
            count += try copyItemSkippingExcluded(
                from: src.appendingPathComponent(child),
                to: dst.appendingPathComponent(child),
                relativePath: childRel,
                fileManager: fm
            )
        }
        return count
    }

    private static func tightenSensitivePermissions(in dataDir: URL, fileManager fm: FileManager) {
        for dirName in ["ClipboardHistory", "Print"] {
            let d = dataDir.appendingPathComponent(dirName)
            if fm.fileExists(atPath: d.path) {
                try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: d.path)
            }
        }
        for fileName in ["clipboard-history.json", "usage.json", "vps-snapshots.json", "Print/print.json"] {
            let f = dataDir.appendingPathComponent(fileName)
            if fm.fileExists(atPath: f.path) {
                try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: f.path)
            }
        }
    }

    private static func uniqueBackupURL(
        in parentDir: URL,
        baseName: String,
        now: Date,
        fileManager fm: FileManager
    ) -> URL {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = fmt.string(from: now)
        let prefix = "\(baseName).bak-\(stamp)"

        var candidate = parentDir.appendingPathComponent(prefix, isDirectory: true)
        var index = 1
        while fm.fileExists(atPath: candidate.path) {
            candidate = parentDir.appendingPathComponent("\(prefix)-\(index)", isDirectory: true)
            index += 1
        }
        return candidate
    }
}
