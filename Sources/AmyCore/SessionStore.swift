import Foundation

public enum ChatRole: String, Codable, Sendable {
    case system
    case user
    case assistant

    public var displayLabel: String {
        switch self {
        case .system: "System"
        case .user: "You"
        case .assistant: "Amy"
        }
    }
}

public struct ChatMessage: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let role: ChatRole
    public var content: String
    public let createdAt: Date
    public var harness: HarnessKind?
    public var usedExternalQA: Bool

    public init(
        id: UUID = UUID(),
        role: ChatRole,
        content: String,
        createdAt: Date = Date(),
        harness: HarnessKind? = nil,
        usedExternalQA: Bool = false
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.createdAt = createdAt
        self.harness = harness
        self.usedExternalQA = usedExternalQA
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case role
        case content
        case createdAt
        case harness
        case usedExternalQA
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.role = try container.decode(ChatRole.self, forKey: .role)
        self.content = try container.decode(String.self, forKey: .content)
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.harness = try container.decodeIfPresent(HarnessKind.self, forKey: .harness)
        self.usedExternalQA = try container.decodeIfPresent(Bool.self, forKey: .usedExternalQA) ?? false
    }
}

public struct AmySession: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public var title: String
    public var ritualKind: RitualKind
    public let createdAt: Date
    public var updatedAt: Date
    public var messages: [ChatMessage]
    public var promotedCardRefs: [String]

    public init(
        id: UUID = UUID(),
        title: String,
        ritualKind: RitualKind,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        messages: [ChatMessage] = [],
        promotedCardRefs: [String] = []
    ) {
        self.id = id
        self.title = title
        self.ritualKind = ritualKind
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.messages = messages
        self.promotedCardRefs = promotedCardRefs
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case ritualKind
        case createdAt
        case updatedAt
        case messages
        case promotedCardRefs
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.title = try container.decode(String.self, forKey: .title)
        self.ritualKind = try container.decode(RitualKind.self, forKey: .ritualKind)
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        self.messages = try container.decodeIfPresent([ChatMessage].self, forKey: .messages) ?? []
        self.promotedCardRefs = try container.decodeIfPresent([String].self, forKey: .promotedCardRefs) ?? []
    }
}

public enum SessionStoreError: Error, Equatable, Sendable, LocalizedError {
    case sessionNotFound(UUID)
    case emptyNoteText
    case invalidOrgBrainPath

    public var errorDescription: String? {
        switch self {
        case .sessionNotFound(let id):
            "Session \(id.uuidString) could not be found."
        case .emptyNoteText:
            "Cannot save an empty note to the daily log."
        case .invalidOrgBrainPath:
            "Org Brain path is empty."
        }
    }
}

/// Persists short-lived `AmySession` JSON files and exports Markdown transcripts / daily notes.
public final class SessionStore: @unchecked Sendable {
    public let directoryURL: URL
    private let fileManager: FileManager
    private let lock = NSLock()
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(
        directoryURL: URL = SessionStore.defaultDirectoryURL(),
        fileManager: FileManager = .default
    ) {
        self.directoryURL = directoryURL
        self.fileManager = fileManager
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec
    }

