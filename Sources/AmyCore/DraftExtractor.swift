import Foundation

public struct SuggestedCardDraft: Equatable, Sendable, Identifiable {
    public let id: UUID
    public var title: String
    public var body: String
    public var board: String
    public var startDate: String?
    public var dueDate: String?
    public var type: String?

    public init(
        id: UUID = UUID(),
        title: String,
        body: String = "",
        board: String = AmySettings.defaultCaptureBoard,
        startDate: String? = nil,
        dueDate: String? = nil,
        type: String? = nil
    ) {
        self.id = id
        self.title = title
        self.body = body
        self.board = board
        self.startDate = startDate
        self.dueDate = dueDate
        self.type = type
    }
}

public struct DraftReply: Equatable, Sendable, Identifiable {
    public static let draftOnlyBanner = "DRAFT — DO NOT AUTO-SEND"

    public let id: UUID
    public let channel: String?
    public let recipient: String?
    public let subject: String?
    public let body: String
    public let safetyTag: String
    public let isDraftOnly: Bool

    public init(
        id: UUID = UUID(),
        channel: String? = nil,
        recipient: String? = nil,
        subject: String? = nil,
        body: String
    ) {
        self.id = id
        self.channel = channel
        self.recipient = recipient
        self.subject = subject
        self.body = body
        self.safetyTag = Self.draftOnlyBanner
        self.isDraftOnly = true
    }
}

public struct DraftExtractionResult: Equatable, Sendable {
    public let cardSuggestions: [SuggestedCardDraft]
    public let draftReplies: [DraftReply]

    public init(cardSuggestions: [SuggestedCardDraft], draftReplies: [DraftReply]) {
        self.cardSuggestions = cardSuggestions
        self.draftReplies = draftReplies
    }
}

public enum DraftExtractor {
    public static let knownBoards: [String] = [
        "amy", "projects", "reviews", "writing", "incidents", "factory",
    ]

    public static func analyze(
        _ text: String,
        defaultBoard: String = AmySettings.defaultCaptureBoard
    ) -> DraftExtractionResult {
        DraftExtractionResult(
            cardSuggestions: extractCardSuggestions(from: text, defaultBoard: defaultBoard),
            draftReplies: extractDraftReplies(from: text)
        )
    }

