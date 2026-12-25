import XCTest
@testable import PopBarCore

final class SkillManagerCoreTests: XCTestCase {
    private var tmpHome: URL!
    private var tmpProject: URL!
    private var trashedURLs: [URL] = []

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("easybar-skill-tests-\(UUID().uuidString)")
        tmpHome = base.appendingPathComponent("home")
        tmpProject = base.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: tmpHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tmpProject, withIntermediateDirectories: true)
        trashedURLs = []
    }

    override func tearDownWithError() throws {
        if let root = tmpHome?.deletingLastPathComponent() {
            try? FileManager.default.removeItem(at: root)
        }
    }

    // MARK: - Helpers

    @discardableResult
    private func createSkill(
        in dir: URL,
        id: String,
        frontmatter: String? = nil,
        body: String = "# Skill"
    ) throws -> URL {
        let skillDir = dir.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: skillDir, withIntermediateDirectories: true)
        let fm = frontmatter ?? "---\nname: \(id)\ndescription: Test skill \(id)\n---"
        let md = skillDir.appendingPathComponent("SKILL.md")
        try "\(fm)\n\n\(body)\n".write(to: md, atomically: true, encoding: .utf8)
        return skillDir
    }

    private func makeMutator() -> SkillMutator {
        SkillMutator(
            homeDir: tmpHome,
            fileManager: .default,
            trashItem: { url in
                self.trashedURLs.append(url)
                if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                }
            }
        )
    }

    // MARK: - Frontmatter Parsing

    func testParseFrontmatterHandlesFoldedDescriptionAndFlags() {
        let md = """
        ---
        name: my-cool-skill
        description: >-
          First line of description
          second line here.
        disable-model-invocation: true
        triggers: ["user"]
        metadata:
          opencode/autoinvoke: false
        ---

        # Body
        """
        let parsed = SkillScanner.parseFrontmatter(md)
        XCTAssertEqual(parsed.name, "my-cool-skill")
        XCTAssertEqual(parsed.description, "First line of description second line here.")
        XCTAssertTrue(parsed.disableModelInvocation)
        XCTAssertEqual(parsed.triggers, ["user"])
        XCTAssertEqual(parsed.openCodeAutoInvoke, false)
    }

    func testParseFrontmatterHandlesQuotedSingleLine() {
        let md = """
        ---
        name: "quoted-skill"
        description: 'Does something useful'
        ---
        """
        let parsed = SkillScanner.parseFrontmatter(md)
        XCTAssertEqual(parsed.name, "quoted-skill")
        XCTAssertEqual(parsed.description, "Does something useful")
        XCTAssertFalse(parsed.disableModelInvocation)
        XCTAssertNil(parsed.openCodeAutoInvoke)
    }

    // MARK: - Rule Registry & Cross-Agent Isolation

    func testClaudeCodeDoesNotReadSharedAgentsPool() throws {
        let sharedDir = tmpHome.appendingPathComponent(".agents/skills")
        let claudeDir = tmpHome.appendingPathComponent(".claude/skills")
        try createSkill(in: sharedDir, id: "shared-only")
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)

        let snap = SkillScanner.scan(homeDir: tmpHome)
        let record = try XCTUnwrap(snap.records.first { $0.skillID == "shared-only" })

        XCTAssertNil(record.effectiveStatus(for: .claudeCode))
        XCTAssertEqual(record.effectiveStatus(for: .codex), .active)
        XCTAssertEqual(record.effectiveStatus(for: .cursor), .active)
        XCTAssertEqual(record.effectiveStatus(for: .antigravity), .active)
        XCTAssertEqual(record.effectiveStatus(for: .openCode), .active)
        XCTAssertEqual(record.effectiveStatus(for: .devin), .active)
        XCTAssertNil(record.effectiveStatus(for: .commandCode))
        XCTAssertNil(record.effectiveStatus(for: .pi))
    }

    func testShadowConflictWhenProjectOverridesGlobal() throws {
        let globalAgents = tmpHome.appendingPathComponent(".agents/skills")
        let projectAgents = tmpProject.appendingPathComponent(".agents/skills")
        let globalSkill = try createSkill(in: globalAgents, id: "deploy")
        let projectSkill = try createSkill(in: projectAgents, id: "deploy")

        let snap = SkillScanner.scan(homeDir: tmpHome, projectDir: tmpProject)
        let codexOccs = snap.occurrences(for: .codex).filter { $0.skillID == "deploy" }
        XCTAssertEqual(codexOccs.count, 2)

        let projectOcc = try XCTUnwrap(codexOccs.first { $0.canonicalPath == projectSkill.resolvingSymlinksInPath().path })
        let globalOcc = try XCTUnwrap(codexOccs.first { $0.canonicalPath == globalSkill.resolvingSymlinksInPath().path })
        XCTAssertEqual(projectOcc.status, .active)
        XCTAssertEqual(globalOcc.status, .shadowed)
        XCTAssertTrue(snap.healthIssues.contains { $0.kind == .shadowConflict && $0.skillID == "deploy" })
    }

    func testBrokenSymlinkAndDuplicatePhysicalCopyDetection() throws {
        let shared = tmpHome.appendingPathComponent(".agents/skills")
        let gemini = tmpHome.appendingPathComponent(".gemini/config/skills")
        let cmd = tmpHome.appendingPathComponent(".commandcode/skills")
        try createSkill(in: shared, id: "dup-skill")
        try createSkill(in: gemini, id: "dup-skill")
        try FileManager.default.createDirectory(at: cmd, withIntermediateDirectories: true)

        let brokenLink = cmd.appendingPathComponent("ghost-skill")
        try FileManager.default.createSymbolicLink(
            atPath: brokenLink.path,
            withDestinationPath: shared.appendingPathComponent("non-existent").path
        )

        let snap = SkillScanner.scan(homeDir: tmpHome)
        XCTAssertTrue(snap.healthIssues.contains { $0.kind == .brokenSymlink && $0.skillID == "ghost-skill" })
        XCTAssertTrue(snap.healthIssues.contains { $0.kind == .duplicateCopy && $0.skillID == "dup-skill" })
    }

    func testOpenCodeRootMarkdownDiscoveryAndJSONCParsing() throws {
        let ocConfigDir = tmpHome.appendingPathComponent(".config/opencode")
        let ocSkillsDir = ocConfigDir.appendingPathComponent("skills")
        let extraDir = tmpHome.appendingPathComponent("extra-skills")
        try FileManager.default.createDirectory(at: ocSkillsDir, withIntermediateDirectories: true)
        try createSkill(in: extraDir, id: "extra-one")
        try createSkill(in: extraDir, id: "blocked-one")

        try "---\nname: quick-review\ndescription: Single md skill\n---\nBody\n"
            .write(to: ocSkillsDir.appendingPathComponent("quick-review.md"), atomically: true, encoding: .utf8)

        let jsonc = """
        {
          // V2 permissions with comment and trailing comma
          "skills": ["~/extra-skills",],
          "permissions": [
            { "action": "skill", "resource": "*", "effect": "allow" },
            { "action": "skill", "resource": "blocked-one", "effect": "deny" },
          ],
        }
        """
        try jsonc.write(to: ocConfigDir.appendingPathComponent("opencode.jsonc"), atomically: true, encoding: .utf8)

        let snap = SkillScanner.scan(homeDir: tmpHome)
        let ocOccs = snap.occurrences(for: .openCode)
        XCTAssertEqual(ocOccs.first { $0.skillID == "quick-review" }?.status, .active)
        XCTAssertEqual(ocOccs.first { $0.skillID == "extra-one" }?.status, .active)
        XCTAssertEqual(ocOccs.first { $0.skillID == "blocked-one" }?.status, .disabledByConfig)
    }

    func testAntigravitySkillsJSONExcludeAndCursorThirdPartyToggle() throws {
        let claudeDir = tmpHome.appendingPathComponent(".claude/skills")
        let geminiDir = tmpHome.appendingPathComponent(".gemini/config")
        try createSkill(in: claudeDir, id: "kept-claude")
        try createSkill(in: claudeDir, id: "excluded-claude")
        try FileManager.default.createDirectory(at: geminiDir, withIntermediateDirectories: true)

        let skillsJSON = """
        {
          "entries": [
            { "path": "\(claudeDir.path)", "exclude": ["excluded-claude"] }
          ]
        }
        """
        try skillsJSON.write(to: geminiDir.appendingPathComponent("skills.json"), atomically: true, encoding: .utf8)

        // Cursor disables third-party imports
        let cursorUserDir = tmpHome.appendingPathComponent("Library/Application Support/Cursor/User")
        try FileManager.default.createDirectory(at: cursorUserDir, withIntermediateDirectories: true)
        try "{\"cursor.agent.includeThirdParty\": false}"
            .write(to: cursorUserDir.appendingPathComponent("settings.json"), atomically: true, encoding: .utf8)

        let snap = SkillScanner.scan(homeDir: tmpHome)
        let agyOccs = snap.occurrences(for: .antigravity)
        XCTAssertEqual(agyOccs.first { $0.skillID == "kept-claude" }?.status, .active)
        XCTAssertNil(agyOccs.first { $0.skillID == "excluded-claude" })

        let cursorOccs = snap.occurrences(for: .cursor)
        XCTAssertNil(cursorOccs.first { $0.skillID == "kept-claude" })
        let cursorStatus = SkillRuleRegistry.readCrossAgentImportStatus(for: .cursor, homeDir: tmpHome)
        XCTAssertFalse(cursorStatus.items.first?.enabled ?? true)
    }

    // MARK: - Mutator Safety & Config Round-Trips

    func testCodexDisableAndEnableCreatesBackupAndPreservesComments() throws {
        let codexDir = tmpHome.appendingPathComponent(".codex")
        let sharedDir = tmpHome.appendingPathComponent(".agents/skills")
        let skill = try createSkill(in: sharedDir, id: "alpha")
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        let tomlURL = codexDir.appendingPathComponent("config.toml")
        let initial = """
        # Keep this comment
        model = "gpt-test"

        [[skills.config]]
        path = "/some/other/SKILL.md"
        enabled = false
        """
        try initial.write(to: tomlURL, atomically: true, encoding: .utf8)

        let mutator = makeMutator()
        let skillMDPath = skill.appendingPathComponent("SKILL.md").path
        let disableReport = try mutator.setSkillDisabled(true, skillID: "alpha", skillMDPath: skillMDPath, for: .codex)
        XCTAssertNotNil(disableReport.backupPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: disableReport.backupPath!))

        let disabledText = try String(contentsOf: tomlURL, encoding: .utf8)
        XCTAssertTrue(disabledText.contains("# Keep this comment"))
        XCTAssertTrue(disabledText.contains(skillMDPath))
        XCTAssertTrue(disabledText.contains("/some/other/SKILL.md"))

        let rulesAfterDisable = SkillRuleRegistry.readDisabledRules(for: .codex, homeDir: tmpHome)
        XCTAssertTrue(rulesAfterDisable.disabledSkillMDPaths.contains(skillMDPath))

        _ = try mutator.setSkillDisabled(false, skillID: "alpha", skillMDPath: skillMDPath, for: .codex)
        let rulesAfterEnable = SkillRuleRegistry.readDisabledRules(for: .codex, homeDir: tmpHome)
        XCTAssertFalse(rulesAfterEnable.disabledSkillMDPaths.contains(skillMDPath))
        XCTAssertTrue(rulesAfterEnable.disabledSkillMDPaths.contains("/some/other/SKILL.md"))
    }

    func testClaudeDisableAndEnableSettingsJSONRoundTrip() throws {
        let claudeDir = tmpHome.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let settingsURL = claudeDir.appendingPathComponent("settings.json")
        try "{\"permissions\":{\"allow\":[\"Bash(ls)\"]},\"customKey\":\"keep\"}"
            .write(to: settingsURL, atomically: true, encoding: .utf8)

        let mutator = makeMutator()
        _ = try mutator.setSkillDisabled(true, skillID: "beta", skillMDPath: "/x/beta/SKILL.md", for: .claudeCode)
        let rules = SkillRuleRegistry.readDisabledRules(for: .claudeCode, homeDir: tmpHome)
        XCTAssertTrue(rules.disabledSkillNames.contains("beta"))

        let raw = try Data(contentsOf: settingsURL)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: raw) as? [String: Any])
        XCTAssertEqual(json["customKey"] as? String, "keep")

        _ = try mutator.setSkillDisabled(false, skillID: "beta", skillMDPath: "/x/beta/SKILL.md", for: .claudeCode)
        XCTAssertFalse(SkillRuleRegistry.readDisabledRules(for: .claudeCode, homeDir: tmpHome).disabledSkillNames.contains("beta"))
    }

    func testDevinCrossAgentTogglePersistsReadConfigFrom() throws {
        let mutator = makeMutator()
        _ = try mutator.setCrossAgentImport(enabled: false, for: .devin, toolKey: "claude")
        let status = SkillRuleRegistry.readCrossAgentImportStatus(for: .devin, homeDir: tmpHome)
        let claudeItem = try XCTUnwrap(status.items.first { $0.toolKey == "claude" })
        XCTAssertFalse(claudeItem.enabled)

        let codexItem = try XCTUnwrap(status.items.first { $0.toolKey == "codex" })
        XCTAssertTrue(codexItem.enabled)
    }

    func testGlobalUninstallRemovesEntityAndAllPointingSymlinks() throws {
        let shared = tmpHome.appendingPathComponent(".agents/skills")
        let claude = tmpHome.appendingPathComponent(".claude/skills")
        let cursor = tmpHome.appendingPathComponent(".cursor/skills")
        let entity = try createSkill(in: shared, id: "common-tool")
        try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cursor, withIntermediateDirectories: true)

        let claudeLink = claude.appendingPathComponent("common-tool")
        let cursorLink = cursor.appendingPathComponent("common-tool")
        try FileManager.default.createSymbolicLink(atPath: claudeLink.path, withDestinationPath: entity.path)
        try FileManager.default.createSymbolicLink(atPath: cursorLink.path, withDestinationPath: entity.path)

        let mutator = makeMutator()
        let report = try mutator.uninstallGlobally(canonicalPath: entity.path, isReadOnly: false)
        XCTAssertEqual(trashedURLs.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: claudeLink.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cursorLink.path))
        XCTAssertTrue(report.affectedPaths.contains(claudeLink.path))
        XCTAssertTrue(report.affectedPaths.contains(cursorLink.path))
    }

    func testReadOnlySkillCannotBeUninstalled() throws {
        let builtin = tmpHome.appendingPathComponent(".cursor/skills-cursor")
        let skill = try createSkill(in: builtin, id: "builtin-one")
        let mutator = makeMutator()
        XCTAssertThrowsError(try mutator.uninstallPrivateSkill(at: skill.path, isReadOnly: true))
        XCTAssertThrowsError(try mutator.uninstallGlobally(canonicalPath: skill.path, isReadOnly: true))
        XCTAssertTrue(FileManager.default.fileExists(atPath: skill.path))
    }

    func testLinkAndMoveSharedToPrivate() throws {
        let shared = tmpHome.appendingPathComponent(".agents/skills")
        let entity = try createSkill(in: shared, id: "cursor-only")
        let mutator = makeMutator()

        // Link to Claude and Cursor first
        _ = try mutator.linkSkillToAgent(canonicalPath: entity.path, skillID: "cursor-only", targetAgent: .claudeCode)
        _ = try mutator.linkSkillToAgent(canonicalPath: entity.path, skillID: "cursor-only", targetAgent: .cursor)
        let claudeLink = tmpHome.appendingPathComponent(".claude/skills/cursor-only")
        let cursorPath = tmpHome.appendingPathComponent(".cursor/skills/cursor-only")
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: claudeLink.path))

        // Move from shared pool to Cursor private directory
        _ = try mutator.moveSharedSkillToPrivate(canonicalPath: entity.path, skillID: "cursor-only", targetAgent: .cursor)
        XCTAssertFalse(FileManager.default.fileExists(atPath: entity.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: cursorPath.appendingPathComponent("SKILL.md").path))
        XCTAssertNil(try? FileManager.default.destinationOfSymbolicLink(atPath: cursorPath.path))
        // Dangling symlink in Claude should have been cleaned up
        XCTAssertFalse(FileManager.default.fileExists(atPath: claudeLink.path))
    }

    func testCleanBrokenSymlinksAndDeduplicateCopies() throws {
        let shared = tmpHome.appendingPathComponent(".agents/skills")
        let gemini = tmpHome.appendingPathComponent(".gemini/config/skills")
        let keep = try createSkill(in: shared, id: "dup")
        let dup = try createSkill(in: gemini, id: "dup")

        let broken = tmpHome.appendingPathComponent(".pi/agent/skills/stale")
        try FileManager.default.createDirectory(at: broken.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: broken.path, withDestinationPath: "/nonexistent/path/xyz")

        let mutator = makeMutator()
        _ = try mutator.cleanBrokenSymlinks(paths: [broken.path])
        XCTAssertNil(try? FileManager.default.destinationOfSymbolicLink(atPath: broken.path))

        _ = try mutator.deduplicatePhysicalCopies(keepPath: keep.path, removePaths: [dup.path], replaceWithSymlink: false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: keep.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dup.path))
    }

    func testGlobalSkillRelationsDistinguishNativeSymlinkSharedPoolAndCompatImport() throws {
        let shared = tmpHome.appendingPathComponent(".agents/skills")
        let claude = tmpHome.appendingPathComponent(".claude/skills")
        let gemini = tmpHome.appendingPathComponent(".gemini/config")
        let sharedEntity = try createSkill(in: shared, id: "demo-shared")
        try createSkill(in: claude, id: "claude-only")
        try FileManager.default.createSymbolicLink(
            atPath: claude.appendingPathComponent("demo-shared").path,
            withDestinationPath: sharedEntity.path
        )
        try FileManager.default.createDirectory(at: gemini, withIntermediateDirectories: true)
        let skillsJSON = """
        {
          "entries": [
            { "path": "\(claude.path)" }
          ]
        }
        """
        try skillsJSON.write(to: gemini.appendingPathComponent("skills.json"), atomically: true, encoding: .utf8)

        let snap = SkillScanner.scan(homeDir: tmpHome)

        let sharedRecord = try XCTUnwrap(snap.records.first { $0.skillID == "demo-shared" })
        if case .nativeSymlink(let linkPath, .active) = sharedRecord.relation(for: .claudeCode) {
            XCTAssertEqual(linkPath, claude.appendingPathComponent("demo-shared").path)
        } else {
            XCTFail("Expected Claude Code to be nativeSymlink, got \(sharedRecord.relation(for: .claudeCode))")
        }
        XCTAssertTrue(sharedRecord.isSymlinked(in: .claudeCode))

        for autoAgent in [SkillAgent.codex, .cursor, .antigravity, .openCode, .devin] {
            if case .sharedPoolAuto = sharedRecord.relation(for: autoAgent) {
                XCTAssertFalse(sharedRecord.isSymlinked(in: autoAgent), "\(autoAgent) should not be misclassified as native symlink")
            } else {
                XCTFail("Expected \(autoAgent) to be sharedPoolAuto, got \(sharedRecord.relation(for: autoAgent))")
            }
        }
        XCTAssertEqual(sharedRecord.relation(for: .commandCode), .notLoaded)
        XCTAssertEqual(sharedRecord.relation(for: .pi), .notLoaded)

        let claudeRecord = try XCTUnwrap(snap.records.first { $0.skillID == "claude-only" })
        if case .nativeEntity(_, .active) = claudeRecord.relation(for: .claudeCode) {} else {
            XCTFail("Expected Claude Code to be nativeEntity, got \(claudeRecord.relation(for: .claudeCode))")
        }
        for compatAgent in [SkillAgent.cursor, .openCode, .devin, .antigravity] {
            if case .compatImport = claudeRecord.relation(for: compatAgent) {} else {
                XCTFail("Expected \(compatAgent) to be compatImport, got \(claudeRecord.relation(for: compatAgent))")
            }
        }
        XCTAssertEqual(claudeRecord.relation(for: .codex), .notLoaded)
    }

    // MARK: - 安全边界加固测试

    func testInvalidSkillIDBlocksPathTraversal() throws {
        let shared = tmpHome.appendingPathComponent(".agents/skills")
        let entity = try createSkill(in: shared, id: "safe-skill")
        let mutator = makeMutator()

        for badID in ["", "   ", ".", "..", "../escape", "nested/name", "a\\b", " pad "] {
            XCTAssertThrowsError(
                try mutator.linkSkillToAgent(canonicalPath: entity.path, skillID: badID, targetAgent: .claudeCode),
                "Expected invalidSkillID for linkSkillToAgent with '\(badID)'"
            ) { err in
                XCTAssertEqual(err as? SkillMutationError, .invalidSkillID(badID))
            }
            XCTAssertThrowsError(
                try mutator.moveSharedSkillToPrivate(canonicalPath: entity.path, skillID: badID, targetAgent: .claudeCode),
                "Expected invalidSkillID for moveSharedSkillToPrivate with '\(badID)'"
            ) { err in
                XCTAssertEqual(err as? SkillMutationError, .invalidSkillID(badID))
            }
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: entity.path))
    }

    func testProtectedDirectoryBlocksSymlinkEscapeAndSkillsRootDeletion() throws {
        let claudeRoot = tmpHome.appendingPathComponent(".claude/skills")
        let builtinDir = tmpHome.appendingPathComponent(".cursor/skills-cursor")
        try FileManager.default.createDirectory(at: claudeRoot, withIntermediateDirectories: true)
        let builtinSkill = try createSkill(in: builtinDir, id: "builtin-one")

        let escapeLink = claudeRoot.appendingPathComponent("sneaky-link")
        try FileManager.default.createSymbolicLink(atPath: escapeLink.path, withDestinationPath: builtinSkill.path)

        let mutator = makeMutator()
        // 禁止删除 Agent 的 skills 根目录本身
        XCTAssertThrowsError(try mutator.uninstallPrivateSkill(at: claudeRoot.path, isReadOnly: false)) { err in
            XCTAssertEqual(err as? SkillMutationError, .readOnlyTarget(claudeRoot.path))
        }
        // 全局卸载跟链指向只读内置目录时必须拒绝
        XCTAssertThrowsError(try mutator.uninstallGlobally(canonicalPath: escapeLink.path, isReadOnly: false)) { err in
            XCTAssertEqual(err as? SkillMutationError, .readOnlyTarget(escapeLink.path))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: builtinSkill.path))
        XCTAssertTrue(trashedURLs.isEmpty)
        // 但在用户可写目录下移除指向只读目标的软链本身应被允许且不伤害目标
        _ = try mutator.uninstallPrivateSkill(at: escapeLink.path, isReadOnly: false)
        XCTAssertNil(try? FileManager.default.destinationOfSymbolicLink(atPath: escapeLink.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: builtinSkill.path))
    }

    func testDeduplicateDoesNotDeleteKeepPathUnderDifferentPathForm() throws {
        let shared = tmpHome.appendingPathComponent(".agents/skills")
        let claude = tmpHome.appendingPathComponent(".claude/skills")
        let keep = try createSkill(in: shared, id: "keep-me")
        try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)

        let aliasPath = keep.deletingLastPathComponent().path + "/../skills/keep-me"
        let symlinkCopy = claude.appendingPathComponent("keep-me")
        try FileManager.default.createSymbolicLink(atPath: symlinkCopy.path, withDestinationPath: keep.path)

        let mutator = makeMutator()
        let report = try mutator.deduplicatePhysicalCopies(
            keepPath: keep.path,
            removePaths: [aliasPath, symlinkCopy.path],
            replaceWithSymlink: false
        )
        XCTAssertTrue(report.affectedPaths.isEmpty)
        XCTAssertTrue(trashedURLs.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: keep.path))
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: symlinkCopy.path))
    }

    func testCorruptedJSONConfigRefusesOverwriteAndPreservesFile() throws {
        let claudeDir = tmpHome.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let settingsURL = claudeDir.appendingPathComponent("settings.json")
        let brokenContent = "{\"permissions\": { broken"
        try brokenContent.write(to: settingsURL, atomically: true, encoding: .utf8)

        let mutator = makeMutator()
        XCTAssertThrowsError(
            try mutator.setSkillDisabled(true, skillID: "gamma", skillMDPath: "/x/gamma/SKILL.md", for: .claudeCode)
        ) { err in
            XCTAssertEqual(err as? SkillMutationError, .configParseFailed(settingsURL.path))
        }
        let after = try String(contentsOf: settingsURL, encoding: .utf8)
        XCTAssertEqual(after, brokenContent)
    }

    func testCodexTOMLMatchesTildePathWithoutDuplicatingBlock() throws {
        let codexDir = tmpHome.appendingPathComponent(".codex")
        let sharedDir = tmpHome.appendingPathComponent(".agents/skills")
        let skill = try createSkill(in: sharedDir, id: "tilde-skill")
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        let tomlURL = codexDir.appendingPathComponent("config.toml")
        let initial = """
        model = "gpt-test"

        [[skills.config]]
        path = "~/.agents/skills/tilde-skill/SKILL.md"
        enabled = false
        """
        try initial.write(to: tomlURL, atomically: true, encoding: .utf8)

        let mutator = makeMutator()
        let skillMDPath = skill.appendingPathComponent("SKILL.md").path
        _ = try mutator.setSkillDisabled(true, skillID: "tilde-skill", skillMDPath: skillMDPath, for: .codex)
        let afterDisable = try String(contentsOf: tomlURL, encoding: .utf8)
        let blockCount = afterDisable.components(separatedBy: "[[skills.config]]").count - 1
        XCTAssertEqual(blockCount, 1)

        _ = try mutator.setSkillDisabled(false, skillID: "tilde-skill", skillMDPath: skillMDPath, for: .codex)
        let afterEnable = try String(contentsOf: tomlURL, encoding: .utf8)
        XCTAssertFalse(afterEnable.contains("[[skills.config]]"))
    }

    func testGlobalUninstallCleansSkillLockEntryAndPreservesOtherFields() throws {
        let shared = tmpHome.appendingPathComponent(".agents/skills")
        let claude = tmpHome.appendingPathComponent(".claude/skills")
        let entity = try createSkill(in: shared, id: "dashi-ppt")
        try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
        let claudeLink = claude.appendingPathComponent("dashi-ppt")
        try FileManager.default.createSymbolicLink(atPath: claudeLink.path, withDestinationPath: entity.path)

        let lockURL = tmpHome.appendingPathComponent(".agents/.skill-lock.json")
        let lockObj: [String: Any] = [
            "version": 3,
            "skills": [
                "dashi-ppt": ["source": "chuspeeism/dashi-ppt-skill", "sourceType": "github"],
                "keep-me": ["source": "vercel-labs/skills", "sourceType": "github"],
            ],
            "dismissed": ["findSkillsPrompt": true],
            "lastSelectedAgents": ["codex", "claude-code"],
        ]
        let lockData = try JSONSerialization.data(withJSONObject: lockObj, options: [.prettyPrinted, .sortedKeys])
        try lockData.write(to: lockURL, options: .atomic)

        let mutator = makeMutator()
        let report = try mutator.uninstallGlobally(canonicalPath: entity.path, skillID: "dashi-ppt", isReadOnly: false)

        XCTAssertEqual(trashedURLs.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: claudeLink.path))
        XCTAssertTrue(report.affectedPaths.contains(lockURL.path))
        let backupURL = tmpHome.appendingPathComponent(".agents/.skill-lock.json.bak")
        XCTAssertTrue(FileManager.default.fileExists(atPath: backupURL.path))

        let updatedData = try Data(contentsOf: lockURL)
        let updated = try XCTUnwrap(JSONSerialization.jsonObject(with: updatedData) as? [String: Any])
        XCTAssertEqual(updated["version"] as? Int, 3)
        let skills = try XCTUnwrap(updated["skills"] as? [String: Any])
        XCTAssertNil(skills["dashi-ppt"])
        XCTAssertNotNil(skills["keep-me"])
        let dismissed = try XCTUnwrap(updated["dismissed"] as? [String: Any])
        XCTAssertEqual(dismissed["findSkillsPrompt"] as? Bool, true)
        XCTAssertEqual(updated["lastSelectedAgents"] as? [String], ["codex", "claude-code"])
    }

    func testGlobalUninstallDoesNotTouchSkillLockWhenSharedEntityStillExistsOrProjectScoped() throws {
        let shared = tmpHome.appendingPathComponent(".agents/skills")
        let claude = tmpHome.appendingPathComponent(".claude/skills")
        let projectShared = tmpHome.appendingPathComponent("proj/.agents/skills")
        _ = try createSkill(in: shared, id: "keep-me")
        let claudeCopy = try createSkill(in: claude, id: "keep-me")
        let projectCopy = try createSkill(in: projectShared, id: "keep-me")

        let lockURL = tmpHome.appendingPathComponent(".agents/.skill-lock.json")
        let lockObj: [String: Any] = [
            "version": 3,
            "skills": ["keep-me": ["source": "example/keep-me"]],
        ]
        try JSONSerialization.data(withJSONObject: lockObj, options: [.prettyPrinted]).write(to: lockURL, options: .atomic)

        let mutator = makeMutator()
        _ = try mutator.uninstallGlobally(canonicalPath: claudeCopy.path, skillID: "keep-me", isReadOnly: false)
        _ = try mutator.uninstallGlobally(canonicalPath: projectCopy.path, skillID: "keep-me", isReadOnly: false)

        let updated = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: lockURL)) as? [String: Any])
        let skills = try XCTUnwrap(updated["skills"] as? [String: Any])
        XCTAssertNotNil(skills["keep-me"])
    }

    func testGlobalUninstallSkipsCorruptSkillLockWithoutOverwriting() throws {
        let shared = tmpHome.appendingPathComponent(".agents/skills")
        let entity = try createSkill(in: shared, id: "broken-lock-skill")
        let lockURL = tmpHome.appendingPathComponent(".agents/.skill-lock.json")
        let corrupt = "{invalid json"
        try corrupt.write(to: lockURL, atomically: true, encoding: .utf8)

        let mutator = makeMutator()
        let report = try mutator.uninstallGlobally(canonicalPath: entity.path, skillID: "broken-lock-skill", isReadOnly: false)

        XCTAssertEqual(trashedURLs.count, 1)
        XCTAssertEqual(try String(contentsOf: lockURL, encoding: .utf8), corrupt)
        XCTAssertTrue(report.summary.contains("skill-lock"))
    }

    func testGlobalUninstallRefusesSymlinkEscapingSkillLock() throws {
        let shared = tmpHome.appendingPathComponent(".agents/skills")
        let entity = try createSkill(in: shared, id: "escape-skill")
        let outsideURL = tmpHome.appendingPathComponent("outside.json")
        let outsideJSON = #"{"skills":{"escape-skill":{}}}"#
        try outsideJSON.write(to: outsideURL, atomically: true, encoding: .utf8)
        let lockURL = tmpHome.appendingPathComponent(".agents/.skill-lock.json")
        try FileManager.default.createSymbolicLink(atPath: lockURL.path, withDestinationPath: outsideURL.path)

        let mutator = makeMutator()
        let report = try mutator.uninstallGlobally(canonicalPath: entity.path, skillID: "escape-skill", isReadOnly: false)

        let content = try String(contentsOf: outsideURL, encoding: .utf8)
        XCTAssertTrue(content.contains("escape-skill"))
        XCTAssertTrue(report.summary.contains("软链") || report.summary.contains("unsafe"))
    }

    func testGlobalUninstallRefusesDanglingBackupSymlinkAndRespectsDisabledSharedEntry() throws {
        let shared = tmpHome.appendingPathComponent(".agents/skills")
        let claude = tmpHome.appendingPathComponent(".claude/skills")
        let agentsDir = tmpHome.appendingPathComponent(".agents")
        try FileManager.default.createDirectory(at: agentsDir, withIntermediateDirectories: true)

        // 1) 公共池存在 foo.disabled 时，卸载 ~/.claude/skills/foo 不得删除 foo 的锁记录
        let disabledShared = try createSkill(in: shared, id: "foo.disabled")
        let claudeFoo = try createSkill(in: claude, id: "foo")
        let lockURL = agentsDir.appendingPathComponent(".skill-lock.json")
        let initialJSON = #"{"version":3,"skills":{"foo":{"source":"a/b"},"dangling-bak":{"source":"c/d"}}}"#
        try initialJSON.write(to: lockURL, atomically: true, encoding: .utf8)

        let mutator = makeMutator()
        _ = try mutator.uninstallGlobally(canonicalPath: claudeFoo.path, skillID: "foo", isReadOnly: false)
        XCTAssertTrue(FileManager.default.fileExists(atPath: disabledShared.path))
        let afterFoo = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: lockURL)) as? [String: Any])
        XCTAssertNotNil((afterFoo["skills"] as? [String: Any])?["foo"])

        // 2) .skill-lock.json.bak 为悬空越界软链时拒绝改写锁文件
        let bakURL = agentsDir.appendingPathComponent(".skill-lock.json.bak")
        try FileManager.default.createSymbolicLink(atPath: bakURL.path, withDestinationPath: "/nonexistent/outside.json")
        let entity2 = try createSkill(in: shared, id: "dangling-bak")
        let report2 = try mutator.uninstallGlobally(canonicalPath: entity2.path, skillID: "dangling-bak", isReadOnly: false)
        XCTAssertTrue(report2.summary.contains("软链") || report2.summary.contains("unsafe"))
        let afterDangling = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: lockURL)) as? [String: Any])
        XCTAssertNotNil((afterDangling["skills"] as? [String: Any])?["dangling-bak"])
    }

    func testSameCanonicalSymlinkDoesNotFlagShadowConflict() throws {
        let shared = tmpHome.appendingPathComponent(".agents/skills")
        let claude = tmpHome.appendingPathComponent(".claude/skills")
        let entity = try createSkill(in: shared, id: "qiaomu-download")
        try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
        let claudeLink = claude.appendingPathComponent("qiaomu-download")
        try FileManager.default.createSymbolicLink(atPath: claudeLink.path, withDestinationPath: entity.path)

        let snap = SkillScanner.scan(homeDir: tmpHome)
        let record = try XCTUnwrap(snap.records.first { $0.skillID == "qiaomu-download" })
        XCTAssertFalse(record.hasShadowConflict)
        XCTAssertFalse(record.hasAnyIssue)
        XCTAssertTrue(record.issueDetails.isEmpty)
    }

    func testRealIssuesPopulateIssueDetails() throws {
        let globalAgents = tmpHome.appendingPathComponent(".agents/skills")
        let projectAgents = tmpProject.appendingPathComponent(".agents/skills")
        let gemini = tmpHome.appendingPathComponent(".gemini/config/skills")
        let cmd = tmpHome.appendingPathComponent(".commandcode/skills")

        let globalDeploy = try createSkill(in: globalAgents, id: "deploy")
        _ = try createSkill(in: projectAgents, id: "deploy")
        _ = try createSkill(in: globalAgents, id: "dup-skill")
        _ = try createSkill(in: gemini, id: "dup-skill")
        try FileManager.default.createDirectory(at: cmd, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: cmd.appendingPathComponent("ghost-skill").path,
            withDestinationPath: globalAgents.appendingPathComponent("missing-skill").path
        )

        let snap = SkillScanner.scan(homeDir: tmpHome, projectDir: tmpProject)

        let deployGlobal = try XCTUnwrap(snap.records.first {
            $0.skillID == "deploy" && $0.canonicalPath == globalDeploy.resolvingSymlinksInPath().standardizedFileURL.path
        })
        XCTAssertTrue(deployGlobal.hasShadowConflict)
        XCTAssertTrue(deployGlobal.hasAnyIssue)
        XCTAssertFalse(deployGlobal.issueDetails.isEmpty)

        let ghost = try XCTUnwrap(snap.records.first { $0.skillID == "ghost-skill" })
        XCTAssertTrue(ghost.hasBrokenSymlink)
        XCTAssertTrue(ghost.hasAnyIssue)
        XCTAssertFalse(ghost.issueDetails.isEmpty)

        let dup = try XCTUnwrap(snap.records.first { $0.skillID == "dup-skill" })
        XCTAssertTrue(dup.isDuplicatePhysicalCopy)
        XCTAssertTrue(dup.hasAnyIssue)
        XCTAssertFalse(dup.issueDetails.isEmpty)
    }
}
