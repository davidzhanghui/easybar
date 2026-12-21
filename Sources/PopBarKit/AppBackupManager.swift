import Foundation
import PopBarCore
import PopBarDesign

/// 全局一键备份 / 恢复管理器：协调磁盘打包、白名单偏好导出与恢复后全模块热重载。
@MainActor
final class AppBackupManager: ObservableObject {
    static let shared = AppBackupManager()

    /// 需要随备份一并迁移的白名单 UserDefaults 键（不含更新缓存、临时失败标记等机器状态）
    static let preferenceKeys: [String] = [
        "PopBarPomodoroCounts",
        "PopBarTodayPinFrame",
        "deck.sidebarWidth",
        "PopBarSuggestAt",
        "PopBarSuggestedIDs",
        "PopBarReminderState",
        "PopBarReminderDeleted",
    ]

    @Published var busy: Bool = false
    @Published var statusMessage: String?
    @Published var statusTone: DSTone = .success
    @Published var lastBackupFileURL: URL?

    private init() {}

    // MARK: - 白名单偏好序列化

    static func exportPreferencesPlist(from defaults: UserDefaults = .standard) -> Data? {
        var dict: [String: Any] = [:]
        for key in preferenceKeys {
            if let value = defaults.object(forKey: key) {
                dict[key] = value
            }
        }
        guard !dict.isEmpty else { return nil }
        return try? PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }

    static func importPreferencesPlist(_ data: Data?, into defaults: UserDefaults = .standard) {
        guard let data,
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = plist as? [String: Any] else { return }
        for key in preferenceKeys {
            if let value = dict[key] {
                defaults.set(value, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
    }

    static func defaultBackupFilename(now: Date = Date()) -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyy-MM-dd"
        return "EasyBar-Backup-\(fmt.string(from: now)).tar.gz"
    }

    // MARK: - 备份 / 预检 / 恢复

    func backup(to url: URL) async {
        guard !busy else { return }
        busy = true
        statusMessage = nil
        lastBackupFileURL = nil

        // 先将内存中有节流缓存的数据落盘
        ClipboardHistory.shared.save()
        UsageStats.shared.flush()

        let dataDir = PopBarConfig.directoryURL
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        let prefsData = Self.exportPreferencesPlist()

        do {
            let manifest = try await Task.detached(priority: .userInitiated) {
                try BackupCore.createBackup(
                    dataDirectory: dataDir,
                    destinationURL: url,
                    appVersion: appVersion,
                    preferencesPlistData: prefsData
                )
            }.value

            statusTone = .success
            statusMessage = L10n.t(
                "已备份到「\(url.lastPathComponent)」（共 \(manifest.fileCount) 个文件）",
                "Backed up to “\(url.lastPathComponent)” (\(L10n.plural(manifest.fileCount, "file")))"
            )
            lastBackupFileURL = url
        } catch {
            statusTone = .danger
            statusMessage = error.localizedDescription
        }
        busy = false
    }

    func inspect(archiveURL: URL) async -> Result<BackupCore.InspectResult, Error> {
        await Task.detached(priority: .userInitiated) {
            Result { try BackupCore.inspect(archiveURL: archiveURL) }
        }.value
    }

    func restore(from url: URL) async {
        guard !busy else { return }
        busy = true
        statusMessage = nil
        lastBackupFileURL = nil

        let dataDir = PopBarConfig.directoryURL
        ConfigStore.shared.suspendWatching()

        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try BackupCore.restoreBackup(archiveURL: url, dataDirectory: dataDir)
            }.value

            Self.importPreferencesPlist(result.preferencesPlistData)
            ConfigStore.shared.resumeWatchingAndReload(forceBroadcast: true)

            TodoStore.shared.reload()
            PrintCenter.shared.reloadFromDisk()
            ClipboardHistory.shared.reloadFromDisk()
            RecordHistory.shared.reload()
            TVStore.shared.reload()
            UsageStats.shared.reload()

            statusTone = .success
            if let prev = result.previousBackupURL {
                statusMessage = L10n.t(
                    "已恢复备份；原有数据已保留为「\(prev.lastPathComponent)」",
                    "Backup restored. Previous data was saved as “\(prev.lastPathComponent)”"
                )
            } else {
                statusMessage = L10n.t("已恢复备份", "Backup restored")
            }
        } catch {
            ConfigStore.shared.resumeWatchingAndReload(forceBroadcast: false)
            statusTone = .danger
            statusMessage = error.localizedDescription
        }
        busy = false
    }
}
