import Foundation

/// Deterministic explicit-only urgency detector. Never guesses priority beyond explicit toggle or spoken urgent phrases.
public enum UrgencyDetector {
    private static let phrasePattern = #"(?<![A-Za-z0-9])(?:needs\s+attention\s+now|urgent|immediate\s+attention|asap)(?![A-Za-z0-9])"#

    public static func isUrgent(toggle: Bool, comment: String) -> Bool {
        if toggle {
            return true
        }
        let trimmed = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            let regex = try? NSRegularExpression(pattern: phrasePattern, options: [.caseInsensitive])
        else {
            return false
        }
        let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        return regex.firstMatch(in: trimmed, range: range) != nil
    }
}

/// Extracted link and optional fetched content excerpt embedded in captured Kaban cards.
public struct LinkedDocumentExcerpt: Equatable, Sendable {
    public let url: URL
    public let isGoogleDoc: Bool
    public let excerpt: String?

    public init(url: URL, isGoogleDoc: Bool, excerpt: String? = nil) {
        self.url = url
        self.isGoogleDoc = isGoogleDoc
        let trimmed = excerpt?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.excerpt = (trimmed?.isEmpty == false) ? trimmed : nil
    }
}

/// Input parameters captured from the Instant Capture popup or `amy://capture`.
public struct CaptureInput: Equatable, Sendable {
    public var link: String?
    public var preview: String?
    public var channel: String?
    public var ts: String?
    public var intent: String
    public var isUrgentToggle: Bool
    public var targetBoard: String

    public init(
        link: String? = nil,
        preview: String? = nil,
        channel: String? = nil,
        ts: String? = nil,
        intent: String = "",
        isUrgentToggle: Bool = false,
        targetBoard: String = AmySettings.defaultPersonalBoard
    ) {
        let cleanedLink = link?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.link = (cleanedLink?.isEmpty == false) ? cleanedLink : nil
        let cleanedPreview = preview?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.preview = (cleanedPreview?.isEmpty == false) ? cleanedPreview : nil
        let cleanedChannel = channel?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.channel = (cleanedChannel?.isEmpty == false) ? cleanedChannel : nil
        let cleanedTS = ts?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.ts = (cleanedTS?.isEmpty == false) ? cleanedTS : nil
        self.intent = intent.trimmingCharacters(in: .whitespacesAndNewlines)
        self.isUrgentToggle = isUrgentToggle
        let cleanedBoard = targetBoard.trimmingCharacters(in: .whitespacesAndNewlines)
        self.targetBoard = cleanedBoard.isEmpty ? AmySettings.defaultPersonalBoard : cleanedBoard
    }
}

/// Output of a completed background capture job.
public struct CaptureResult: Equatable, Sendable {
    public let card: CardSummary
    public let urgent: Bool
    public let usedAI: Bool
    public let fetchedThreadFromSlack: Bool
    public let linkedDocumentCount: Int

    public init(
        card: CardSummary,
        urgent: Bool,
        usedAI: Bool,
        fetchedThreadFromSlack: Bool,
        linkedDocumentCount: Int
    ) {
        self.card = card
        self.urgent = urgent
        self.usedAI = usedAI
        self.fetchedThreadFromSlack = fetchedThreadFromSlack
        self.linkedDocumentCount = linkedDocumentCount
    }

    public var targetLaneDisplayName: String {
        urgent ? "Up Next" : "Backlog"
    }

    public var notificationTitle: String {
        urgent ? "Urgent Card Landed" : "Card Landed"
    }

    public var notificationBody: String {
        "Card landed on \(card.board) → \(targetLaneDisplayName): \(card.title)"
    }
}

