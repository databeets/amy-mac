import Foundation
import Security
import Synchronization

/// Supported interactive AI CLI harnesses and external command runners.
public enum HarnessKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case claude
    case opencode
    case agy
    case pi
    case command

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claude: "Claude Code"
        case .opencode: "OpenCode"
        case .agy: "Antigravity (agy)"
        case .pi: "Pi"
        case .command: "Custom Command"
        }
    }

    public var executableName: String {
        switch self {
        case .claude: "claude"
        case .opencode: "opencode"
        case .agy: "agy"
        case .pi: "pi"
        case .command: "sh"
        }
    }
}

/// Abstracts secure token persistence so production uses macOS Keychain and tests remain isolated.
public protocol TokenStore: Sendable {
    func loadToken() throws -> String?
    func saveToken(_ token: String?) throws
}

/// Errors raised by Keychain or settings persistence operations.
public enum AmySettingsError: Error, Equatable, Sendable, LocalizedError {
    case keychainFailure(OSStatus)
    case invalidSettingsData

    public var errorDescription: String? {
        switch self {
        case .keychainFailure(let status):
            "Keychain operation failed with status \(status)."
        case .invalidSettingsData:
            "Unable to decode stored settings."
        }
    }
}

/// Thread-safe in-memory token store for unit tests and ephemeral runs.
public final class InMemoryTokenStore: TokenStore {
    private let storage: Mutex<String?>

    public init(initialToken: String? = nil) {
        self.storage = Mutex(initialToken)
    }

    public func loadToken() throws -> String? {
        storage.withLock { $0 }
    }

    public func saveToken(_ token: String?) throws {
        let cleaned = token?.trimmingCharacters(in: .whitespacesAndNewlines)
        storage.withLock { $0 = (cleaned?.isEmpty == false) ? cleaned : nil }
    }
}

/// Stores Kaban bearer tokens inside the user's macOS Keychain (never in UserDefaults or logs).
public struct KeychainTokenStore: TokenStore, Sendable {
    public static let defaultService = "xyz.databeets.amy.mac"
    public static let ownerAccount = "kaban-token"
    public static let agentAccount = "agent-kaban-token"
    public static let slackAccount = "slack-token"

    public let service: String
    public let account: String

    public init(
        service: String = KeychainTokenStore.defaultService,
        account: String = KeychainTokenStore.ownerAccount
    ) {
        self.service = service
        self.account = account
    }

    public func loadToken() throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data,
                let token = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                !token.isEmpty
            else {
                return nil
            }
            return token
        case errSecItemNotFound:
            return nil
        default:
            throw AmySettingsError.keychainFailure(status)
        }
    }

    public func saveToken(_ token: String?) throws {
        let cleaned = token?.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]

        guard let cleaned, !cleaned.isEmpty else {
            let status = SecItemDelete(baseQuery as CFDictionary)
            if status != errSecSuccess && status != errSecItemNotFound {
                throw AmySettingsError.keychainFailure(status)
            }
            return
        }

        let data = Data(cleaned.utf8)
        let updateAttributes: [String: Any] = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, updateAttributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus != errSecItemNotFound {
            throw AmySettingsError.keychainFailure(updateStatus)
        }

        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus != errSecSuccess {
            throw AmySettingsError.keychainFailure(addStatus)
        }
    }
}

/// Persistent user configuration for Amy (excludes secrets such as `kabanToken`, `agentKabanToken`, and `slackToken`).
public struct AmySettings: Codable, Equatable, Sendable, CustomStringConvertible {
    public static let defaultKabanBaseURL = "http://127.0.0.1:4180"
    public static let defaultOrgBrainPath = "~/org-brain"
    public static let defaultSkillsPath = "~/org-brain/skills"
    public static let defaultCaptureBoard = "amy"
    public static let defaultPersonalBoard = "personal"
    public static let defaultPollIntervalSeconds = 30
    public static let defaultActorName = "owner"

