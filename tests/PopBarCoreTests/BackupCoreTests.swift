import XCTest
@testable import PopBarCore

final class BackupCoreTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUp() {
        super.setUp()
        root = fm.temporaryDirectory.appendingPathComponent("easybar-backup-tests-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? fm.removeItem(at: root)
        super.tearDown()
    }

    private func populateSampleData(in dir: URL) throws {
        try fm.createDirectory(at: dir.appendingPathComponent("todo"), withIntermediateDirectories: true)
        try fm.createDirectory(at: dir.appendingPathComponent("Print/jobs/1"), withIntermediateDirectories: true)
        try fm.createDirectory(at: dir.appendingPathComponent("Print/staging"), withIntermediateDirectories: true)
        try fm.createDirectory(at: dir.appendingPathComponent("Print.bak-123"), withIntermediateDirectories: true)
        try fm.createDirectory(at: dir.appendingPathComponent("EasyBar.bak-20261210-100000"), withIntermediateDirectories: true)
        try fm.createDirectory(at: dir.appendingPathComponent("ClipboardHistory"), withIntermediateDirectories: true)

        try #"{"language":"zh","apiKey":"secret-key"}"#.write(to: dir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        try "- [ ] task".write(to: dir.appendingPathComponent("todo/2026-12-11.md"), atomically: true, encoding: .utf8)
        try #"{"jobs":[]}"#.write(to: dir.appendingPathComponent("Print/print.json"), atomically: true, encoding: .utf8)
        try Data([0x25, 0x50, 0x44, 0x46]).write(to: dir.appendingPathComponent("Print/jobs/1/orig.pdf"))
        try Data([0x01, 0x02]).write(to: dir.appendingPathComponent("Print/staging/tmp.pdf"))
        try "ignored".write(to: dir.appendingPathComponent("Print.bak-123/x.txt"), atomically: true, encoding: .utf8)
        try "ignored".write(to: dir.appendingPathComponent("EasyBar.bak-20261210-100000/old.txt"), atomically: true, encoding: .utf8)
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: dir.appendingPathComponent("ClipboardHistory/a.png"))
        try Data([0x00]).write(to: dir.appendingPathComponent(".DS_Store"))
    }

    func testCreateInspectAndRestoreFullBackup() throws {
        let dataDir = root.appendingPathComponent("EasyBar", isDirectory: true)
        try populateSampleData(in: dataDir)

        let prefsPlist = try PropertyListSerialization.data(
            fromPropertyList: ["deck.sidebarWidth": 260.0, "PopBarPomodoroCounts": ["2026-12-11": 3]],
            format: .xml,
            options: 0
        )
        let archiveURL = root.appendingPathComponent("EasyBar-Backup.tar.gz")
        let manifest = try BackupCore.createBackup(
            dataDirectory: dataDir,
            destinationURL: archiveURL,
            appVersion: "3.8.5",
            preferencesPlistData: prefsPlist
        )

        // 验证备份文件权限为 0600
        let archivePerms = (try fm.attributesOfItem(atPath: archiveURL.path)[.posixPermissions] as? Int) ?? 0
        XCTAssertEqual(archivePerms & 0o777, 0o600)

        // 验证排除项未进入 manifest 且有效文件数量正确 (config.json, todo/2026-12-11.md, Print/print.json, Print/jobs/1/orig.pdf, ClipboardHistory/a.png)
        XCTAssertTrue(manifest.includesPreferences)
        XCTAssertEqual(manifest.fileCount, 5)
        XCTAssertFalse(manifest.entries.contains(".DS_Store"))
        XCTAssertFalse(manifest.entries.contains("Print.bak-123"))
        XCTAssertFalse(manifest.entries.contains("EasyBar.bak-20261210-100000"))

        let inspected = try BackupCore.inspect(archiveURL: archiveURL)
        XCTAssertEqual(inspected.manifest, manifest)
        XCTAssertGreaterThan(inspected.archiveBytes, 0)

        // 修改现网目录后执行恢复
        try #"{"language":"en"}"#.write(to: dataDir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        try "dirty".write(to: dataDir.appendingPathComponent("extra.txt"), atomically: true, encoding: .utf8)

        let restored = try BackupCore.restoreBackup(archiveURL: archiveURL, dataDirectory: dataDir)
        XCTAssertEqual(restored.manifest, manifest)

        // 旧目录保留且包含修改前的内容
        let prevBak = try XCTUnwrap(restored.previousBackupURL)
        XCTAssertTrue(fm.fileExists(atPath: prevBak.appendingPathComponent("extra.txt").path))
        XCTAssertFalse(fm.fileExists(atPath: dataDir.appendingPathComponent("extra.txt").path))

        // 还原后内容与权限校验
        let restoredCfg = try String(contentsOf: dataDir.appendingPathComponent("config.json"), encoding: .utf8)
        XCTAssertTrue(restoredCfg.contains("secret-key"))
        let cfgPerms = (try fm.attributesOfItem(atPath: dataDir.appendingPathComponent("config.json").path)[.posixPermissions] as? Int) ?? 0
        XCTAssertEqual(cfgPerms & 0o777, 0o600)

        let clipPerms = (try fm.attributesOfItem(atPath: dataDir.appendingPathComponent("ClipboardHistory").path)[.posixPermissions] as? Int) ?? 0
        XCTAssertEqual(clipPerms & 0o777, 0o700)

        XCTAssertFalse(fm.fileExists(atPath: dataDir.appendingPathComponent("Print/staging/tmp.pdf").path))
        XCTAssertTrue(fm.fileExists(atPath: dataDir.appendingPathComponent("Print/jobs/1/orig.pdf").path))

        let restoredPlistData = try XCTUnwrap(restored.preferencesPlistData)
        let restoredPlist = try XCTUnwrap(PropertyListSerialization.propertyList(from: restoredPlistData, options: [], format: nil) as? [String: Any])
        XCTAssertEqual(restoredPlist["deck.sidebarWidth"] as? Double, 260.0)
    }

    func testRejectsGarbageArchive() throws {
        let garbage = root.appendingPathComponent("garbage.tar.gz")
        try Data("not a tar".utf8).write(to: garbage)
        XCTAssertThrowsError(try BackupCore.inspect(archiveURL: garbage)) { err in
            guard case BackupCore.BackupError.invalidArchive = err else {
                XCTFail("期望 invalidArchive，实际: \(err)")
                return
            }
        }
    }

    func testRejectsPrintOnlyArchiveWithSpecificError() throws {
        let stage = root.appendingPathComponent("print-stage", isDirectory: true)
        try fm.createDirectory(at: stage.appendingPathComponent("Print"), withIntermediateDirectories: true)
        try "{}".write(to: stage.appendingPathComponent("Print/print.json"), atomically: true, encoding: .utf8)

        let printArchive = root.appendingPathComponent("Print.tar.gz")
        let out = Shell.run("/usr/bin/tar", ["-czf", printArchive.path, "-C", stage.path, "Print"])
        XCTAssertTrue(out.ok)

        XCTAssertThrowsError(try BackupCore.inspect(archiveURL: printArchive)) { err in
            XCTAssertEqual(err as? BackupCore.BackupError, .printOnlyArchive)
        }
    }

    func testRejectsPathTraversalAbsolutePathAndSymlink() throws {
        // 用 Python tarfile 构造包含非法条目的归档
        let pyScript = """
        import io, sys, tarfile
        mode, out_path = sys.argv[1], sys.argv[2]
        with tarfile.open(out_path, "w:gz") as tf:
            def add_bytes(name, data):
                info = tarfile.TarInfo(name)
                info.size = len(data)
                tf.addfile(info, io.BytesIO(data))
            manifest = b'{"formatVersion":1,"appName":"EasyBar","appVersion":"3.8.5","schemaVersion":3,"createdAt":"2026-12-11T00:00:00Z","includesPreferences":false,"entries":[],"fileCount":0}'
            add_bytes("EasyBar-Backup/manifest.json", manifest)
            if mode == "traversal":
                add_bytes("EasyBar-Backup/../../escape.txt", b"bad")
            elif mode == "absolute":
                add_bytes("/tmp/easybar-abs.txt", b"bad")
            elif mode == "symlink":
                link = tarfile.TarInfo("EasyBar-Backup/data/link")
                link.type = tarfile.SYMTYPE
                link.linkname = "/etc/passwd"
                tf.addfile(link)
        """

        for mode in ["traversal", "absolute", "symlink"] {
            let archive = root.appendingPathComponent("\(mode).tar.gz")
            let res = Shell.run("/usr/bin/python3", ["-c", pyScript, mode, archive.path])
            XCTAssertTrue(res.ok, "Python 生成 \(mode) 归档失败: \(res.stderr)")

            XCTAssertThrowsError(try BackupCore.inspect(archiveURL: archive), "应拒绝 \(mode)") { err in
                guard case BackupCore.BackupError.unsafeArchiveEntry = err else {
                    XCTFail("\(mode) 期望 unsafeArchiveEntry，实际: \(err)")
                    return
                }
            }
        }
    }

    func testRejectsUnsupportedFormatVersion() throws {
        let stage = root.appendingPathComponent("ver-stage", isDirectory: true)
        let rootDir = stage.appendingPathComponent("EasyBar-Backup", isDirectory: true)
        try fm.createDirectory(at: rootDir.appendingPathComponent("data"), withIntermediateDirectories: true)
        let badManifest = #"{"formatVersion":999,"appName":"EasyBar","appVersion":"9.0.0","schemaVersion":99,"createdAt":"2026-12-11T00:00:00Z","includesPreferences":false,"entries":[],"fileCount":0}"#
        try badManifest.write(to: rootDir.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)

        let archive = root.appendingPathComponent("future.tar.gz")
        let out = Shell.run("/usr/bin/tar", ["-czf", archive.path, "-C", stage.path, "EasyBar-Backup"])
        XCTAssertTrue(out.ok)

        XCTAssertThrowsError(try BackupCore.inspect(archiveURL: archive)) { err in
            XCTAssertEqual(err as? BackupCore.BackupError, .unsupportedFormatVersion(999))
        }
    }

    func testMalformedConfigInsideBackupKeepsOriginalDataIntact() throws {
        let dataDir = root.appendingPathComponent("EasyBar", isDirectory: true)
        try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try #"{"language":"zh"}"#.write(to: dataDir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)

        // 构造含非法 config.json 的备份
        let stage = root.appendingPathComponent("badcfg-stage", isDirectory: true)
        let backupRoot = stage.appendingPathComponent("EasyBar-Backup", isDirectory: true)
        try fm.createDirectory(at: backupRoot.appendingPathComponent("data"), withIntermediateDirectories: true)
        try "{not valid json".write(to: backupRoot.appendingPathComponent("data/config.json"), atomically: true, encoding: .utf8)
        let manifest = #"{"formatVersion":1,"appName":"EasyBar","appVersion":"3.8.5","schemaVersion":3,"createdAt":"2026-12-11T00:00:00Z","includesPreferences":false,"entries":["config.json"],"fileCount":1}"#
        try manifest.write(to: backupRoot.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)

        let archive = root.appendingPathComponent("badcfg.tar.gz")
        let out = Shell.run("/usr/bin/tar", ["-czf", archive.path, "-C", stage.path, "EasyBar-Backup"])
        XCTAssertTrue(out.ok)

        XCTAssertThrowsError(try BackupCore.restoreBackup(archiveURL: archive, dataDirectory: dataDir)) { err in
            guard case BackupCore.BackupError.invalidArchive = err else {
                XCTFail("期望 invalidArchive，实际: \(err)")
                return
            }
        }
        // 原配置应完好无损
        let intact = try String(contentsOf: dataDir.appendingPathComponent("config.json"), encoding: .utf8)
        XCTAssertEqual(intact, #"{"language":"zh"}"#)
    }
}
