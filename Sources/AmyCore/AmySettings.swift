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

protocol KeychainBackend: Sendable {
    func readTokenData(service: String, account: String) -> (status: OSStatus, data: Data?)
    func updateTokenData(_ data: Data, service: String, account: String) -> OSStatus
    func addTokenData(_ data: Data, service: String, account: String) -> OSStatus
    func deleteToken(service: String, account: String) -> OSStatus
}

private struct SystemKeychainBackend: KeychainBackend {
    func readTokenData(service: String, account: String) -> (status: OSStatus, data: Data?) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result as? Data)
    }

    func updateTokenData(_ data: Data, service: String, account: String) -> OSStatus {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [kSecValueData as String: data]
        return SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
    }

    func addTokenData(_ data: Data, service: String, account: String) -> OSStatus {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        return SecItemAdd(query as CFDictionary, nil)
    }

    func deleteToken(service: String, account: String) -> OSStatus {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        return SecItemDelete(query as CFDictionary)
    }
}

/// Stores Kaban and Slack bearer tokens inside the user's macOS Keychain (never in UserDefaults or logs).
public struct KeychainTokenStore: TokenStore, Sendable {
    public static let kabanService = "databeets.kaban"
    public static let ownerAccount = "owner"

    public static let amyService = "databeets.amy"
    public static let slackAccount = "slack-token"

    public static let legacyService = "xyz.databeets.amy.mac"
    public static let legacyOwnerAccount = "kaban-token"
    public static let legacySlackAccount = "slack-token"

    public static let defaultService = kabanService

    public let service: String
    public let account: String
    public let fallbackService: String?
    public let fallbackAccount: String?
    private let backend: any KeychainBackend

    public init(
        service: String = KeychainTokenStore.kabanService,
        account: String = KeychainTokenStore.ownerAccount,
        fallbackService: String? = nil,
        fallbackAccount: String? = nil
    ) {
        self.init(
            service: service,
            account: account,
            fallbackService: fallbackService,
            fallbackAccount: fallbackAccount,
            backend: SystemKeychainBackend()
        )
    }

    init(
        service: String,
        account: String,
        fallbackService: String? = nil,
        fallbackAccount: String? = nil,
        backend: any KeychainBackend
    ) {
        self.service = service
        self.account = account
        self.fallbackService = fallbackService
        self.fallbackAccount = fallbackAccount
        self.backend = backend
    }

    private enum ReadResult {
        case found(String?)
        case notFound
    }

    public func loadToken() throws -> String? {
        switch try readToken(service: service, account: account) {
        case .found(let token):
            return token
        case .notFound:
            guard let fallbackService,
                let fallbackAccount,
                (fallbackService, fallbackAccount) != (service, account)
            else {
                return nil
            }
            switch try readToken(service: fallbackService, account: fallbackAccount) {
            case .found(let token):
                return token
            case .notFound:
                return nil
            }
        }
    }

    public func saveToken(_ token: String?) throws {
        let cleaned = token?.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let cleaned, !cleaned.isEmpty else {
            try deleteItem(service: service, account: account)
            if let fallbackService,
                let fallbackAccount,
                (fallbackService, fallbackAccount) != (service, account)
            {
                try deleteItem(service: fallbackService, account: fallbackAccount)
            }
            return
        }

        let data = Data(cleaned.utf8)
        let updateStatus = backend.updateTokenData(data, service: service, account: account)
        if updateStatus == errSecSuccess {
            return
        }
        if updateStatus != errSecItemNotFound {
            throw AmySettingsError.keychainFailure(updateStatus)
        }

        let addStatus = backend.addTokenData(data, service: service, account: account)
        if addStatus != errSecSuccess {
            throw AmySettingsError.keychainFailure(addStatus)
        }
    }

    private func readToken(service: String, account: String) throws -> ReadResult {
        let (status, data) = backend.readTokenData(service: service, account: account)
        switch status {
        case errSecSuccess:
            guard let data,
                let token = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                !token.isEmpty
            else {
                return .found(nil)
            }
            return .found(token)
        case errSecItemNotFound:
            return .notFound
        default:
            throw AmySettingsError.keychainFailure(status)
        }
    }

