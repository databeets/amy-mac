import Foundation
import Security
import Synchronization
import Testing

@testable import AmyCore

@Suite struct AmySettingsTests {
    @Test func defaultsAndTildeExpansion() {
        let settings = AmySettings()
        #expect(settings.kabanBaseURL == "http://127.0.0.1:4180")
        #expect(settings.orgBrainPath == "~/org-brain")
        #expect(settings.skillsPath == "~/org-brain/skills")
        #expect(settings.defaultHarness == .claude)
        #expect(settings.yolo)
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
        let paths = settings.discoveredSkillSearchPaths(homeDirectory: fakeHome, environment: [:])
        #expect(
            paths == [
                "\(fakeHome)/org-brain/skills",
                "\(fakeHome)/.config/databeets/skills",
                "\(fakeHome)/org-brain/.agents/skills",
                "\(fakeHome)/.claude/skills",
                "\(fakeHome)/.agents/skills",
            ]
        )

        let xdgPaths = settings.discoveredSkillSearchPaths(
            homeDirectory: fakeHome,
            environment: ["XDG_CONFIG_HOME": "\(fakeHome)/custom-xdg"]
        )
        #expect(
            xdgPaths == [
                "\(fakeHome)/org-brain/skills",
                "\(fakeHome)/custom-xdg/databeets/skills",
                "\(fakeHome)/org-brain/.agents/skills",
                "\(fakeHome)/.claude/skills",
                "\(fakeHome)/.agents/skills",
            ]
        )

        let duplicateCanonicalSettings = AmySettings(
            orgBrainPath: "~/org-brain",
            skillsPath: "~/.config/databeets/skills"
        )
        #expect(
            duplicateCanonicalSettings.discoveredSkillSearchPaths(homeDirectory: fakeHome, environment: [:]) == [
                "\(fakeHome)/.config/databeets/skills",
                "\(fakeHome)/org-brain/.agents/skills",
                "\(fakeHome)/.claude/skills",
                "\(fakeHome)/.agents/skills",
            ]
        )

        let duplicateSettings = AmySettings(
            orgBrainPath: "~/org-brain",
            skillsPath: "~/.agents/skills"
        )
        let deduped = duplicateSettings.discoveredSkillSearchPaths(homeDirectory: fakeHome, environment: [:])
        #expect(
            deduped == [
                "\(fakeHome)/.agents/skills",
                "\(fakeHome)/.config/databeets/skills",
                "\(fakeHome)/org-brain/.agents/skills",
                "\(fakeHome)/.claude/skills",
            ]
        )
    }

    @Test func defaultFileURLAndXDGOverride() {
        let fakeHome = URL(fileURLWithPath: "/tmp/amy-home-\(UUID().uuidString)", isDirectory: true)
        #expect(
            AmySettingsStore.defaultFileURL(environment: [:], homeDirectory: fakeHome).path
                == "\(fakeHome.path)/.config/databeets/amy.json"
        )
        #expect(
            AmySettingsStore.defaultFileURL(environment: ["XDG_CONFIG_HOME": "   "], homeDirectory: fakeHome).path
                == "\(fakeHome.path)/.config/databeets/amy.json"
        )
        #expect(
            AmySettingsStore.defaultFileURL(
                environment: ["XDG_CONFIG_HOME": "/tmp/custom-xdg-config"],
                homeDirectory: fakeHome
            ).path == "/tmp/custom-xdg-config/databeets/amy.json"
        )
        #expect(
            AmySettingsStore.legacyFileURL(homeDirectory: fakeHome).path
                == "\(fakeHome.path)/Library/Application Support/Amy/settings.json"
        )
        #expect(
            AmySettingsStore.sharedConfigFileURL(environment: [:], homeDirectory: fakeHome).path
                == "\(fakeHome.path)/.config/databeets/config.toml"
        )
        #expect(
            AmySettingsStore.sharedConfigFileURL(
                environment: ["XDG_CONFIG_HOME": "/tmp/custom-xdg-config"],
                homeDirectory: fakeHome
            ).path == "/tmp/custom-xdg-config/databeets/config.toml"
        )
        #expect(
            AmySettingsStore.sharedConfigFileURL(
                environment: [
                    "DATABEETS_CONFIG": "/tmp/override/custom-config.toml",
                    "XDG_CONFIG_HOME": "/tmp/custom-xdg-config",
                ],
                homeDirectory: fakeHome
            ).path == "/tmp/override/custom-config.toml"
        )
    }

    @Test func sharedConfigTomlParsingAndPrecedence() throws {
        let parsedTopLevel = DatabeetsSharedConfig.parse(toml: """
        # Shared databeets config
        url = "http://127.0.0.1:4190"
        org_brain = '~/my-brain'
        skills = [
          "~/team-skills",
          "~/.config/databeets/skills", # trailing comment
        ]

        [server]
        url = "http://0.0.0.0:9999" # unrelated section must be ignored
        org_brain = "~/wrong-brain"
        skills = ["~/wrong-skills"]
        """)
        #expect(parsedTopLevel.url == "http://127.0.0.1:4190")
        #expect(parsedTopLevel.orgBrain == "~/my-brain")
        #expect(parsedTopLevel.skills == ["~/team-skills", "~/.config/databeets/skills"])

        let parsedClientSection = DatabeetsSharedConfig.parse(toml: """
        org_brain = "~/org-brain-2"
        skills = ["~/single-line-skills"]

        [client]
        url = "http://localhost:4192"

        [agents]
        harness = "antigravity" # alias for .agy
        model = "gemini-3-pro"
        yolo = false # prompt before tools

        [runners.context-analyst]
        model = "runner-only-model"
        yolo = true
        """)
        #expect(parsedClientSection.url == "http://localhost:4192")
        #expect(parsedClientSection.orgBrain == "~/org-brain-2")
        #expect(parsedClientSection.skills == ["~/single-line-skills"])
        #expect(parsedClientSection.harness == .agy)
        #expect(parsedClientSection.model == "gemini-3-pro")
        #expect(parsedClientSection.yolo == false)

        // Verify all [agents] harness spellings and invalid value tolerance.
        #expect(DatabeetsSharedConfig.parse(toml: "[agents]\nharness = \"claude\"\nyolo = true").harness == .claude)
        #expect(DatabeetsSharedConfig.parse(toml: "[agents]\nharness = \"claude\"\nyolo = true").yolo == true)
        #expect(DatabeetsSharedConfig.parse(toml: "[agents]\nharness = \"opencode\"").harness == .opencode)
        #expect(DatabeetsSharedConfig.parse(toml: "[agents]\nharness = \"agy\"").harness == .agy)
        #expect(DatabeetsSharedConfig.parse(toml: "[agents]\nharness = \"pi\"").harness == .pi)
        #expect(DatabeetsSharedConfig.parse(toml: "[agents]\nharness = \"command\"").harness == .command)
        #expect(DatabeetsSharedConfig.parse(toml: "[agents]\nharness = \"unknown\"\nyolo = \"yes\"").harness == nil)
        #expect(DatabeetsSharedConfig.parse(toml: "[agents]\nharness = \"unknown\"\nyolo = \"yes\"").yolo == nil)

        let tempHome = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let suiteName = "xyz.databeets.amy.toml-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let amyJSON = AmySettingsStore.defaultFileURL(environment: [:], homeDirectory: tempHome)
        let legacyJSON = AmySettingsStore.legacyFileURL(homeDirectory: tempHome)
        let configTOML = AmySettingsStore.sharedConfigFileURL(environment: [:], homeDirectory: tempHome)
        try FileManager.default.createDirectory(at: configTOML.deletingLastPathComponent(), withIntermediateDirectories: true)
        try """
        url = "http://127.0.0.1:4191"
        org_brain = "~/shared-brain"
        skills = ["~/shared-skills-one", "~/shared-skills-two"]

        [agents]
        harness = "opencode"
        model = "anthropic/claude-sonnet-4-6"
        yolo = false
        """.write(to: configTOML, atomically: true, encoding: .utf8)

        let store = AmySettingsStore(
            userDefaults: defaults,
            fileURL: amyJSON,
            legacyFileURL: legacyJSON,
            sharedConfigURL: configTOML,
            tokenStore: InMemoryTokenStore(),
            slackTokenStore: InMemoryTokenStore()
        )

        // When amy.json, UserDefaults, and legacy settings do not exist, config.toml supplies defaults including [agents].
        let fromShared = store.load()
        #expect(fromShared.kabanBaseURL == "http://127.0.0.1:4191")
        #expect(fromShared.orgBrainPath == "~/shared-brain")
        #expect(fromShared.skillsPath == "~/shared-skills-one")
        #expect(fromShared.defaultHarness == .opencode)
        #expect(fromShared.harnessModel == "anthropic/claude-sonnet-4-6")
        #expect(fromShared.yolo == false)

        // discoveredSkillSearchPaths reads config.toml skills in tempHome/environment without host leakage.
        let searchPaths = fromShared.discoveredSkillSearchPaths(homeDirectory: tempHome.path, environment: [:])
        #expect(
            searchPaths == [
                "\(tempHome.path)/shared-skills-one",
                "\(tempHome.path)/shared-skills-two",
                "\(tempHome.path)/.config/databeets/skills",
                "\(tempHome.path)/shared-brain/.agents/skills",
                "\(tempHome.path)/.claude/skills",
                "\(tempHome.path)/.agents/skills",
            ]
        )

        // Once amy.json is saved, it overrides config.toml scalar and [agents] defaults.
        try store.save(
            AmySettings(
                kabanBaseURL: "http://127.0.0.1:4188",
                orgBrainPath: "~/explicit-brain",
                skillsPath: "~/explicit-skills",
                defaultHarness: .pi,
                harnessModel: "local-qwen",
                yolo: true
            )
        )
        let fromAmyJSON = store.load()
        #expect(fromAmyJSON.kabanBaseURL == "http://127.0.0.1:4188")
        #expect(fromAmyJSON.orgBrainPath == "~/explicit-brain")
        #expect(fromAmyJSON.skillsPath == "~/explicit-skills")
        #expect(fromAmyJSON.defaultHarness == .pi)
        #expect(fromAmyJSON.harnessModel == "local-qwen")
        #expect(fromAmyJSON.yolo == true)
        #expect(
            fromAmyJSON.discoveredSkillSearchPaths(homeDirectory: tempHome.path, environment: [:]) == [
                "\(tempHome.path)/explicit-skills",
                "\(tempHome.path)/shared-skills-one",
                "\(tempHome.path)/shared-skills-two",
                "\(tempHome.path)/.config/databeets/skills",
                "\(tempHome.path)/explicit-brain/.agents/skills",
                "\(tempHome.path)/.claude/skills",
                "\(tempHome.path)/.agents/skills",
            ]
        )
    }

    @Test func settingsFilePrecedenceAndLegacyFallback() throws {
        let tempHome = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let suiteName = "xyz.databeets.amy.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let primaryURL = AmySettingsStore.defaultFileURL(environment: [:], homeDirectory: tempHome)
        let legacyURL = AmySettingsStore.legacyFileURL(homeDirectory: tempHome)
        try FileManager.default.createDirectory(at: legacyURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        let legacySettings = AmySettings(defaultCaptureBoard: "legacy-board")
        try encoder.encode(legacySettings).write(to: legacyURL)

        let store = AmySettingsStore(
            userDefaults: defaults,
            fileURL: primaryURL,
            legacyFileURL: legacyURL,
            sharedConfigURL: tempHome.appendingPathComponent(".config/databeets/config.toml"),
            tokenStore: InMemoryTokenStore(),
            slackTokenStore: InMemoryTokenStore()
        )

        // 1. Neither primary file nor UserDefaults exists -> falls back to legacy file.
        #expect(store.load().defaultCaptureBoard == "legacy-board")

        // 2. UserDefaults exists without primary file -> UserDefaults wins over legacy file.
        let defaultsSettings = AmySettings(defaultCaptureBoard: "defaults-board")
        defaults.set(try encoder.encode(defaultsSettings), forKey: AmySettingsStore.defaultsKey)
        #expect(store.load().defaultCaptureBoard == "defaults-board")

        // 3. Primary ~/.config/databeets/amy.json exists -> takes precedence over UserDefaults and legacy.
        try FileManager.default.createDirectory(at: primaryURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fileSettings = AmySettings(defaultCaptureBoard: "primary-file-board")
        try encoder.encode(fileSettings).write(to: primaryURL)
        #expect(store.load().defaultCaptureBoard == "primary-file-board")

        // 4. save(_:) creates ~/.config/databeets/ if removed and persists amy.json + UserDefaults mirror.
        try FileManager.default.removeItem(at: primaryURL.deletingLastPathComponent())
        try store.save(AmySettings(defaultCaptureBoard: "saved-board"))
        #expect(FileManager.default.fileExists(atPath: primaryURL.path))
        #expect(store.load().defaultCaptureBoard == "saved-board")
        let mirroredData = try #require(defaults.data(forKey: AmySettingsStore.defaultsKey))
        #expect(try JSONDecoder().decode(AmySettings.self, from: mirroredData).defaultCaptureBoard == "saved-board")
    }

    @Test func jsonPersistenceAndTokenPrecedenceNeverLeaking() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let settingsFile = tempDir.appendingPathComponent("settings.json")
        let tokenStore = InMemoryTokenStore()
        let slackTokenStore = InMemoryTokenStore()
        let store = AmySettingsStore(
            fileURL: settingsFile,
            tokenStore: tokenStore,
            slackTokenStore: slackTokenStore
        )

        var updated = AmySettings(
            kabanBaseURL: "http://127.0.0.1:4199/",
            orgBrainPath: "~/custom-brain",
            skillsPath: "~/custom-skills",
            defaultHarness: .opencode,
            harnessModel: "model-x",
            yolo: false,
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
        #expect(!reloaded.yolo)
        #expect(reloaded.defaultCaptureBoard == "projects")
        #expect(reloaded.normalizedPersonalBoard == "todo")
        #expect(reloaded.docFetchCommand == "gdoc-md {url}")
        #expect(reloaded.isDocFetchConfigured)
        #expect(!reloaded.enableNotifications)
        #expect(!reloaded.useAIForCapture)
        #expect(reloaded.pollIntervalSeconds == 5) // clamped minimum

        // Single optional Kaban token: nil when identity off, env fallback, Keychain override
        #expect(store.resolveToken(environment: [:]) == nil)
        #expect(store.resolveToken(environment: ["KABAN_TOKEN": "  env-secret-123 \n"]) == "env-secret-123")

        // Keychain overrides env fallback
        try store.saveToken("  keychain-secret-456  ")
        #expect(store.resolveToken(environment: ["KABAN_TOKEN": "env-secret-123"]) == "keychain-secret-456")

        #expect(KeychainTokenStore.kabanService == "databeets.kaban")
        #expect(KeychainTokenStore.ownerAccount == "owner")
        #expect(KeychainTokenStore.amyService == "databeets.amy")
        #expect(KeychainTokenStore.slackAccount == "slack-token")
        #expect(KeychainTokenStore.legacyService == "xyz.databeets.amy.mac")
        #expect(KeychainTokenStore.legacyOwnerAccount == "kaban-token")
        #expect(KeychainTokenStore.legacySlackAccount == "slack-token")

        try store.saveToken(nil)
        #expect(store.resolveToken(environment: [:]) == nil)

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

        // Settings description and persisted JSON must never contain Kaban or Slack tokens
        updated.externalQACommand = "kb-cli --ask"
        let text = updated.description
        #expect(text.contains("yolo: false"))
        #expect(!text.contains("keychain-secret-456"))
        #expect(!text.contains("env-secret-123"))
        #expect(!text.contains("xoxp-keychain-slack"))
        let savedJSON = try String(contentsOf: settingsFile, encoding: .utf8)
        #expect(!savedJSON.contains("keychain-secret-456"))
        #expect(!savedJSON.contains("xoxp-keychain-slack"))
    }

    @Test func resilientDecodingFromPartialJSON() throws {
        let partial = Data(#"{"kabanBaseURL":"http://localhost:4180","extraFutureKey":true}"#.utf8)
        let decoded = try JSONDecoder().decode(AmySettings.self, from: partial)
        #expect(decoded.kabanBaseURL == "http://localhost:4180")
        #expect(decoded.orgBrainPath == "~/org-brain")
        #expect(decoded.defaultHarness == .claude)
        #expect(decoded.yolo == true)
        #expect(decoded.pollIntervalSeconds == 30)

        let explicitYoloFalse = Data(#"{"yolo":false}"#.utf8)
        let decodedFalse = try JSONDecoder().decode(AmySettings.self, from: explicitYoloFalse)
        #expect(decodedFalse.yolo == false)
    }

    @Test func keychainTokenStoreCanonicalWiringAndLegacyFallback() throws {
        let suiteName = "xyz.databeets.amy.kc-tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let defaultStore = AmySettingsStore(
            userDefaults: defaults,
            fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        )
        let ownerKC = try #require(defaultStore.tokenStore as? KeychainTokenStore)
        #expect(ownerKC.service == "databeets.kaban")
        #expect(ownerKC.account == "owner")
        #expect(ownerKC.fallbackService == "xyz.databeets.amy.mac")
        #expect(ownerKC.fallbackAccount == "kaban-token")

        let slackKC = try #require(defaultStore.slackTokenStore as? KeychainTokenStore)
        #expect(slackKC.service == "databeets.amy")
        #expect(slackKC.account == "slack-token")
        #expect(slackKC.fallbackService == "xyz.databeets.amy.mac")
        #expect(slackKC.fallbackAccount == "slack-token")

        let backend = FakeKeychainBackend(initial: [
            FakeKeychainBackend.Key(service: "xyz.databeets.amy.mac", account: "kaban-token"): Data("legacy-owner-tok".utf8),
        ])
        let tokenStore = KeychainTokenStore(
            service: KeychainTokenStore.kabanService,
            account: KeychainTokenStore.ownerAccount,
            fallbackService: KeychainTokenStore.legacyService,
            fallbackAccount: KeychainTokenStore.legacyOwnerAccount,
            backend: backend
        )

        // Reads legacy fallback when primary is missing.
        #expect(try tokenStore.loadToken() == "legacy-owner-tok")

        // Saving writes ONLY to primary and takes precedence on subsequent reads.
        try tokenStore.saveToken("  canonical-owner-tok \n")
        #expect(backend.value(service: "databeets.kaban", account: "owner") == "canonical-owner-tok")
        #expect(backend.value(service: "xyz.databeets.amy.mac", account: "kaban-token") == "legacy-owner-tok")
        #expect(try tokenStore.loadToken() == "canonical-owner-tok")

        // Deleting (nil or empty) deletes BOTH primary and fallback, ignoring errSecItemNotFound.
        try tokenStore.saveToken(nil)
        #expect(backend.value(service: "databeets.kaban", account: "owner") == nil)
        #expect(backend.value(service: "xyz.databeets.amy.mac", account: "kaban-token") == nil)
        #expect(try tokenStore.loadToken() == nil)
        try tokenStore.saveToken("   ")
        #expect(try tokenStore.loadToken() == nil)
    }
}

private final class FakeKeychainBackend: KeychainBackend {
    struct Key: Hashable, Sendable {
        let service: String
        let account: String
    }

    private let storage: Mutex<[Key: Data]>

    init(initial: [Key: Data] = [:]) {
        self.storage = Mutex(initial)
    }

    func value(service: String, account: String) -> String? {
        storage.withLock { items in
            items[Key(service: service, account: account)].flatMap { String(data: $0, encoding: .utf8) }
        }
    }

    func readTokenData(service: String, account: String) -> (status: OSStatus, data: Data?) {
        storage.withLock { items in
            guard let data = items[Key(service: service, account: account)] else {
                return (errSecItemNotFound, nil)
            }
            return (errSecSuccess, data)
        }
    }

    func updateTokenData(_ data: Data, service: String, account: String) -> OSStatus {
        storage.withLock { items in
            let key = Key(service: service, account: account)
            guard items[key] != nil else { return errSecItemNotFound }
            items[key] = data
            return errSecSuccess
        }
    }

    func addTokenData(_ data: Data, service: String, account: String) -> OSStatus {
        storage.withLock { items in
            let key = Key(service: service, account: account)
            guard items[key] == nil else { return errSecDuplicateItem }
            items[key] = data
            return errSecSuccess
        }
    }

    func deleteToken(service: String, account: String) -> OSStatus {
        storage.withLock { items in
            let key = Key(service: service, account: account)
            guard items.removeValue(forKey: key) != nil else { return errSecItemNotFound }
            return errSecSuccess
        }
    }
}