    public var kabanBaseURL: String
    public var orgBrainPath: String
    public var skillsPath: String
    public var defaultHarness: HarnessKind
    public var harnessModel: String
    public var customCommandTemplate: String
    public var externalQACommand: String
    public var defaultCaptureBoard: String
    public var personalBoard: String
    public var docFetchCommand: String
    public var enableNotifications: Bool
    public var useAIForCapture: Bool
    public var pollIntervalSeconds: Int
    public var defaultActor: String

    public init(
        kabanBaseURL: String = AmySettings.defaultKabanBaseURL,
        orgBrainPath: String = AmySettings.defaultOrgBrainPath,
        skillsPath: String = AmySettings.defaultSkillsPath,
        defaultHarness: HarnessKind = .claude,
        harnessModel: String = "",
        customCommandTemplate: String = "",
        externalQACommand: String = "",
        defaultCaptureBoard: String = AmySettings.defaultCaptureBoard,
        personalBoard: String = AmySettings.defaultPersonalBoard,
        docFetchCommand: String = "",
        enableNotifications: Bool = true,
        useAIForCapture: Bool = true,
        pollIntervalSeconds: Int = AmySettings.defaultPollIntervalSeconds,
        defaultActor: String = AmySettings.defaultActorName
    ) {
        self.kabanBaseURL = kabanBaseURL
        self.orgBrainPath = orgBrainPath
        self.skillsPath = skillsPath
        self.defaultHarness = defaultHarness
        self.harnessModel = harnessModel
        self.customCommandTemplate = customCommandTemplate
        self.externalQACommand = externalQACommand
        self.defaultCaptureBoard = defaultCaptureBoard
        self.personalBoard = personalBoard
        self.docFetchCommand = docFetchCommand
        self.enableNotifications = enableNotifications
        self.useAIForCapture = useAIForCapture
        self.pollIntervalSeconds = Self.clampedPollInterval(pollIntervalSeconds)
        self.defaultActor = defaultActor
    }

    private enum CodingKeys: String, CodingKey {
        case kabanBaseURL
        case orgBrainPath
        case skillsPath
        case defaultHarness
        case harnessModel
        case customCommandTemplate
        case externalQACommand
        case defaultCaptureBoard
        case personalBoard
        case docFetchCommand
        case enableNotifications
        case useAIForCapture
        case pollIntervalSeconds
        case defaultActor
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.kabanBaseURL = try container.decodeIfPresent(String.self, forKey: .kabanBaseURL)
            ?? Self.defaultKabanBaseURL
        self.orgBrainPath = try container.decodeIfPresent(String.self, forKey: .orgBrainPath)
            ?? Self.defaultOrgBrainPath
        self.skillsPath = try container.decodeIfPresent(String.self, forKey: .skillsPath)
            ?? Self.defaultSkillsPath
        self.defaultHarness = try container.decodeIfPresent(HarnessKind.self, forKey: .defaultHarness)
            ?? .claude
        self.harnessModel = try container.decodeIfPresent(String.self, forKey: .harnessModel) ?? ""
        self.customCommandTemplate = try container.decodeIfPresent(String.self, forKey: .customCommandTemplate)
            ?? ""
        self.externalQACommand = try container.decodeIfPresent(String.self, forKey: .externalQACommand) ?? ""
        self.defaultCaptureBoard = try container.decodeIfPresent(String.self, forKey: .defaultCaptureBoard)
            ?? Self.defaultCaptureBoard
        self.personalBoard = try container.decodeIfPresent(String.self, forKey: .personalBoard)
            ?? Self.defaultPersonalBoard
        self.docFetchCommand = try container.decodeIfPresent(String.self, forKey: .docFetchCommand) ?? ""
        self.enableNotifications = try container.decodeIfPresent(Bool.self, forKey: .enableNotifications) ?? true
        self.useAIForCapture = try container.decodeIfPresent(Bool.self, forKey: .useAIForCapture) ?? true
        let rawInterval = try container.decodeIfPresent(Int.self, forKey: .pollIntervalSeconds)
            ?? Self.defaultPollIntervalSeconds
        self.pollIntervalSeconds = Self.clampedPollInterval(rawInterval)
        self.defaultActor = try container.decodeIfPresent(String.self, forKey: .defaultActor)
            ?? Self.defaultActorName
    }

