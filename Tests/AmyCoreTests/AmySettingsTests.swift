import Foundation
import Testing

@testable import AmyCore

@Suite struct AmySettingsTests {
    @Test func defaultsAndTildeExpansion() {
        let settings = AmySettings()
        #expect(settings.kabanBaseURL == "http://127.0.0.1:4180")
        #expect(settings.orgBrainPath == "~/org-brain")
        #expect(settings.skillsPath == "~/org-brain/skills")
        #expect(settings.defaultHarness == .claude)
        #expect(settings.externalQACommand.isEmpty)
        #expect(!settings.isExternalQAConfigured)
        #expect(settings.defaultCaptureBoard == "amy")
        #expect(settings.personalBoard == "personal")
        #expect(settings.normalizedPersonalBoard == "personal")
        #expect(settings.docFetchCommand.isEmpty)
        #expect(!settings.isDocFetchConfigured)
        #expect(settings.enableNotifications)
        #expect(settings.useAIForCapture)
        #expect(settings.pollIntervalSeconds == 30)

        let fakeHome = "/tmp/amy-home-\(UUID().uuidString)"
        #expect(settings.resolvedOrgBrainPath(homeDirectory: fakeHome) == "\(fakeHome)/org-brain")
        #expect(settings.resolvedSkillsPath(homeDirectory: fakeHome) == "\(fakeHome)/org-brain/skills")
        #expect(AmySettings.expandTilde("~", homeDirectory: fakeHome) == fakeHome)
    }

    @Test func skillDiscoverySearchOrderAndDeduplication() {
        let fakeHome = "/tmp/amy-home-\(UUID().uuidString)"
        let settings = AmySettings(
            orgBrainPath: "~/org-brain",
            skillsPath: "~/org-brain/skills"
        )
        let paths = settings.discoveredSkillSearchPaths(homeDirectory: fakeHome)
        #expect(
            paths == [
                "\(fakeHome)/org-brain/skills",
                "\(fakeHome)/org-brain/.agents/skills",
                "\(fakeHome)/.claude/skills",
                "\(fakeHome)/.agents/skills",
            ]
        )

