import XCTest
import PopBarCore
@testable import PopBarKit

@MainActor
final class SkillManagerKitTests: XCTestCase {
    private var tmpHome: URL!

    override func setUpWithError() throws {
        tmpHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("easybar-skill-kit-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpHome, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tmpHome {
            try? FileManager.default.removeItem(at: tmpHome)
        }
    }

    func testModuleRegistrationAndDefaults() {
        XCTAssertEqual(ConfigMigration.moduleDefaults["skills"], true)
        let module = ModuleRegistry.shared.module("skills")
        XCTAssertNotNil(module)
        XCTAssertEqual(module?.group, .work)
        XCTAssertEqual(module?.icon, "puzzle")
    }

    func testModelScanAndMutationInIsolatedHome() throws {
        let sharedDir = tmpHome.appendingPathComponent(".agents/skills/demo-skill")
        try FileManager.default.createDirectory(at: sharedDir, withIntermediateDirectories: true)
        try "---\nname: demo-skill\ndescription: Demo for kit test\n---\n# Demo\n"
            .write(to: sharedDir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)

        let brokenDir = tmpHome.appendingPathComponent(".commandcode/skills")
        try FileManager.default.createDirectory(at: brokenDir, withIntermediateDirectories: true)
        let brokenPath = brokenDir.appendingPathComponent("stale-link").path
        try FileManager.default.createSymbolicLink(atPath: brokenPath, withDestinationPath: "/nonexistent/demo-stale")

        let model = SkillManagerModel(
            homeDir: tmpHome,
            trashItem: { url in
                try? FileManager.default.removeItem(at: url)
            }
        )
        let snap = SkillScanner.scan(homeDir: tmpHome)
        model.snapshot = snap
        XCTAssertEqual(model.totalSkillCount, 2)
        XCTAssertEqual(model.sharedPoolCount, 1)
        XCTAssertEqual(model.issueCount, 1)
        XCTAssertEqual(model.sidebarBadge, 1)

        let ok = model.runMutationSync { mutator in
            try mutator.cleanBrokenSymlinks(paths: [brokenPath])
        }
        XCTAssertTrue(ok)
        XCTAssertEqual(model.issueCount, 0)
        XCTAssertNil(model.sidebarBadge)
        XCTAssertEqual(model.banner?.tone, .success)
    }

    func testDerivedCachesFilterMatrixAndFlattenAgentRows() throws {
        let sharedDir = tmpHome.appendingPathComponent(".agents/skills/david-alpha")
        try FileManager.default.createDirectory(at: sharedDir, withIntermediateDirectories: true)
        try "---\nname: david-alpha\ndescription: Alpha skill\n---\n# Alpha\n"
            .write(to: sharedDir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)

        let privateDir = tmpHome.appendingPathComponent(".claude/skills/beta-only")
        try FileManager.default.createDirectory(at: privateDir, withIntermediateDirectories: true)
        try "---\nname: beta-only\ndescription: Beta skill\n---\n# Beta\n"
            .write(to: privateDir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)

        let model = SkillManagerModel(homeDir: tmpHome)
        model.snapshot = SkillScanner.scan(homeDir: tmpHome)

        XCTAssertEqual(model.cachedFilteredRecords.count, 2)
        model.matrixFilter = .davidOnly
        XCTAssertEqual(model.cachedFilteredRecords.map(\.skillID), ["david-alpha"])

        model.matrixFilter = .all
        model.query = "beta"
        XCTAssertEqual(model.cachedFilteredRecords.map(\.skillID), ["beta-only"])

        model.selectedAgent = .claudeCode
        XCTAssertTrue(model.cachedAgentFlatRows.contains { if case .ruleCard(.claudeCode, _) = $0 { return true }; return false })
        XCTAssertTrue(model.cachedAgentFlatRows.contains { if case .sectionHeader = $0 { return true }; return false })
        XCTAssertTrue(model.cachedAgentFlatRows.contains { if case .occurrence(let occ, _, _) = $0 { return occ.skillID == "beta-only" }; return false })
        XCTAssertEqual(model.activeCount(for: .claudeCode), 1)
    }
}