    /// Deliberately excludes tokens or sensitive credentials from string descriptions.
    public var description: String {
        "AmySettings(kabanBaseURL: \(normalizedKabanBaseURL), harness: \(defaultHarness.rawValue), captureBoard: \(defaultCaptureBoard), personalBoard: \(normalizedPersonalBoard), pollIntervalSeconds: \(pollIntervalSeconds), externalQAConfigured: \(isExternalQAConfigured), docFetchConfigured: \(isDocFetchConfigured), notifications: \(enableNotifications), useAIForCapture: \(useAIForCapture))"
    }

    public var normalizedKabanBaseURL: String {
        var trimmed = kabanBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed.isEmpty ? Self.defaultKabanBaseURL : trimmed
    }

    public var normalizedPersonalBoard: String {
        let trimmed = personalBoard.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? Self.defaultPersonalBoard : trimmed
    }

    public var isDocFetchConfigured: Bool {
        !docFetchCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var kabanURL: URL? {
        guard let url = URL(string: normalizedKabanBaseURL),
            let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            url.host != nil
        else {
            return nil
        }
        return url
    }

    public var isExternalQAConfigured: Bool {
        !externalQACommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public static func clampedPollInterval(_ seconds: Int) -> Int {
        min(max(seconds, 5), 3600)
    }

    public static func expandTilde(_ path: String, homeDirectory: String = NSHomeDirectory()) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed == "~" {
            return homeDirectory
        }
        if trimmed.hasPrefix("~/") {
            let suffix = trimmed.dropFirst(2)
            return URL(fileURLWithPath: homeDirectory, isDirectory: true)
                .appendingPathComponent(String(suffix))
                .path
        }
        return trimmed
    }

    public func resolvedOrgBrainPath(homeDirectory: String = NSHomeDirectory()) -> String {
        let expanded = Self.expandTilde(orgBrainPath, homeDirectory: homeDirectory)
        return expanded.isEmpty ? Self.expandTilde(Self.defaultOrgBrainPath, homeDirectory: homeDirectory) : expanded
    }

    public func resolvedSkillsPath(homeDirectory: String = NSHomeDirectory()) -> String {
        let expanded = Self.expandTilde(skillsPath, homeDirectory: homeDirectory)
        return expanded.isEmpty ? Self.expandTilde(Self.defaultSkillsPath, homeDirectory: homeDirectory) : expanded
    }

    /// Ordered, deduplicated directories searched for `<skill>/SKILL.md` or `<skill>.md`.
    public func discoveredSkillSearchPaths(homeDirectory: String = NSHomeDirectory()) -> [String] {
        let candidates = [
            resolvedSkillsPath(homeDirectory: homeDirectory),
            URL(fileURLWithPath: resolvedOrgBrainPath(homeDirectory: homeDirectory), isDirectory: true)
                .appendingPathComponent(".agents/skills").path,
            Self.expandTilde("~/.claude/skills", homeDirectory: homeDirectory),
            Self.expandTilde("~/.agents/skills", homeDirectory: homeDirectory),
        ]
        var seen = Set<String>()
        var ordered: [String] = []
        for path in candidates where !path.isEmpty {
            let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
            if seen.insert(standardized).inserted {
                ordered.append(standardized)
            }
        }
        return ordered
    }
}

/// Manages loading/saving `AmySettings` (UserDefaults or JSON file) and resolving owner, agent, and Slack tokens safely.
public final class AmySettingsStore: @unchecked Sendable {
    public static let defaultsKey = "xyz.databeets.amy.settings.v1"

    private let userDefaults: UserDefaults?
    private let fileURL: URL?
    private let tokenStore: any TokenStore
    private let agentTokenStore: any TokenStore
    private let slackTokenStore: any TokenStore
    private let lock = NSLock()