    private func deleteItem(service: String, account: String) throws {
        let status = backend.deleteToken(service: service, account: account)
        if status != errSecSuccess && status != errSecItemNotFound {
            throw AmySettingsError.keychainFailure(status)
        }
    }
}

/// Persistent user configuration for Amy (excludes secrets such as `kabanToken` and `slackToken`).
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
    public var yolo: Bool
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
        yolo: Bool = true,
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
        self.yolo = yolo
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
        case yolo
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
        self.yolo = try container.decodeIfPresent(Bool.self, forKey: .yolo) ?? true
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
        "AmySettings(kabanBaseURL: \(normalizedKabanBaseURL), harness: \(defaultHarness.rawValue), yolo: \(yolo), captureBoard: \(defaultCaptureBoard), personalBoard: \(normalizedPersonalBoard), pollIntervalSeconds: \(pollIntervalSeconds), externalQAConfigured: \(isExternalQAConfigured), docFetchConfigured: \(isDocFetchConfigured), notifications: \(enableNotifications), useAIForCapture: \(useAIForCapture))"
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

    public static func databeetsConfigDirectory(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = NSHomeDirectory()
    ) -> URL {
        if let xdg = environment["XDG_CONFIG_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
            !xdg.isEmpty
        {
            let expanded = expandTilde(xdg, homeDirectory: homeDirectory)
            return URL(fileURLWithPath: expanded, isDirectory: true)
                .appendingPathComponent("databeets", isDirectory: true)
        }
        return URL(fileURLWithPath: homeDirectory, isDirectory: true)
            .appendingPathComponent(".config/databeets", isDirectory: true)
    }

    /// Ordered, deduplicated directories searched for `<skill>/SKILL.md` or `<skill>.md`.
    public func discoveredSkillSearchPaths(
        homeDirectory: String = NSHomeDirectory(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String] {
        let homeURL = URL(fileURLWithPath: homeDirectory, isDirectory: true)
        let sharedSkills = DatabeetsSharedConfig.load(
            environment: environment,
            homeDirectory: homeURL
        ).skills.map { Self.expandTilde($0, homeDirectory: homeDirectory) }

        let canonicalDatabeetsSkills = Self.databeetsConfigDirectory(
            environment: environment,
            homeDirectory: homeDirectory
        )
        .appendingPathComponent("skills", isDirectory: true)
        .path

        var candidates = [resolvedSkillsPath(homeDirectory: homeDirectory)]
        candidates.append(contentsOf: sharedSkills)
        candidates.append(contentsOf: [
            canonicalDatabeetsSkills,
            URL(fileURLWithPath: resolvedOrgBrainPath(homeDirectory: homeDirectory), isDirectory: true)
                .appendingPathComponent(".agents/skills").path,
            Self.expandTilde("~/.claude/skills", homeDirectory: homeDirectory),
            Self.expandTilde("~/.agents/skills", homeDirectory: homeDirectory),
        ])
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

/// Pure-Swift reader for shared defaults in `~/.config/databeets/config.toml` (`DATABEETS_CONFIG` / `XDG_CONFIG_HOME`).
public struct DatabeetsSharedConfig: Equatable, Sendable {
    public var url: String?
    public var orgBrain: String?
    public var skills: [String]
    public var harness: HarnessKind?
    public var model: String?
    public var yolo: Bool?

    public init(
        url: String? = nil,
        orgBrain: String? = nil,
        skills: [String] = [],
        harness: HarnessKind? = nil,
        model: String? = nil,
        yolo: Bool? = nil
    ) {
        self.url = url
        self.orgBrain = orgBrain
        self.skills = skills
        self.harness = harness
        self.model = model
        self.yolo = yolo
    }

    public static func load(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> DatabeetsSharedConfig {
        let configURL = AmySettingsStore.sharedConfigFileURL(
            environment: environment,
            homeDirectory: homeDirectory
        )
        return load(from: configURL)
    }

    public static func load(from fileURL: URL) -> DatabeetsSharedConfig {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8) else {
            return DatabeetsSharedConfig()
        }
        return parse(toml: text)
    }

    public static func parse(toml: String) -> DatabeetsSharedConfig {
        let lines = toml.replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map(String.init)

        var topLevelURL: String?
        var clientURL: String?
        var orgBrain: String?
        var skills: [String] = []
        var agentsHarness: HarnessKind?
        var agentsModel: String?
        var agentsYolo: Bool?
        var section = ""

        var index = 0
        while index < lines.count {
            let line = stripComment(lines[index]).trimmingCharacters(in: .whitespacesAndNewlines)
            index += 1
            guard !line.isEmpty else { continue }

            if line.hasPrefix("[") {
                if !line.hasPrefix("[["), line.hasSuffix("]") {
                    section = line.dropFirst().dropLast().trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    section = line
                }
                continue
            }

            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespacesAndNewlines)
            var rawValue = line[line.index(after: eq)...].trimmingCharacters(in: .whitespacesAndNewlines)

            if rawValue.hasPrefix("[") {
                while bracketBalance(of: rawValue) > 0 && index < lines.count {
                    let next = stripComment(lines[index]).trimmingCharacters(in: .whitespacesAndNewlines)
                    index += 1
                    if !next.isEmpty {
                        rawValue += " " + next
                    }
                }
            }

            if section.isEmpty {
                switch key {
                case "url":
                    if let parsed = parseString(rawValue) {
                        topLevelURL = parsed
                    }
                case "org_brain":
                    if let parsed = parseString(rawValue) {
                        orgBrain = parsed
                    }
                case "skills":
                    if let parsed = parseStringArray(rawValue) {
                        skills = parsed
                    }
                default:
                    break
                }
            } else if section == "client", key == "url" {
                if let parsed = parseString(rawValue) {
                    clientURL = parsed
                }
            } else if section == "agents" {
                switch key {
                case "harness":
                    if let parsed = parseHarness(rawValue) {
                        agentsHarness = parsed
                    }
                case "model":
                    if let parsed = parseString(rawValue) {
                        agentsModel = parsed
                    }
                case "yolo":
                    if let parsed = parseBool(rawValue) {
                        agentsYolo = parsed
                    }
                default:
                    break
                }
            }
        }

        return DatabeetsSharedConfig(
            url: topLevelURL ?? clientURL,
            orgBrain: orgBrain,
            skills: skills,
            harness: agentsHarness,
            model: agentsModel,
            yolo: agentsYolo
        )
    }

    private static func parseHarness(_ raw: String) -> HarnessKind? {
        guard let text = parseString(raw) else { return nil }
        switch text.lowercased() {
        case "claude": return .claude
        case "opencode": return .opencode
        case "agy", "antigravity": return .agy
        case "pi": return .pi
        case "command": return .command
        default: return nil
        }
    }

    private static func parseBool(_ raw: String) -> Bool? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "true": true
        case "false": false
        default: nil
        }
    }

    private struct QuoteTracker {
        var inDouble = false
        var inSingle = false
        var escaped = false

        var isQuoted: Bool { inDouble || inSingle }

        mutating func consume(_ ch: Character) {
            if inDouble {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inDouble = false
                }
            } else if inSingle {
                if ch == "'" {
                    inSingle = false
                }
            } else if ch == "\"" {
                inDouble = true
            } else if ch == "'" {
                inSingle = true
            }
        }
    }

    private static func stripComment(_ line: String) -> String {
        var quotes = QuoteTracker()
        for idx in line.indices {
            let ch = line[idx]
            if !quotes.isQuoted && ch == "#" {
                return String(line[..<idx])
            }
            quotes.consume(ch)
        }
        return line
    }

    private static func bracketBalance(of text: String) -> Int {
        var quotes = QuoteTracker()
        var depth = 0
        for ch in text {
            if !quotes.isQuoted {
                if ch == "[" {
                    depth += 1
                } else if ch == "]" {
                    depth -= 1
                }
            }
            quotes.consume(ch)
        }
        return depth
    }

    private static func parseString(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return nil }
        if trimmed.hasPrefix("\""), trimmed.hasSuffix("\"") {
            let inner = trimmed.dropFirst().dropLast()
            var result = ""
            var escaped = false
            for ch in inner {
                if escaped {
                    switch ch {
                    case "n": result.append("\n")
                    case "r": result.append("\r")
                    case "t": result.append("\t")
                    case "\"": result.append("\"")
                    case "\\": result.append("\\")
                    default: result.append(ch)
                    }
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    return nil
                } else {
                    result.append(ch)
                }
            }
            guard !escaped else { return nil }
            let cleaned = result.trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? nil : cleaned
        }
        if trimmed.hasPrefix("'"), trimmed.hasSuffix("'") {
            let inner = trimmed.dropFirst().dropLast()
            guard !inner.contains("'") else { return nil }
            let cleaned = String(inner).trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? nil : cleaned
        }
        return nil
    }

    private static func parseStringArray(_ raw: String) -> [String]? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("["), trimmed.hasSuffix("]") else { return nil }
        let inner = trimmed.dropFirst().dropLast()
        var items: [String] = []
        var current = ""
        var quotes = QuoteTracker()

        func flush() {
            let token = current.trimmingCharacters(in: .whitespacesAndNewlines)
            current = ""
            guard !token.isEmpty else { return }
            if let value = parseString(token) {
                items.append(value)
            }
        }

        for ch in inner {
            if !quotes.isQuoted && ch == "," {
                flush()
            } else {
                current.append(ch)
                quotes.consume(ch)
            }
        }
        flush()
        return items
    }
}