        let duplicateSettings = AmySettings(
            orgBrainPath: "~/org-brain",
            skillsPath: "~/.agents/skills"
        )
        let deduped = duplicateSettings.discoveredSkillSearchPaths(homeDirectory: fakeHome)
        #expect(
            deduped == [
                "\(fakeHome)/.agents/skills",
                "\(fakeHome)/org-brain/.agents/skills",
                "\(fakeHome)/.claude/skills",
            ]
        )
    }

    @Test func jsonPersistenceAndTokenPrecedenceNeverLeaking() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let settingsFile = tempDir.appendingPathComponent("settings.json")
        let tokenStore = InMemoryTokenStore()
        let agentTokenStore = InMemoryTokenStore()
        let slackTokenStore = InMemoryTokenStore()
        let store = AmySettingsStore(
            fileURL: settingsFile,
            tokenStore: tokenStore,
            agentTokenStore: agentTokenStore,
            slackTokenStore: slackTokenStore
        )

        var updated = AmySettings(
            kabanBaseURL: "http://127.0.0.1:4199/",
            orgBrainPath: "~/custom-brain",
            skillsPath: "~/custom-skills",
            defaultHarness: .opencode,
            harnessModel: "model-x",
            customCommandTemplate: "echo {prompt}",
            externalQACommand: "",
            defaultCaptureBoard: "projects",
            personalBoard: "todo",
            docFetchCommand: "gdoc-md {url}",
            enableNotifications: false,
            useAIForCapture: false,
            pollIntervalSeconds: 2
        )
        try store.save(updated)

        let reloaded = store.load()
        #expect(reloaded.normalizedKabanBaseURL == "http://127.0.0.1:4199")
        #expect(reloaded.defaultHarness == .opencode)
        #expect(reloaded.defaultCaptureBoard == "projects")
        #expect(reloaded.normalizedPersonalBoard == "todo")
        #expect(reloaded.docFetchCommand == "gdoc-md {url}")
        #expect(reloaded.isDocFetchConfigured)
        #expect(!reloaded.enableNotifications)
        #expect(!reloaded.useAIForCapture)
        #expect(reloaded.pollIntervalSeconds == 5) // clamped minimum

        // Env fallback when Keychain is empty
        #expect(store.resolveToken(environment: ["KABAN_TOKEN": "  env-secret-123 \n"]) == "env-secret-123")

        // Keychain overrides env fallback
        try store.saveToken("  keychain-secret-456  ")
        #expect(store.resolveToken(environment: ["KABAN_TOKEN": "env-secret-123"]) == "keychain-secret-456")

        // Agent token uses separate store and KABAN_AGENT_TOKEN fallback; NEVER falls back to owner token
        #expect(KeychainTokenStore.ownerAccount == "kaban-token")
        #expect(KeychainTokenStore.agentAccount == "agent-kaban-token")
        #expect(store.resolveAgentToken(environment: ["KABAN_TOKEN": "env-secret-123"]) == nil)
        #expect(
            store.resolveAgentToken(
                environment: ["KABAN_TOKEN": "env-secret-123", "KABAN_AGENT_TOKEN": "  agent-env-789 \n"]
            ) == "agent-env-789"
        )
        try store.saveAgentToken("  agent-keychain-999  ")
        #expect(
            store.resolveAgentToken(
                environment: ["KABAN_TOKEN": "env-secret-123", "KABAN_AGENT_TOKEN": "agent-env-789"]
            ) == "agent-keychain-999"
        )
        try store.saveAgentToken(nil)
        #expect(store.resolveAgentToken(environment: ["KABAN_TOKEN": "env-secret-123"]) == nil)

        // Slack read-only token uses Keychain slack-token -> SLACK_TOKEN -> SLACK_USER_TOKEN
        #expect(KeychainTokenStore.slackAccount == "slack-token")
        #expect(store.resolveSlackToken(environment: ["SLACK_USER_TOKEN": "xoxp-user-1"]) == "xoxp-user-1")
        #expect(
            store.resolveSlackToken(
                environment: ["SLACK_TOKEN": "xoxb-bot-2", "SLACK_USER_TOKEN": "xoxp-user-1"]
            ) == "xoxb-bot-2"
        )
        try store.saveSlackToken("xoxp-keychain-slack")
        #expect(store.resolveSlackToken(environment: ["SLACK_TOKEN": "xoxb-bot-2"]) == "xoxp-keychain-slack")

        // Settings description and persisted JSON must never contain owner, agent, or Slack tokens
        updated.externalQACommand = "kb-cli --ask"
        let text = updated.description
        #expect(!text.contains("keychain-secret-456"))
        #expect(!text.contains("env-secret-123"))
        #expect(!text.contains("agent-keychain-999"))
        #expect(!text.contains("xoxp-keychain-slack"))
        let savedJSON = try String(contentsOf: settingsFile, encoding: .utf8)
        #expect(!savedJSON.contains("keychain-secret-456"))
        #expect(!savedJSON.contains("agent-keychain-999"))
        #expect(!savedJSON.contains("xoxp-keychain-slack"))
    }

    @Test func resilientDecodingFromPartialJSON() throws {
        let partial = Data(#"{"kabanBaseURL":"http://localhost:4180","extraFutureKey":true}"#.utf8)
        let decoded = try JSONDecoder().decode(AmySettings.self, from: partial)
        #expect(decoded.kabanBaseURL == "http://localhost:4180")
        #expect(decoded.orgBrainPath == "~/org-brain")
        #expect(decoded.defaultHarness == .claude)
        #expect(decoded.pollIntervalSeconds == 30)
    }
}