    public init(
        userDefaults: UserDefaults = .standard,
        fileURL: URL? = AmySettingsStore.defaultFileURL(),
        tokenStore: any TokenStore = KeychainTokenStore(account: KeychainTokenStore.ownerAccount),
        agentTokenStore: any TokenStore = KeychainTokenStore(account: KeychainTokenStore.agentAccount),
        slackTokenStore: any TokenStore = KeychainTokenStore(account: KeychainTokenStore.slackAccount)
    ) {
        self.userDefaults = userDefaults
        self.fileURL = fileURL
        self.tokenStore = tokenStore
        self.agentTokenStore = agentTokenStore
        self.slackTokenStore = slackTokenStore
    }

    /// File-only initializer convenient for deterministic tests.
    public init(
        fileURL: URL,
        tokenStore: any TokenStore = InMemoryTokenStore(),
        agentTokenStore: any TokenStore = InMemoryTokenStore(),
        slackTokenStore: any TokenStore = InMemoryTokenStore()
    ) {
        self.userDefaults = nil
        self.fileURL = fileURL
        self.tokenStore = tokenStore
        self.agentTokenStore = agentTokenStore
        self.slackTokenStore = slackTokenStore
    }

    public static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("Amy", isDirectory: true)
            .appendingPathComponent("settings.json", isDirectory: false)
    }

    public func load() -> AmySettings {
        lock.withLock {
            if let userDefaults,
                let data = userDefaults.data(forKey: Self.defaultsKey),
                let decoded = try? JSONDecoder().decode(AmySettings.self, from: data)
            {
                return decoded
            }
            if let fileURL,
                let data = try? Data(contentsOf: fileURL),
                let decoded = try? JSONDecoder().decode(AmySettings.self, from: data)
            {
                return decoded
            }
            return AmySettings()
        }
    }

    public func save(_ settings: AmySettings) throws {
        var sanitized = settings
        sanitized.pollIntervalSeconds = AmySettings.clampedPollInterval(settings.pollIntervalSeconds)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(sanitized)

        try lock.withLock {
            if let userDefaults {
                userDefaults.set(data, forKey: Self.defaultsKey)
            }
            if let fileURL {
                let directory = fileURL.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try data.write(to: fileURL, options: .atomic)
            }
        }
    }

    /// Resolves the owner Kaban bearer token for direct UI actions: Keychain value first, then `KABAN_TOKEN` env fallback. Never logged or passed to spawned harnesses.
    public func resolveToken(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        Self.resolveToken(from: tokenStore, envKeys: ["KABAN_TOKEN"], environment: environment)
    }

    public func saveToken(_ token: String?) throws {
        try tokenStore.saveToken(token)
    }

    /// Resolves the scoped agent Kaban token for spawned CLI harnesses: Keychain (`agent-kaban-token`) first, then `KABAN_AGENT_TOKEN` env fallback. Never falls back to the owner token.
    public func resolveAgentToken(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        Self.resolveToken(from: agentTokenStore, envKeys: ["KABAN_AGENT_TOKEN"], environment: environment)
    }

    public func saveAgentToken(_ token: String?) throws {
        try agentTokenStore.saveToken(token)
    }

    /// Resolves the optional read-only Slack token: Keychain (`slack-token`) first, then `SLACK_TOKEN` / `SLACK_USER_TOKEN` env fallback. Never passed to spawned harnesses.
    public func resolveSlackToken(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        Self.resolveToken(from: slackTokenStore, envKeys: ["SLACK_TOKEN", "SLACK_USER_TOKEN"], environment: environment)
    }

    public func saveSlackToken(_ token: String?) throws {
        try slackTokenStore.saveToken(token)
    }

    private static func resolveToken(
        from store: any TokenStore,
        envKeys: [String],
        environment: [String: String]
    ) -> String? {
        if let stored = try? store.loadToken() {
            let trimmed = stored.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        for envKey in envKeys {
            if let envToken = environment[envKey]?.trimmingCharacters(in: .whitespacesAndNewlines),
                !envToken.isEmpty
            {
                return envToken
            }
        }
        return nil
    }
}