/// Manages loading/saving `AmySettings` (`~/.config/databeets/amy.json` with UserDefaults, legacy, and shared `config.toml` fallbacks) and resolving optional Kaban and Slack tokens safely.
public final class AmySettingsStore: @unchecked Sendable {
    public static let defaultsKey = "xyz.databeets.amy.settings.v1"

    private let userDefaults: UserDefaults?
    private let fileURL: URL?
    private let legacyFileURL: URL?
    private let sharedConfigURL: URL?
    let tokenStore: any TokenStore
    let slackTokenStore: any TokenStore
    private let lock = NSLock()

    public init(
        userDefaults: UserDefaults = .standard,
        fileURL: URL? = AmySettingsStore.defaultFileURL(),
        legacyFileURL: URL? = nil,
        sharedConfigURL: URL? = nil,
        tokenStore: any TokenStore = KeychainTokenStore(
            service: KeychainTokenStore.kabanService,
            account: KeychainTokenStore.ownerAccount,
            fallbackService: KeychainTokenStore.legacyService,
            fallbackAccount: KeychainTokenStore.legacyOwnerAccount
        ),
        slackTokenStore: any TokenStore = KeychainTokenStore(
            service: KeychainTokenStore.amyService,
            account: KeychainTokenStore.slackAccount,
            fallbackService: KeychainTokenStore.legacyService,
            fallbackAccount: KeychainTokenStore.legacySlackAccount
        )
    ) {
        self.userDefaults = userDefaults
        self.fileURL = fileURL
        self.legacyFileURL = legacyFileURL ?? Self.defaultLegacyFileURLIfAppropriate(for: fileURL)
        self.sharedConfigURL = sharedConfigURL ?? Self.defaultSharedConfigURLIfAppropriate(for: fileURL)
        self.tokenStore = tokenStore
        self.slackTokenStore = slackTokenStore
    }

