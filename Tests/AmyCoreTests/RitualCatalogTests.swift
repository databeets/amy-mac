import Foundation
import Testing

@testable import AmyCore

@Suite struct RitualCatalogTests {
    @Test func fallbackPromptsAndGroundedInitialPrompt() {
        let fakeHome = "/tmp/amy-ritual-empty-\(UUID().uuidString)"
        let settings = AmySettings(
            kabanBaseURL: "http://127.0.0.1:4180",
            orgBrainPath: "~/org-brain",
            skillsPath: "~/org-brain/skills"
        )
        let overview = OverviewSnapshot(
            groups: [
                OverviewGroup(
                    group: "waiting-on-me",
                    count: 1,
                    entries: [
                        OverviewEntry(
                            card: OverviewCard(id: "task-0007", board: "amy", title: "Review Q4 roadmap", lane: "decide", dueDate: "2026-12-01"),
                            boardName: "Amy",
                            laneName: "Decide"
                        )
                    ]
                )
            ]
        )

        let resolved = RitualCatalog.resolve(
            .morning,
            settings: settings,
            homeDirectory: fakeHome,
            overview: overview,
            environment: [:]
        )
        #expect(!resolved.usedCustomSkill)
        #expect(resolved.skillName == "amy-morning")
        #expect(resolved.systemPrompt.contains("DRAFT — DO NOT AUTO-SEND"))
        #expect(resolved.initialPrompt.contains("\(fakeHome)/org-brain"))
        #expect(resolved.initialPrompt.contains("http://127.0.0.1:4180"))
        #expect(resolved.initialPrompt.contains("task-0007"))
    }

    @Test func customSkillMarkdownOverridesFallbackWithFrontmatterStripped() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let customSkillsDir = tempDir.appendingPathComponent("org-brain/skills", isDirectory: true)
        let morningDir = customSkillsDir.appendingPathComponent("amy-morning", isDirectory: true)
        try FileManager.default.createDirectory(at: morningDir, withIntermediateDirectories: true)

        let skillMarkdown = """
        ---
        name: amy-morning
        description: Custom morning skill
        ---

        # Custom Morning Instructions
        Always rank Top 3 by impact first.
        """
        let skillFile = morningDir.appendingPathComponent("SKILL.md")
        try skillMarkdown.write(to: skillFile, atomically: true, encoding: .utf8)

        let settings = AmySettings(
            orgBrainPath: tempDir.appendingPathComponent("org-brain").path,
            skillsPath: customSkillsDir.path
        )
        let resolved = RitualCatalog.resolve(.morning, settings: settings, homeDirectory: tempDir.path, environment: [:])

        #expect(resolved.usedCustomSkill)
        #expect(resolved.skillSourcePath == skillFile.path)
        #expect(resolved.systemPrompt.hasPrefix("# Custom Morning Instructions"))
        #expect(!resolved.systemPrompt.contains("description: Custom morning skill"))

        // Also test canonical ~/.config/databeets/skills discovery
        let canonicalSkillDir = tempDir.appendingPathComponent(".config/databeets/skills/amy-weekly", isDirectory: true)
        try FileManager.default.createDirectory(at: canonicalSkillDir, withIntermediateDirectories: true)
        let weeklyFile = canonicalSkillDir.appendingPathComponent("SKILL.md")
        try "# Canonical Weekly Skill\nReview shipped work.".write(to: weeklyFile, atomically: true, encoding: .utf8)

        let weekly = RitualCatalog.resolve(.weekly, settings: settings, homeDirectory: tempDir.path, environment: [:])
        #expect(weekly.usedCustomSkill)
        #expect(weekly.skillSourcePath == weeklyFile.path)
        #expect(weekly.systemPrompt.contains("Canonical Weekly Skill"))

        // Also test flat <skill>.md fallback in ~/.agents/skills
        let agentsSkills = tempDir.appendingPathComponent(".agents/skills", isDirectory: true)
        try FileManager.default.createDirectory(at: agentsSkills, withIntermediateDirectories: true)
        let flatFile = agentsSkills.appendingPathComponent("amy-evening.md")
        try "# Flat Evening Skill\nCheck tomorrow's meetings.".write(to: flatFile, atomically: true, encoding: .utf8)

        let evening = RitualCatalog.resolve(.evening, settings: settings, homeDirectory: tempDir.path, environment: [:])
        #expect(evening.usedCustomSkill)
        #expect(evening.skillSourcePath == flatFile.path)
        #expect(evening.systemPrompt.contains("Flat Evening Skill"))
    }

    @Test func qaUsesBuiltInPromptWithoutDeadAmyQASkillLookup() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // Even if a stray amy-qa/SKILL.md existed on disk, .qa should not perform a dead skill lookup.
        let strayDir = tempDir.appendingPathComponent(".config/databeets/skills/amy-qa", isDirectory: true)
        try FileManager.default.createDirectory(at: strayDir, withIntermediateDirectories: true)
        try "# Stray QA".write(to: strayDir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)

        #expect(RitualKind.qa.skillName == nil)
        let settings = AmySettings(orgBrainPath: "~/org-brain", skillsPath: "~/org-brain/skills")
        let resolved = RitualCatalog.resolve(
            .qa,
            settings: settings,
            homeDirectory: tempDir.path,
            focusInput: "What should I do next?",
            environment: [:]
        )
        #expect(!resolved.usedCustomSkill)
        #expect(resolved.skillName == nil)
        #expect(resolved.skillSourcePath == nil)
        #expect(resolved.systemPrompt.contains("Ad Hoc Q&A"))
        #expect(!resolved.systemPrompt.contains("Stray QA"))
        #expect(resolved.initialPrompt.contains("Ritual: Ad Hoc Q&A\n"))
        #expect(!resolved.initialPrompt.contains("amy-qa"))
    }
}