    public static func primaryCardSuggestion(
        from text: String,
        defaultBoard: String = AmySettings.defaultCaptureBoard
    ) -> SuggestedCardDraft {
        if let first = extractCardSuggestions(from: text, defaultBoard: defaultBoard).first {
            if first.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return SuggestedCardDraft(
                    title: first.title,
                    body: text.trimmingCharacters(in: .whitespacesAndNewlines),
                    board: first.board,
                    startDate: first.startDate,
                    dueDate: first.dueDate,
                    type: first.type
                )
            }
            return first
        }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = fallbackTitle(from: trimmed)
        let board = detectBoard(in: trimmed) ?? defaultBoard
        let startDate = extractDate(forKeys: ["start_date", "start date", "start"], in: trimmed)
        let dueDate = extractDate(forKeys: ["due_date", "due date", "due", "deadline"], in: trimmed)
        return SuggestedCardDraft(
            title: title,
            body: trimmed,
            board: board,
            startDate: startDate,
            dueDate: dueDate
        )
    }

    public static func extractCardSuggestions(
        from text: String,
        defaultBoard: String = AmySettings.defaultCaptureBoard
    ) -> [SuggestedCardDraft] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var suggestions: [SuggestedCardDraft] = []
        var seenTitles = Set<String>()

        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if let explicit = parseExplicitCardPrefix(trimmed) {
                var bodyLines: [String] = []
                var combinedMetadata = trimmed
                var lookahead = index + 1
                while lookahead < lines.count {
                    let next = lines[lookahead]
                    let nextTrimmed = next.trimmingCharacters(in: .whitespaces)
                    if nextTrimmed.isEmpty || nextTrimmed.hasPrefix("#")
                        || parseExplicitCardPrefix(nextTrimmed) != nil
                        || isDraftHeader(nextTrimmed)
                    {
                        break
                    }
                    bodyLines.append(nextTrimmed)
                    combinedMetadata.append("\n" + nextTrimmed)
                    lookahead += 1
                }
                let draft = buildSuggestion(
                    rawTitle: explicit,
                    metadataText: combinedMetadata,
                    extraBody: bodyLines.joined(separator: "\n"),
                    defaultBoard: defaultBoard
                )
                if !draft.title.isEmpty && seenTitles.insert(draft.title.lowercased()).inserted {
                    suggestions.append(draft)
                }
                index = lookahead
                continue
            }

            if let bulletTitle = parseStructuredActionBullet(trimmed) {
                let draft = buildSuggestion(
                    rawTitle: bulletTitle,
                    metadataText: trimmed,
                    extraBody: "",
                    defaultBoard: defaultBoard
                )
                if !draft.title.isEmpty && seenTitles.insert(draft.title.lowercased()).inserted {
                    suggestions.append(draft)
                }
            }
            index += 1
        }

        return suggestions
    }

    public static func extractDraftReplies(from text: String) -> [DraftReply] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var drafts: [DraftReply] = []
        var seenBodies = Set<String>()
        var index = 0

        while index < lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)

            // Case 1: Blockquote containing DRAFT — DO NOT AUTO-SEND (or Draft:)
            if trimmed.hasPrefix(">") {
                var blockLines: [String] = []
                var lookahead = index
                while lookahead < lines.count {
                    let candidate = lines[lookahead].trimmingCharacters(in: .whitespaces)
                    guard candidate.hasPrefix(">") else { break }
                    var stripped = String(candidate.dropFirst())
                    if stripped.hasPrefix(" ") { stripped.removeFirst() }
                    blockLines.append(stripped)
                    lookahead += 1
                }
                let joined = blockLines.joined(separator: "\n")
                if containsDraftMarker(joined),
                    let reply = parseDraftReplyBlock(joined, headerHint: nil),
                    seenBodies.insert(reply.body).inserted
                {
                    drafts.append(reply)
                }
                index = lookahead
                continue
            }

            // Case 2: Section header like "### Draft Reply (Slack)" or "**Draft Email:**"
            if isDraftHeader(trimmed) {
                var blockLines: [String] = []
                var lookahead = index + 1
                while lookahead < lines.count {
                    let candidate = lines[lookahead]
                    let candidateTrimmed = candidate.trimmingCharacters(in: .whitespaces)
                    if candidateTrimmed.hasPrefix("#") || isDraftHeader(candidateTrimmed) {
                        break
                    }
                    if candidateTrimmed.hasPrefix(">") {
                        var stripped = String(candidateTrimmed.dropFirst())
                        if stripped.hasPrefix(" ") { stripped.removeFirst() }
                        blockLines.append(stripped)
                    } else if candidateTrimmed == "---" {
                        break
                    } else {
                        blockLines.append(candidate)
                    }
                    lookahead += 1
                }
                let joined = blockLines.joined(separator: "\n")
                if let reply = parseDraftReplyBlock(joined, headerHint: trimmed),
                    seenBodies.insert(reply.body).inserted
                {
                    drafts.append(reply)
                }
                index = lookahead
                continue
            }

            index += 1
        }

        return drafts
    }

    public static func containsDraftMarker(_ text: String) -> Bool {
        let upper = text.uppercased()
        return upper.contains("DRAFT — DO NOT AUTO-SEND")
            || upper.contains("DRAFT - DO NOT AUTO-SEND")
            || upper.contains("DRAFT DO NOT AUTO-SEND")
            || upper.hasPrefix("DRAFT:")
    }

    // MARK: - Private Parsing Helpers

    private static func buildSuggestion(
        rawTitle: String,
        metadataText: String,
        extraBody: String,
        defaultBoard: String
    ) -> SuggestedCardDraft {
        let board = detectBoard(in: metadataText) ?? defaultBoard
        let startDate = extractDate(forKeys: ["start_date", "start date", "start"], in: metadataText)
        let dueDate = extractDate(forKeys: ["due_date", "due date", "due", "deadline"], in: metadataText)
        let type = extractType(in: metadataText)
        let cleanTitle = sanitizeCardTitle(rawTitle)

        let filteredBodyLines = extraBody
            .components(separatedBy: "\n")
            .filter { line in
                let lower = line.trimmingCharacters(in: .whitespaces).lowercased()
                return !lower.hasPrefix("board:")
                    && !lower.hasPrefix("due:")
                    && !lower.hasPrefix("due_date:")
                    && !lower.hasPrefix("start:")
                    && !lower.hasPrefix("start_date:")
                    && !lower.hasPrefix("type:")
            }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return SuggestedCardDraft(
            title: cleanTitle,
            body: filteredBodyLines,
            board: board,
            startDate: startDate,
            dueDate: dueDate,
            type: type
        )
    }

    private static func parseExplicitCardPrefix(_ line: String) -> String? {
        let stripped = line.replacingOccurrences(
            of: #"^#{1,6}\s*"#,
            with: "",
            options: .regularExpression
        )
        let patterns = [
            #"^(?:[-*]\s*)?(?:\*\*)?(?:Proposed\s+Kaban\s+Card|Proposed\s+Card|Kaban\s+Card|Promote\s+to\s+Kaban|Card)(?:\*\*)?\s*:\s*(.+)$"#,
        ]
        for pattern in patterns {
            if let match = firstCapture(pattern: pattern, in: stripped, options: [.caseInsensitive]) {
                return match
            }
        }
        return nil
    }

    private static func parseStructuredActionBullet(_ line: String) -> String? {
        let hasCheckboxOrListPrefix = line.range(of: #"^(?:[-*]\s+\[[ xX]\]|[-*]|[1-9][0-9]*\.)\s+"#, options: .regularExpression) != nil
        guard hasCheckboxOrListPrefix else { return nil }

        let hasCardMetadata = detectBoard(in: line) != nil
            || extractDate(forKeys: ["due_date", "due date", "due", "deadline", "start_date", "start"], in: line) != nil
        guard hasCardMetadata else { return nil }

        return line.replacingOccurrences(
            of: #"^(?:[-*]\s+\[[ xX]\]|[-*]|[1-9][0-9]*\.)\s+"#,
            with: "",
            options: .regularExpression
        )
    }

    private static func isDraftHeader(_ line: String) -> Bool {
        let cleaned = line
            .replacingOccurrences(of: #"^#{1,6}\s*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "*", with: "")
            .trimmingCharacters(in: .whitespaces)
            .lowercased()
        let prefixes = [
            "draft reply",
            "draft email",
            "draft slack",
            "draft message",
            "suggested reply",
            "stakeholder status update",
        ]
        return prefixes.contains { cleaned.hasPrefix($0) }
    }

    private static func parseDraftReplyBlock(_ raw: String, headerHint: String?) -> DraftReply? {
        var lines = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")

        // Strip wrapping ``` code fences if present.
        if let firstNonEmpty = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
            lines[firstNonEmpty].trimmingCharacters(in: .whitespaces).hasPrefix("```"),
            let lastNonEmpty = lines.lastIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
            lastNonEmpty > firstNonEmpty,
            lines[lastNonEmpty].trimmingCharacters(in: .whitespaces) == "```"
        {
            lines = Array(lines[(firstNonEmpty + 1)..<lastNonEmpty])
        }

        var channel = detectChannel(in: (headerHint ?? "") + "\n" + raw)
        var recipient: String?
        var subject: String?
        var bodyLines: [String] = []

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let normalized = trimmed.replacingOccurrences(of: "*", with: "")
            if containsDraftMarker(normalized) && normalized.count < 60 {
                continue
            }
            if let value = extractHeaderField("To", from: normalized)
                ?? extractHeaderField("Recipient", from: normalized)
            {
                recipient = value
                continue
            }
            if let value = extractHeaderField("Channel", from: normalized) {
                channel = value.lowercased()
                continue
            }
            if let value = extractHeaderField("Subject", from: normalized) {
                subject = value
                continue
            }
            bodyLines.append(line)
        }

        let body = bodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }
        return DraftReply(channel: channel, recipient: recipient, subject: subject, body: body)
    }

    private static func extractHeaderField(_ key: String, from line: String) -> String? {
        firstCapture(
            pattern: #"^\#(key)\s*:\s*(.+)$"#.replacingOccurrences(of: "#(key)", with: key),
            in: line,
            options: [.caseInsensitive]
        )
    }

    private static func detectChannel(in text: String) -> String? {
        let lower = text.lowercased()
        if lower.contains("slack") { return "slack" }
        if lower.contains("email") || lower.contains("subject:") { return "email" }
        if lower.contains("comment") { return "comment" }
        return nil
    }

    static func detectBoard(in text: String) -> String? {
        if let explicit = firstCapture(
            pattern: #"(?:board)\s*:\s*([a-z][a-z0-9]{1,19})"#,
            in: text,
            options: [.caseInsensitive]
        ) {
            return explicit.lowercased()
        }
        if let bracketBoard = firstCapture(
            pattern: #"\[([a-z][a-z0-9]{1,19})(?:/[a-z0-9-]+)?\]"#,
            in: text,
            options: [.caseInsensitive]
        ) {
            let candidate = bracketBoard.lowercased()
            if knownBoards.contains(candidate) {
                return candidate
            }
        }
        return nil
    }

    static func extractDate(forKeys keys: [String], in text: String) -> String? {
        let joinedKeys = keys.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        let pattern = #"(?:\#(joinedKeys))\s*[:=]?\s*([0-9]{4}-[0-9]{2}-[0-9]{2})"#
            .replacingOccurrences(of: "#(joinedKeys)", with: joinedKeys)
        return firstCapture(pattern: pattern, in: text, options: [.caseInsensitive])
    }

    private static func extractType(in text: String) -> String? {
        firstCapture(
            pattern: #"\btype\s*:\s*(change|note|duty:[^\s,\)]+)"#,
            in: text,
            options: [.caseInsensitive]
        )?.lowercased()
    }

    private static func sanitizeCardTitle(_ raw: String) -> String {
        var cleaned = raw
            .replacingOccurrences(of: #"\((?=[^)]*(?:board|due|due_date|start|start_date|type)\s*:)[^)]*\)"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\[(?:[a-z][a-z0-9]{1,19})(?:/[^\]]+)?\]"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\s+—\s*(?:due|start).*$"#, with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if cleaned.hasPrefix("\"") && cleaned.hasSuffix("\"") && cleaned.count >= 2 {
            cleaned = String(cleaned.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        if cleaned.count > 140 {
            cleaned = String(cleaned.prefix(137)).trimmingCharacters(in: .whitespaces) + "..."
        }
        return cleaned
    }

    private static func fallbackTitle(from text: String) -> String {
        let lines = text.components(separatedBy: "\n")
        for line in lines {
            var candidate = line
                .replacingOccurrences(of: #"^#{1,6}\s*"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"^[-*]\s+"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "**", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if candidate.isEmpty || containsDraftMarker(candidate) {
                continue
            }
            if candidate.count > 100 {
                candidate = String(candidate.prefix(97)).trimmingCharacters(in: .whitespaces) + "..."
            }
            return candidate
        }
        return "Follow up from Amy"
    }

    private static func firstCapture(
        pattern: String,
        in text: String,
        options: NSRegularExpression.Options = []
    ) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
            match.numberOfRanges >= 2,
            let captureRange = Range(match.range(at: 1), in: text)
        else {
            return nil
        }
        let value = String(text[captureRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