    /// File-only initializer convenient for deterministic tests.
    public init(
        fileURL: URL,
        legacyFileURL: URL? = nil,
        sharedConfigURL: URL? = nil,
        tokenStore: any TokenStore = InMemoryTokenStore(),
        slackTokenStore: any TokenStore = InMemoryTokenStore()
    ) {
        self.userDefaults = nil
        self.fileURL = fileURL
        self.legacyFileURL = legacyFileURL ?? Self.defaultLegacyFileURLIfAppropriate(for: fileURL)
        self.sharedConfigURL = sharedConfigURL ?? Self.defaultSharedConfigURLIfAppropriate(for: fileURL)
        self.tokenStore = tokenStore
        self.slackTokenStore = slackTokenStore
    }

    public static func defaultFileURL() -> URL {
        defaultFileURL(
            environment: ProcessInfo.processInfo.environment,
            homeDirectory: FileManager.default.homeDirectoryForCurrentUser
        )
    }

    public static func defaultFileURL(
        environment: [String: String],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        AmySettings.databeetsConfigDirectory(
            environment: environment,
            homeDirectory: homeDirectory.path
        )
        .appendingPathComponent("amy.json", isDirectory: false)
    }

    public static func sharedConfigFileURL() -> URL {
        sharedConfigFileURL(
            environment: ProcessInfo.processInfo.environment,
            homeDirectory: FileManager.default.homeDirectoryForCurrentUser
        )
    }