/// Assembles self-contained Markdown Kaban card bodies preserving verbatim intent and snapshots.
public enum CaptureCardBuilder {
    public static func buildBody(
        intent: String,
        summary: String,
        sourceLink: String?,
        threadSnapshot: String,
        linkedDocuments: [LinkedDocumentExcerpt] = []
    ) -> String {
        let trimmedIntent = intent.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSource = sourceLink?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedThread = threadSnapshot.trimmingCharacters(in: .whitespacesAndNewlines)

        var sections: [String] = []

        sections.append("## Intent\n\(trimmedIntent.isEmpty ? "_No comment provided._" : trimmedIntent)")
        sections.append("## Summary\n\(trimmedSummary.isEmpty ? fallbackSummary(intent: trimmedIntent, threadSnapshot: trimmedThread, sourceLink: trimmedSource) : trimmedSummary)")

        if let trimmedSource, !trimmedSource.isEmpty {
            sections.append("## Source\n\(trimmedSource)")
        }

        sections.append("## Thread Snapshot\n\(trimmedThread.isEmpty ? "_No thread snapshot captured._" : trimmedThread)")

        if !linkedDocuments.isEmpty {
            var docLines: [String] = ["## Linked Documents"]
            for doc in linkedDocuments {
                let tag = doc.isGoogleDoc ? "Google Doc" : "Link"
                docLines.append("- **\(tag)**: \(doc.url.absoluteString)")
                if let excerpt = doc.excerpt, !excerpt.isEmpty {
                    docLines.append("")
                    docLines.append(excerpt)
                    docLines.append("")
                }
            }
            sections.append(docLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
        }

        return sections.joined(separator: "\n\n")
    }

    public static func sanitizeTitle(_ raw: String, fallback: String = "Captured follow-up") -> String {
        let singleLine = raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "`", with: "")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !singleLine.isEmpty else {
            return fallback
        }
        if singleLine.count > 140 {
            return String(singleLine.prefix(137)).trimmingCharacters(in: .whitespaces) + "..."
        }
        return singleLine
    }

    public static func fallbackTitle(
        intent: String,
        threadSnapshot: String,
        sourceLink: String?
    ) -> String {
        let trimmedIntent = intent.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedIntent.isEmpty {
            let firstLine = trimmedIntent.components(separatedBy: .newlines).first ?? trimmedIntent
            return sanitizeTitle(firstLine)
        }

        let lines = threadSnapshot.components(separatedBy: .newlines)
        for line in lines {
            let cleaned = line
                .replacingOccurrences(of: #"^#{1,6}\s*"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"^\*\*[^*]+\*\*\s*(?:\([^)]*\))?:\s*"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty && !cleaned.hasPrefix("_") {
                return sanitizeTitle(cleaned)
            }
        }

        if let sourceLink, !sourceLink.isEmpty {
            if let parsed = SlackPermalink.parse(sourceLink) {
                return "Follow up on Slack thread (\(parsed.channelID))"
            }
            return "Follow up on captured link"
        }
        return "Captured follow-up"
    }

    public static func fallbackSummary(
        intent: String,
        threadSnapshot: String,
        sourceLink: String?
    ) -> String {
        let cleanedThread = threadSnapshot
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("_") }
            .prefix(4)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if !cleanedThread.isEmpty {
            if cleanedThread.count > 360 {
                return String(cleanedThread.prefix(357)).trimmingCharacters(in: .whitespaces) + "..."
            }
            return cleanedThread
        }