    public static func defaultDirectoryURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("Amy", isDirectory: true)
            .appendingPathComponent("sessions", isDirectory: true)
    }

    @discardableResult
    public func createSession(
        ritualKind: RitualKind,
        title: String? = nil,
        messages: [ChatMessage] = [],
        now: Date = Date()
    ) throws -> AmySession {
        let resolvedTitle: String
        if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            resolvedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            resolvedTitle = "\(ritualKind.title) · \(OverviewSnapshot.dayString(from: now))"
        }
        let session = AmySession(
            title: resolvedTitle,
            ritualKind: ritualKind,
            createdAt: now,
            updatedAt: now,
            messages: messages,
            promotedCardRefs: []
        )
        try save(session)
        return session
    }

    public func save(_ session: AmySession) throws {
        try lock.withLock {
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            let data = try encoder.encode(session)
            try data.write(to: fileURL(for: session.id), options: .atomic)
        }
    }

    public func load(id: UUID) -> AmySession? {
        lock.withLock {
            guard let data = try? Data(contentsOf: fileURL(for: id)) else {
                return nil
            }
            return try? decoder.decode(AmySession.self, from: data)
        }
    }

    public func loadAll() -> [AmySession] {
        lock.withLock {
            guard let urls = try? fileManager.contentsOfDirectory(
                at: directoryURL,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else {
                return []
            }
            let sessions: [AmySession] = urls.compactMap { url in
                guard url.pathExtension == "json",
                    let data = try? Data(contentsOf: url),
                    let session = try? decoder.decode(AmySession.self, from: data)
                else {
                    return nil
                }
                return session
            }
            return sessions.sorted { lhs, rhs in
                if lhs.updatedAt != rhs.updatedAt {
                    return lhs.updatedAt > rhs.updatedAt
                }
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt > rhs.createdAt
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        }
    }

    public func delete(id: UUID) throws {
        try lock.withLock {
            let target = fileURL(for: id)
            if fileManager.fileExists(atPath: target.path) {
                try fileManager.removeItem(at: target)
            }
        }
    }

    @discardableResult
    public func appendMessage(_ message: ChatMessage, to sessionID: UUID, now: Date = Date()) throws -> AmySession {
        try lock.withLock {
            guard var session = loadUnlocked(id: sessionID) else {
                throw SessionStoreError.sessionNotFound(sessionID)
            }
            session.messages.append(message)
            session.updatedAt = now
            try saveUnlocked(session)
            return session
        }
    }

    @discardableResult
    public func updateMessage(
        id messageID: UUID,
        in sessionID: UUID,
        content: String,
        now: Date = Date()
    ) throws -> AmySession {
        try lock.withLock {
            guard var session = loadUnlocked(id: sessionID) else {
                throw SessionStoreError.sessionNotFound(sessionID)
            }
            if let index = session.messages.firstIndex(where: { $0.id == messageID }) {
                session.messages[index].content = content
            }
            session.updatedAt = now
            try saveUnlocked(session)
            return session
        }
    }

    @discardableResult
    public func recordPromotedCard(_ ref: String, in sessionID: UUID, now: Date = Date()) throws -> AmySession {
        try lock.withLock {
            guard var session = loadUnlocked(id: sessionID) else {
                throw SessionStoreError.sessionNotFound(sessionID)
            }
            if !session.promotedCardRefs.contains(ref) {
                session.promotedCardRefs.append(ref)
            }
            session.updatedAt = now
            try saveUnlocked(session)
            return session
        }
    }

    // MARK: - Markdown Export & Daily Notes

    public func exportMarkdown(session: AmySession) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]

        let ritualTag = session.ritualKind.skillName ?? session.ritualKind.rawValue
        var lines: [String] = [
            "# \(session.title)",
            "",
            "- **Session ID**: `\(session.id.uuidString)`",
            "- **Ritual**: \(session.ritualKind.title) (`\(ritualTag)`)",
            "- **Created**: \(iso.string(from: session.createdAt))",
            "- **Updated**: \(iso.string(from: session.updatedAt))",
        ]
        if !session.promotedCardRefs.isEmpty {
            let refs = session.promotedCardRefs.map { "`\($0)`" }.joined(separator: ", ")
            lines.append("- **Promoted Kaban Cards**: \(refs)")
        }
        lines.append("")
        lines.append("---")

        for message in session.messages where message.role != .system {
            lines.append("")
            var meta = "\(message.role.displayLabel) · \(iso.string(from: message.createdAt))"
            if let harness = message.harness {
                meta += " · \(harness.rawValue)"
            }
            if message.usedExternalQA {
                meta += " · External Q&A"
            }
            lines.append("### \(meta)")
            lines.append("")
            lines.append(message.content.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        lines.append("")
        return lines.joined(separator: "\n")
    }

    @discardableResult
    public func saveToDailyNote(
        text: String,
        date: Date = Date(),
        orgBrainPath: String,
        sectionHeading: String? = nil,
        homeDirectory: String = NSHomeDirectory(),
        timeZone: TimeZone = .current
    ) throws -> URL {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else {
            throw SessionStoreError.emptyNoteText
        }

        let expandedOrgBrain = AmySettings.expandTilde(orgBrainPath, homeDirectory: homeDirectory)
        guard !expandedOrgBrain.isEmpty else {
            throw SessionStoreError.invalidOrgBrainPath
        }

        let dailyDir = URL(fileURLWithPath: expandedOrgBrain, isDirectory: true)
            .appendingPathComponent("daily", isDirectory: true)
        try fileManager.createDirectory(at: dailyDir, withIntermediateDirectories: true)

        let day = OverviewSnapshot.dayString(from: date, timeZone: timeZone)
        let noteURL = dailyDir.appendingPathComponent("\(day).md", isDirectory: false)

        let timeString = Self.timeString(from: date, timeZone: timeZone)
        var blockLines: [String] = []
        if let heading = sectionHeading?.trimmingCharacters(in: .whitespacesAndNewlines), !heading.isEmpty {
            let normalizedHeading = heading.hasPrefix("#") ? heading : "## \(heading)"
            blockLines.append(normalizedHeading)
        } else {
            blockLines.append("### Amy Note (\(timeString))")
        }
        blockLines.append("")
        blockLines.append(trimmedText)
        let block = blockLines.joined(separator: "\n") + "\n"

        var existing = (try? String(contentsOf: noteURL, encoding: .utf8)) ?? ""
        if existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            existing = "# \(day)\n\n"
        } else if !existing.hasSuffix("\n") {
            existing.append("\n\n")
        } else if !existing.hasSuffix("\n\n") {
            existing.append("\n")
        }

        let updated = existing + block
        try updated.write(to: noteURL, atomically: true, encoding: .utf8)
        return noteURL
    }

    // MARK: - Private

    private func fileURL(for id: UUID) -> URL {
        directoryURL.appendingPathComponent("\(id.uuidString).json", isDirectory: false)
    }

    private func loadUnlocked(id: UUID) -> AmySession? {
        guard let data = try? Data(contentsOf: fileURL(for: id)) else {
            return nil
        }
        return try? decoder.decode(AmySession.self, from: data)
    }

    private func saveUnlocked(_ session: AmySession) throws {
        try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let data = try encoder.encode(session)
        try data.write(to: fileURL(for: session.id), options: .atomic)
    }

    private static func timeString(from date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", components.hour ?? 0, components.minute ?? 0)
    }
}