    public static func sharedConfigFileURL(
        environment: [String: String],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        if let override = environment["DATABEETS_CONFIG"]?.trimmingCharacters(in: .whitespacesAndNewlines),
            !override.isEmpty
        {
            let expanded = AmySettings.expandTilde(override, homeDirectory: homeDirectory.path)
            return URL(fileURLWithPath: expanded, isDirectory: false)
        }
        return AmySettings.databeetsConfigDirectory(
            environment: environment,
            homeDirectory: homeDirectory.path
        )
        .appendingPathComponent("config.toml", isDirectory: false)
    }

    public static func legacyFileURL(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        homeDirectory
            .appendingPathComponent("Library/Application Support", isDirectory: true)
            .appendingPathComponent("Amy", isDirectory: true)
            .appendingPathComponent("settings.json", isDirectory: false)
    }

    private static func defaultLegacyFileURLIfAppropriate(for fileURL: URL?) -> URL? {
        guard let fileURL,
            fileURL.standardizedFileURL == defaultFileURL().standardizedFileURL
        else {
            return nil
        }
        return legacyFileURL()
    }

    private static func defaultSharedConfigURLIfAppropriate(for fileURL: URL?) -> URL? {
        guard let fileURL,
            fileURL.standardizedFileURL == defaultFileURL().standardizedFileURL
        else {
            return nil
        }
        return sharedConfigFileURL()
    }

    private static func decodeSettings(at url: URL) -> AmySettings? {
        guard let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? JSONDecoder().decode(AmySettings.self, from: data)
    }

    public func load() -> AmySettings {
        lock.withLock {
            if let fileURL,
                let decoded = Self.decodeSettings(at: fileURL)
            {
                return decoded
            }
            if let userDefaults,
                let data = userDefaults.data(forKey: Self.defaultsKey),
                let decoded = try? JSONDecoder().decode(AmySettings.self, from: data)
            {
                return decoded
            }
            if let legacyFileURL,
                let decoded = Self.decodeSettings(at: legacyFileURL)
            {
                return decoded
            }
            if let sharedConfigURL {
                let shared = DatabeetsSharedConfig.load(from: sharedConfigURL)
                var settings = AmySettings()
                if let url = shared.url, !url.isEmpty {
                    settings.kabanBaseURL = url
                }
                if let orgBrain = shared.orgBrain, !orgBrain.isEmpty {
                    settings.orgBrainPath = orgBrain
                }
                if let firstSkill = shared.skills.first, !firstSkill.isEmpty {
                    settings.skillsPath = firstSkill
                }
                if let harness = shared.harness {
                    settings.defaultHarness = harness
                }
                if let model = shared.model, !model.isEmpty {
                    settings.harnessModel = model
                }
                if let yolo = shared.yolo {
                    settings.yolo = yolo
                }
                return settings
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

    /// Resolves the optional Kaban bearer token: Keychain (`databeets.kaban` / `owner`, with legacy fallback) first, then `KABAN_TOKEN` env fallback. Returns nil when identity is off.
    public func resolveToken(environment: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        Self.resolveToken(from: tokenStore, envKeys: ["KABAN_TOKEN"], environment: environment)
    }

    public func saveToken(_ token: String?) throws {
        try tokenStore.saveToken(token)
    }

    /// Resolves the optional read-only Slack token: Keychain (`databeets.amy` / `slack-token`, with legacy fallback) first, then `SLACK_TOKEN` / `SLACK_USER_TOKEN` env fallback. Never passed to spawned harnesses.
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