        let trimmedIntent = intent.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedIntent.isEmpty {
            return trimmedIntent
        }
        if let sourceLink, !sourceLink.isEmpty {
            return "Captured item from \(sourceLink)."
        }
        return "Captured item awaiting action."
    }

    /// Extracts an embedded thread snapshot section if a parked card already stored CaptureCardBuilder formatting.
    static func extractExistingSnapshot(from cardBody: String?) -> String {
        guard let raw = cardBody?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return ""
        }
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        if let range = normalized.range(of: "## Thread Snapshot\n") {
            let after = normalized[range.upperBound...]
            if let nextSection = after.range(of: "\n## ") {
                return String(after[..<nextSection.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return String(after).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return normalized
    }
}

public typealias DocFetchHandler = @Sendable (_ url: URL, _ commandTemplate: String, _ settings: AmySettings) async -> String?

/// Orchestrates background Slack capture, optional doc fetch, optional AI shaping, and Kaban card publishing.
public final class CaptureCoordinator: @unchecked Sendable {
    private static let maxFetchedDocuments = 5
    private static let maxDocumentExcerptChars = 8_000
    private static let harnessTimeoutSeconds: UInt64 = 45

    private let settingsProvider: @Sendable () -> AmySettings
    private let kabanClientFactory: @Sendable (AmySettings) -> KabanClient
    private let slackClientFactory: @Sendable (AmySettings) -> SlackClient
    private let kabanTokenProvider: @Sendable () -> String?
    private let harnessRunner: HarnessRunner
    private let docFetcher: DocFetchHandler
    private let homeDirectory: String
    private let environment: [String: String]

    public init(
        settingsStore: AmySettingsStore = AmySettingsStore(),
        transport: any HTTPTransport = URLSessionHTTPTransport(),
        harnessRunner: HarnessRunner = HarnessRunner(),
        docFetcher: @escaping DocFetchHandler = CaptureCoordinator.defaultDocFetch,
        homeDirectory: String = NSHomeDirectory(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.settingsProvider = { settingsStore.load() }
        self.kabanClientFactory = { settings in
            KabanClient(
                baseURL: settings.normalizedKabanBaseURL,
                tokenProvider: { settingsStore.resolveToken(environment: environment) },
                defaultActor: settings.defaultActor,
                transport: transport
            )
        }
        self.slackClientFactory = { _ in
            SlackClient(
                tokenProvider: { settingsStore.resolveSlackToken(environment: environment) },
                transport: transport
            )
        }
        self.kabanTokenProvider = { settingsStore.resolveToken(environment: environment) }
        self.harnessRunner = harnessRunner
        self.docFetcher = docFetcher
        self.homeDirectory = homeDirectory
        self.environment = environment
    }

    public init(
        settingsProvider: @escaping @Sendable () -> AmySettings,
        kabanClientFactory: @escaping @Sendable (AmySettings) -> KabanClient,
        slackClientFactory: @escaping @Sendable (AmySettings) -> SlackClient,
        kabanTokenProvider: @escaping @Sendable () -> String? = { nil },
        harnessRunner: HarnessRunner = HarnessRunner(),
        docFetcher: @escaping DocFetchHandler = CaptureCoordinator.defaultDocFetch,
        homeDirectory: String = NSHomeDirectory(),
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.settingsProvider = settingsProvider
        self.kabanClientFactory = kabanClientFactory
        self.slackClientFactory = slackClientFactory
        self.kabanTokenProvider = kabanTokenProvider
        self.harnessRunner = harnessRunner
        self.docFetcher = docFetcher
        self.homeDirectory = homeDirectory
        self.environment = environment
    }

    /// Runs full background capture flow and lands the card on Kaban (`up-next` if urgent, `backlog` otherwise).
    public func capture(_ input: CaptureInput) async throws -> CaptureResult {
        let settings = settingsProvider()
        let urgent = UrgencyDetector.isUrgent(toggle: input.isUrgentToggle, comment: input.intent)
        let targetLane = urgent ? "up-next" : "backlog"
        let urgencyScore = urgent ? 3 : 1

        let slackClient = slackClientFactory(settings)
        let snapshot = await slackClient.fetchThreadSnapshot(link: input.link, preview: input.preview)

        let parsedPermalink = snapshot.permalink ?? input.link.flatMap(SlackPermalink.parse)
        let sourceValue = sanitizeSingleLine(input.link) ?? "amy-mac:capture"
        let externalRef: String?
        if let parsedPermalink {
            externalRef = parsedPermalink.externalRef
        } else if let channel = input.channel, let ts = input.ts {
            externalRef = sanitizeSingleLine("slack-capture:\(channel):\(ts)")
        } else {
            externalRef = nil
        }

        let linkedDocs = await collectLinkedDocuments(
            urls: mergeLinkedURLs(
                snapshotLinks: snapshot.links,
                extraText: [input.intent, input.preview ?? ""].joined(separator: "\n"),
                excludePermalinkURL: input.link
            ),
            settings: settings
        )

        let shaped = await shapeTitleAndSummary(
            intent: input.intent,
            sourceLink: input.link,
            threadSnapshot: snapshot.markdown,
            linkedDocuments: linkedDocs,
            settings: settings
        )

        let cardBody = CaptureCardBuilder.buildBody(
            intent: input.intent,
            summary: shaped.summary,
            sourceLink: input.link,
            threadSnapshot: snapshot.markdown,
            linkedDocuments: linkedDocs
        )

        let kabanClient = kabanClientFactory(settings)
        let board = input.targetBoard.isEmpty ? settings.normalizedPersonalBoard : input.targetBoard
        let card = try await kabanClient.createCard(
            board: board,
            request: CreateCardRequest(
                title: shaped.title,
                body: cardBody,
                lane: targetLane,
                urgency: urgencyScore,
                source: sourceValue,
                externalRef: externalRef
            )
        )

        return CaptureResult(
            card: card,
            urgent: urgent,
            usedAI: shaped.usedAI,
            fetchedThreadFromSlack: snapshot.fetchedFromAPI,
            linkedDocumentCount: linkedDocs.count
        )
    }

    /// Refines a parked `inbox` card with owner intent and moves it to `up-next` (urgent) or `backlog`.
    public func promoteParkedCard(
        _ card: CardSummary,
        intent: String,
        isUrgentToggle: Bool
    ) async throws -> CaptureResult {
        let settings = settingsProvider()
        let kabanClient = kabanClientFactory(settings)

        let fullCard: CardSummary
        if card.body != nil && card.revision != nil {
            fullCard = card
        } else {
            fullCard = (try? await kabanClient.fetchCard(board: card.board, cardId: card.id)) ?? card
        }

        let urgent = UrgencyDetector.isUrgent(toggle: isUrgentToggle, comment: intent)
        let targetLane = urgent ? "up-next" : "backlog"
        let urgencyScore = urgent ? 3 : 1

        let existingSnapshot = CaptureCardBuilder.extractExistingSnapshot(from: fullCard.body)
        let resolvedSource = fullCard.source ?? SlackPermalink.findFirst(in: fullCard.body ?? "")?.url

        let urls = mergeLinkedURLs(
            snapshotLinks: SlackClient.extractLinks(from: existingSnapshot),
            extraText: intent,
            excludePermalinkURL: resolvedSource
        )
        let linkedDocs = await collectLinkedDocuments(urls: urls, settings: settings)

        let shaped = await shapeTitleAndSummary(
            intent: intent,
            sourceLink: resolvedSource,
            threadSnapshot: existingSnapshot,
            linkedDocuments: linkedDocs,
            settings: settings,
            fallbackTitleOverride: fullCard.title
        )

        let updatedBody = CaptureCardBuilder.buildBody(
            intent: intent,
            summary: shaped.summary,
            sourceLink: resolvedSource,
            threadSnapshot: existingSnapshot,
            linkedDocuments: linkedDocs
        )

        var updatedCard = try await kabanClient.updateCard(
            board: fullCard.board,
            cardId: fullCard.id,
            request: UpdateCardRequest(
                revision: fullCard.revision ?? 1,
                title: shaped.title,
                body: updatedBody,
                urgency: urgencyScore
            )
        )

        if updatedCard.lane != targetLane {
            updatedCard = try await kabanClient.moveCard(
                board: updatedCard.board,
                cardId: updatedCard.id,
                to: targetLane
            )
        }

        return CaptureResult(
            card: updatedCard,
            urgent: urgent,
            usedAI: shaped.usedAI,
            fetchedThreadFromSlack: false,
            linkedDocumentCount: linkedDocs.count
        )
    }

    // MARK: - Default Doc Fetch & AI Shaping

    public static func defaultDocFetch(url: URL, commandTemplate: String, settings: AmySettings) async -> String? {
        let trimmedTemplate = commandTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTemplate.isEmpty else { return nil }

        let urlString = url.absoluteString
        let hasURLPlaceholder = trimmedTemplate.contains("{url}")
        let shellCommand = hasURLPlaceholder
            ? trimmedTemplate.replacingOccurrences(of: "{url}", with: HarnessCommandBuilder.shellQuote(urlString))
            : trimmedTemplate

        var env = HarnessCommandBuilder.buildEnvironment(
            settings: settings,
            workingDirectory: settings.resolvedOrgBrainPath(),
            kabanToken: nil,
            homeDirectory: NSHomeDirectory(),
            baseEnvironment: ProcessInfo.processInfo.environment
        )
        env["AMY_DOC_URL"] = urlString

        let spec = HarnessCommandSpec(
            harness: .command,
            executable: "/bin/zsh",
            arguments: ["-lc", shellCommand],
            workingDirectory: settings.resolvedOrgBrainPath(),
            environment: env,
            outputFormat: .plainText,
            standardInputText: hasURLPlaceholder ? nil : "\(urlString)\n"
        )

        let runner = HarnessRunner()
        do {
            let output = try await runWithTimeout(seconds: 30) {
                var collected = ""
                for try await chunk in runner.run(spec: spec) {
                    collected.append(chunk)
                    if collected.count >= maxDocumentExcerptChars * 2 {
                        break
                    }
                }
                return collected
            }
            let cleaned = output.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { return nil }
            if cleaned.count > maxDocumentExcerptChars {
                return String(cleaned.prefix(maxDocumentExcerptChars)).trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n_(truncated)_"
            }
            return cleaned
        } catch {
            return nil
        }
    }

    // MARK: - Private Helpers

    private func collectLinkedDocuments(urls: [URL], settings: AmySettings) async -> [LinkedDocumentExcerpt] {
        guard !urls.isEmpty else { return [] }
        let sorted = urls.sorted { lhs, rhs in
            let lDoc = SlackClient.isGoogleDocsURL(lhs)
            let rDoc = SlackClient.isGoogleDocsURL(rhs)
            if lDoc != rDoc {
                return lDoc && !rDoc
            }
            return false
        }
        let bounded = Array(sorted.prefix(Self.maxFetchedDocuments))
        var results: [LinkedDocumentExcerpt] = []
        for url in bounded {
            let isDoc = SlackClient.isGoogleDocsURL(url)
            let excerpt: String?
            if settings.isDocFetchConfigured {
                excerpt = await docFetcher(url, settings.docFetchCommand, settings)
            } else {
                excerpt = nil
            }
            results.append(LinkedDocumentExcerpt(url: url, isGoogleDoc: isDoc, excerpt: excerpt))
        }
        return results
    }

    private func mergeLinkedURLs(
        snapshotLinks: [URL],
        extraText: String,
        excludePermalinkURL: String?
    ) -> [URL] {
        let excludedNormalized = excludePermalinkURL?.trimmingCharacters(in: .whitespacesAndNewlines)
        var merged: [URL] = []
        var seen = Set<String>()
        for url in snapshotLinks + SlackClient.extractLinks(from: extraText) {
            if let excludedNormalized, url.absoluteString == excludedNormalized {
                continue
            }
            if SlackPermalink.parse(url.absoluteString) != nil && url.absoluteString == excludedNormalized {
                continue
            }
            if seen.insert(url.absoluteString).inserted {
                merged.append(url)
            }
        }
        return merged
    }

    private func shapeTitleAndSummary(
        intent: String,
        sourceLink: String?,
        threadSnapshot: String,
        linkedDocuments: [LinkedDocumentExcerpt],
        settings: AmySettings,
        fallbackTitleOverride: String? = nil
    ) async -> (title: String, summary: String, usedAI: Bool) {
        let defaultTitle = CaptureCardBuilder.fallbackTitle(
            intent: intent,
            threadSnapshot: threadSnapshot,
            sourceLink: sourceLink
        )
        let baseFallbackTitle: String
        if intent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let overrideTitle = fallbackTitleOverride?.trimmingCharacters(in: .whitespacesAndNewlines),
            !overrideTitle.isEmpty
        {
            baseFallbackTitle = CaptureCardBuilder.sanitizeTitle(overrideTitle, fallback: defaultTitle)
        } else {
            baseFallbackTitle = defaultTitle
        }

        let fallbackSummary = CaptureCardBuilder.fallbackSummary(
            intent: intent,
            threadSnapshot: threadSnapshot,
            sourceLink: sourceLink
        )

        guard settings.useAIForCapture else {
            return (baseFallbackTitle, fallbackSummary, false)
        }

        let searchPaths = settings.discoveredSkillSearchPaths(
            homeDirectory: homeDirectory,
            environment: environment
        )
        let loadedSkill = RitualCatalog.loadSkill(named: "amy-capture", searchPaths: searchPaths)
        let systemPrompt = loadedSkill?.content ?? Self.fallbackCaptureSystemPrompt

        let prompt = buildCapturePrompt(
            intent: intent,
            sourceLink: sourceLink,
            threadSnapshot: threadSnapshot,
            linkedDocuments: linkedDocuments
        )

        do {
            let spec = try HarnessCommandBuilder.buildSpec(
                prompt: prompt,
                systemPrompt: systemPrompt,
                settings: settings,
                kabanToken: kabanTokenProvider(),
                homeDirectory: homeDirectory,
                baseEnvironment: environment
            )
            let rawOutput = try await Self.runWithTimeout(seconds: Self.harnessTimeoutSeconds) {
                var collected = ""
                for try await chunk in self.harnessRunner.run(spec: spec) {
                    collected.append(chunk)
                }
                return collected
            }

            if let parsed = Self.parseAIShapedResponse(
                rawOutput,
                fallbackTitle: baseFallbackTitle,
                fallbackSummary: fallbackSummary
            ) {
                return (parsed.title, parsed.summary, true)
            }
        } catch {
            // Capture must reliably land a card even offline or when the AI harness fails.
        }

        return (baseFallbackTitle, fallbackSummary, false)
    }

    static func parseAIShapedResponse(
        _ rawOutput: String,
        fallbackTitle: String,
        fallbackSummary: String
    ) -> (title: String, summary: String)? {
        let trimmed = rawOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Support JSON response {"title": "...", "summary": "..."} (optionally wrapped in ```json fences).
        let jsonCandidate = unwrapCodeFence(trimmed)
        if jsonCandidate.hasPrefix("{"),
            let data = jsonCandidate.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        {
            let rawTitle = (object["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let rawSummary = (object["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !rawTitle.isEmpty || !rawSummary.isEmpty {
                return (
                    rawTitle.isEmpty ? fallbackTitle : CaptureCardBuilder.sanitizeTitle(rawTitle, fallback: fallbackTitle),
                    rawSummary.isEmpty ? fallbackSummary : rawSummary
                )
            }
        }

        // Support labeled lines: TITLE: ... / SUMMARY: ...
        let lines = trimmed.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var parsedTitle: String?
        var summaryLines: [String] = []
        var inSummary = false

        for line in lines {
            let stripped = line.trimmingCharacters(in: .whitespaces)
            let upper = stripped.uppercased()
            if upper.hasPrefix("TITLE:") {
                let value = String(stripped.dropFirst("TITLE:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty {
                    parsedTitle = value
                }
                inSummary = false
            } else if upper.hasPrefix("SUMMARY:") {
                let value = String(stripped.dropFirst("SUMMARY:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty {
                    summaryLines.append(value)
                }
                inSummary = true
            } else if inSummary {
                summaryLines.append(line)
            }
        }

        let parsedSummary = summaryLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if parsedTitle != nil || !parsedSummary.isEmpty {
            return (
                parsedTitle.map { CaptureCardBuilder.sanitizeTitle($0, fallback: fallbackTitle) } ?? fallbackTitle,
                parsedSummary.isEmpty ? fallbackSummary : parsedSummary
            )
        }

        // Fallback if plain prose returned
        return (fallbackTitle, trimmed)
    }

    private static func unwrapCodeFence(_ text: String) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.count >= 3,
            lines.first?.trimmingCharacters(in: .whitespaces).hasPrefix("```") == true,
            lines.last?.trimmingCharacters(in: .whitespaces) == "```"
        else {
            return text
        }
        return lines.dropFirst().dropLast().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func buildCapturePrompt(
        intent: String,
        sourceLink: String?,
        threadSnapshot: String,
        linkedDocuments: [LinkedDocumentExcerpt]
    ) -> String {
        var parts: [String] = [
            "Shape a concise Kaban card title and summary from this captured Slack context.",
            "Return ONLY:",
            "TITLE: <single-line actionable title>",
            "SUMMARY:",
            "<2-4 sentence factual summary>",
            "",
            "Owner Intent:",
            intent.isEmpty ? "(none provided)" : intent,
        ]
        if let sourceLink, !sourceLink.isEmpty {
            parts.append("")
            parts.append("Source Link: \(sourceLink)")
        }
        if !threadSnapshot.isEmpty {
            parts.append("")
            parts.append("Thread Snapshot:")
            parts.append(String(threadSnapshot.prefix(6_000)))
        }
        if !linkedDocuments.isEmpty {
            parts.append("")
            parts.append("Linked Documents:")
            for doc in linkedDocuments {
                parts.append("- \(doc.url.absoluteString)")
                if let excerpt = doc.excerpt {
                    parts.append(String(excerpt.prefix(1_500)))
                }
            }
        }
        return parts.joined(separator: "\n")
    }

    private func sanitizeSingleLine(_ value: String?) -> String? {
        guard let value else { return nil }
        let single = value
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return single.isEmpty ? nil : single
    }

    private static let fallbackCaptureSystemPrompt = """
    You are Amy (amy-capture), shaping a captured Slack message or thought into a clean Kaban work item.
    Write a crisp, actionable single-line TITLE and a factual 2-4 sentence SUMMARY grounded strictly in the provided intent, thread snapshot, and linked documents.
    Do NOT invent details, guess priority, or emit external messages.
    """

    private static func runWithTimeout<T: Sendable>(
        seconds: UInt64,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: seconds * 1_000_000_000)
                throw CancellationError()
            }
            guard let first = try await group.next() else {
                throw CancellationError()
            }
            group.cancelAll()
            return first
        }
    }
}
