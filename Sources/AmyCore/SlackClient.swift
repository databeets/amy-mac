import Foundation

/// Parsed Slack message permalink (`https://<ws>.slack.com/archives/<channel>/p<16digits>`).
public struct SlackPermalink: Equatable, Sendable {
    public let url: String
    public let workspace: String
    public let channelID: String
    public let messageTS: String
    public let threadTS: String?

    public init(
        url: String,
        workspace: String,
        channelID: String,
        messageTS: String,
        threadTS: String? = nil
    ) {
        self.url = url
        self.workspace = workspace
        self.channelID = channelID
        self.messageTS = messageTS
        self.threadTS = threadTS
    }

    /// Root thread timestamp to query via `conversations.replies`.
    public var effectiveThreadTS: String {
        threadTS ?? messageTS
    }

    /// Deterministic Kaban `external_ref` matching Slack capture conventions.
    public var externalRef: String {
        "slack-capture:\(channelID):\(messageTS)"
    }

    public static func parse(_ urlString: String) -> SlackPermalink? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            let components = URLComponents(string: trimmed),
            let scheme = components.scheme?.lowercased(),
            scheme == "https",
            let host = components.host?.lowercased(),
            host.hasSuffix(".slack.com")
        else {
            return nil
        }

        let workspace = String(host.dropLast(".slack.com".count))
        guard !workspace.isEmpty, !workspace.contains("..") else {
            return nil
        }

        let segments = components.path
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        guard segments.count == 3,
            segments[0] == "archives"
        else {
            return nil
        }

        let channelID = segments[1]
        guard isAlphanumericIdentifier(channelID) else {
            return nil
        }

        let messageSegment = segments[2]
        guard messageSegment.hasPrefix("p") else {
            return nil
        }
        let digits = String(messageSegment.dropFirst())
        guard digits.count == 16, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber) else {
            return nil
        }

        let messageTS = "\(digits.prefix(10)).\(digits.suffix(6))"
        let threadTSRaw = components.queryItems?
            .first(where: { $0.name == "thread_ts" })?
            .value?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let threadTS = (threadTSRaw?.isEmpty == false) ? threadTSRaw : nil

        return SlackPermalink(
            url: trimmed,
            workspace: workspace,
            channelID: channelID,
            messageTS: messageTS,
            threadTS: threadTS
        )
    }

    /// Extracts the first valid Slack permalink embedded anywhere in arbitrary text (e.g., clipboard contents).
    public static func findFirst(in text: String) -> SlackPermalink? {
        for url in SlackClient.extractLinks(from: text) {
            if let parsed = parse(url.absoluteString) {
                return parsed
            }
        }
        return nil
    }

    private static func isAlphanumericIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.unicodeScalars.allSatisfy { scalar in
            (scalar.value >= 48 && scalar.value <= 57)
                || (scalar.value >= 65 && scalar.value <= 90)
                || (scalar.value >= 97 && scalar.value <= 122)
        }
    }
}

public struct SlackThreadMessage: Equatable, Sendable {
    public let ts: String
    public let userID: String?
    public let senderName: String
    public let text: String
    public let links: [URL]

    public init(
        ts: String,
        userID: String? = nil,
        senderName: String,
        text: String,
        links: [URL] = []
    ) {
        self.ts = ts
        self.userID = userID
        self.senderName = senderName
        self.text = text
        self.links = links
    }
}

public struct SlackThreadSnapshot: Equatable, Sendable {
    public let permalink: SlackPermalink?
    public let rawLink: String?
    public let messages: [SlackThreadMessage]
    public let links: [URL]
    public let googleDocsLinks: [URL]
    public let markdown: String
    public let fetchedFromAPI: Bool
    public let fallbackReason: String?

    public init(
        permalink: SlackPermalink?,
        rawLink: String?,
        messages: [SlackThreadMessage],
        links: [URL],
        googleDocsLinks: [URL],
        markdown: String,
        fetchedFromAPI: Bool,
        fallbackReason: String? = nil
    ) {
        self.permalink = permalink
        self.rawLink = rawLink
        self.messages = messages
        self.links = links
        self.googleDocsLinks = googleDocsLinks
        self.markdown = markdown
        self.fetchedFromAPI = fetchedFromAPI
        self.fallbackReason = fallbackReason
    }
}

public enum SlackClientError: Error, Equatable, Sendable, LocalizedError {
    case missingToken
    case invalidAPIURL(String)
    case httpStatus(Int)
    case apiError(String)
    case decodingFailed(String)

    public var errorDescription: String? {
        switch self {
        case .missingToken:
            "No Slack token configured."
        case .invalidAPIURL(let url):
            "Invalid Slack API URL: \(url)"
        case .httpStatus(let code):
            "Slack API returned HTTP \(code)."
        case .apiError(let code):
            "Slack API error: \(code)"
        case .decodingFailed(let detail):
            "Failed to decode Slack response: \(detail)"
        }
    }
}

/// Strictly read-only Slack Web API client (`conversations.replies`, `conversations.history`, `users.info`).
public final class SlackClient: @unchecked Sendable {
    public static let defaultAPIBaseURL = "https://slack.com/api"

    private let apiBaseURL: String
    private let tokenProvider: @Sendable () -> String?
    private let transport: any HTTPTransport
    private let decoder = JSONDecoder()
    private let cacheLock = NSLock()
    private var userNameCache: [String: String] = [:]

    public convenience init(
        apiBaseURL: String = SlackClient.defaultAPIBaseURL,
        token: String?,
        transport: any HTTPTransport = URLSessionHTTPTransport()
    ) {
        self.init(
            apiBaseURL: apiBaseURL,
            tokenProvider: { token },
            transport: transport
        )
    }

    public init(
        apiBaseURL: String = SlackClient.defaultAPIBaseURL,
        tokenProvider: @escaping @Sendable () -> String?,
        transport: any HTTPTransport = URLSessionHTTPTransport()
    ) {
        var normalized = apiBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        self.apiBaseURL = normalized.isEmpty ? Self.defaultAPIBaseURL : normalized
        self.tokenProvider = tokenProvider
        self.transport = transport
    }

    /// Fetches thread messages via `conversations.replies` (with `conversations.history` fallback) and resolves sender names.
    public func fetchThread(permalink: SlackPermalink) async throws -> SlackThreadSnapshot {
        guard let token = currentToken() else {
            throw SlackClientError.missingToken
        }

        let rawMessages = try await fetchMessagesWithFallback(permalink: permalink, token: token)

        var userIDs = Set<String>()
        for message in rawMessages {
            if let uid = message.user?.trimmingCharacters(in: .whitespacesAndNewlines), !uid.isEmpty {
                userIDs.insert(uid)
            }
            for mentionID in Self.extractMentionUserIDs(from: message.text ?? "") {
                userIDs.insert(mentionID)
            }
        }

        var resolvedUsers: [String: String] = [:]
        for uid in userIDs.sorted() {
            if let name = await resolveUserName(userID: uid, token: token) {
                resolvedUsers[uid] = name
            }
        }

        var threadMessages: [SlackThreadMessage] = []
        var allLinks: [URL] = []
        var seenLinks = Set<String>()

        for raw in rawMessages {
            let sender = resolveSenderLabel(message: raw, resolvedUsers: resolvedUsers)
            let rawText = raw.text ?? ""
            let formatted = Self.formatSlackText(rawText, userNames: resolvedUsers)
            let msgLinks = Self.extractLinks(from: rawText)
            for link in msgLinks where seenLinks.insert(link.absoluteString).inserted {
                allLinks.append(link)
            }
            threadMessages.append(
                SlackThreadMessage(
                    ts: raw.ts ?? permalink.messageTS,
                    userID: raw.user,
                    senderName: sender,
                    text: formatted,
                    links: msgLinks
                )
            )
        }

        let googleDocs = allLinks.filter(Self.isGoogleDocsURL)
        let markdown = Self.renderMarkdownSnapshot(
            messages: threadMessages,
            links: allLinks,
            googleDocsLinks: googleDocs
        )

        return SlackThreadSnapshot(
            permalink: permalink,
            rawLink: permalink.url,
            messages: threadMessages,
            links: allLinks,
            googleDocsLinks: googleDocs,
            markdown: markdown,
            fetchedFromAPI: true
        )
    }

    /// Non-throwing capture helper: uses Slack API when permalink + token are available, otherwise falls back cleanly to preview text.
    public func fetchThreadSnapshot(link: String?, preview: String?) async -> SlackThreadSnapshot {
        let trimmedLink = link?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanLink = (trimmedLink?.isEmpty == false) ? trimmedLink : nil
        let trimmedPreview = preview?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let parsedPermalink = cleanLink.flatMap(SlackPermalink.parse)

        var fallbackReason: String?
        if let parsedPermalink {
            if currentToken() != nil {
                do {
                    let snapshot = try await fetchThread(permalink: parsedPermalink)
                    if !snapshot.messages.isEmpty || trimmedPreview.isEmpty {
                        return snapshot
                    }
                } catch {
                    fallbackReason = error.localizedDescription
                }
            } else {
                fallbackReason = SlackClientError.missingToken.localizedDescription
            }
        }

        let previewLinks = Self.extractLinks(from: trimmedPreview)
        let googleDocs = previewLinks.filter(Self.isGoogleDocsURL)
        let fallbackMarkdown: String
        if !trimmedPreview.isEmpty {
            fallbackMarkdown = trimmedPreview
        } else if let cleanLink {
            fallbackMarkdown = "_Thread preview unavailable; captured link: \(cleanLink)_"
        } else {
            fallbackMarkdown = "_No thread preview provided._"
        }

        return SlackThreadSnapshot(
            permalink: parsedPermalink,
            rawLink: cleanLink,
            messages: [],
            links: previewLinks,
            googleDocsLinks: googleDocs,
            markdown: fallbackMarkdown,
            fetchedFromAPI: false,
            fallbackReason: fallbackReason
        )
    }

    // MARK: - Link Extraction & Formatting

    public static func isGoogleDocsURL(_ url: URL) -> Bool {
        url.host?.lowercased() == "docs.google.com"
    }

    public static func extractGoogleDocsLinks(from text: String) -> [URL] {
        extractLinks(from: text).filter(isGoogleDocsURL)
    }

    public static func extractLinks(from text: String) -> [URL] {
        guard !text.isEmpty else { return [] }
        var urls: [URL] = []
        var seen = Set<String>()

        func appendCandidate(_ raw: String) {
            var candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            while let last = candidate.last, ".,;)>]\"'".contains(last) {
                if last == ")" && candidate.filter({ $0 == "(" }).count >= candidate.filter({ $0 == ")" }).count {
                    break
                }
                candidate.removeLast()
            }
            guard let url = URL(string: candidate),
                let scheme = url.scheme?.lowercased(),
                scheme == "http" || scheme == "https",
                url.host != nil
            else {
                return
            }
            if seen.insert(url.absoluteString).inserted {
                urls.append(url)
            }
        }

        let pattern = #"<(https?://[^|>\s]+)(?:\|[^>]*)?>|(https?://[^\s<>\]"'|]+)"#
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            for match in regex.matches(in: text, range: range) {
                if let r1 = Range(match.range(at: 1), in: text) {
                    appendCandidate(String(text[r1]))
                } else if let r2 = Range(match.range(at: 2), in: text) {
                    appendCandidate(String(text[r2]))
                }
            }
        }

        return urls
    }

    public static func formatSlackText(_ raw: String, userNames: [String: String] = [:]) -> String {
        var result = raw

        // Replace Slack user mentions: <@U12345|display> or <@U12345>
        if let userRegex = try? NSRegularExpression(pattern: #"<@([A-Za-z0-9]+)(?:\|([^>]+))?>"#) {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            let matches = userRegex.matches(in: result, range: range).reversed()
            for match in matches {
                guard let fullRange = Range(match.range, in: result),
                    let idRange = Range(match.range(at: 1), in: result)
                else { continue }
                let userID = String(result[idRange])
                let inlineName = Range(match.range(at: 2), in: result).map { String(result[$0]) }
                let display = userNames[userID] ?? inlineName ?? userID
                result.replaceSubrange(fullRange, with: "@\(display)")
            }
        }

        // Replace Slack channel mentions: <#C12345|general>
        if let channelRegex = try? NSRegularExpression(pattern: #"<#([A-Za-z0-9]+)(?:\|([^>]+))?>"#) {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            let matches = channelRegex.matches(in: result, range: range).reversed()
            for match in matches {
                guard let fullRange = Range(match.range, in: result),
                    let idRange = Range(match.range(at: 1), in: result)
                else { continue }
                let channelID = String(result[idRange])
                let label = Range(match.range(at: 2), in: result).map { String(result[$0]) } ?? channelID
                result.replaceSubrange(fullRange, with: "#\(label)")
            }
        }

        // Replace Slack links: <https://...|label> or <https://...>
        if let linkRegex = try? NSRegularExpression(pattern: #"<(https?://[^|>\s]+)(?:\|([^>]+))?>"#) {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            let matches = linkRegex.matches(in: result, range: range).reversed()
            for match in matches {
                guard let fullRange = Range(match.range, in: result),
                    let urlRange = Range(match.range(at: 1), in: result)
                else { continue }
                let url = String(result[urlRange])
                if let labelRange = Range(match.range(at: 2), in: result) {
                    let label = String(result[labelRange])
                    result.replaceSubrange(fullRange, with: "[\(label)](\(url))")
                } else {
                    result.replaceSubrange(fullRange, with: url)
                }
            }
        }

        result = result
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")

        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func renderMarkdownSnapshot(
        messages: [SlackThreadMessage],
        links: [URL],
        googleDocsLinks: [URL]
    ) -> String {
        guard !messages.isEmpty else {
            return "_No messages in thread._"
        }

        var lines: [String] = []
        for message in messages {
            let timestamp = formatUnixTimestamp(message.ts)
            let bodyText = message.text.isEmpty ? "_(empty message)_" : message.text
            lines.append("**\(message.senderName)** (\(timestamp)):")
            lines.append(bodyText)
            lines.append("")
        }

        if !googleDocsLinks.isEmpty {
            lines.append("Google Docs:")
            for url in googleDocsLinks {
                lines.append("- [Google Doc](\(url.absoluteString))")
            }
        } else if !links.isEmpty {
            lines.append("Links:")
            for url in links {
                lines.append("- \(url.absoluteString)")
            }
        }

        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Private API Helpers

    private func fetchMessagesWithFallback(
        permalink: SlackPermalink,
        token: String
    ) async throws -> [SlackAPIMessage] {
        var primaryError: Error?
        do {
            let replies = try await fetchConversationReplies(
                channelID: permalink.channelID,
                ts: permalink.effectiveThreadTS,
                token: token
            )
            if !replies.isEmpty {
                return replies
            }
        } catch {
            primaryError = error
        }

        do {
            let history = try await fetchConversationHistory(
                channelID: permalink.channelID,
                ts: permalink.messageTS,
                token: token
            )
            if !history.isEmpty {
                return history
            }
        } catch {
            if let primaryError {
                throw primaryError
            }
            throw error
        }

        if let primaryError {
            throw primaryError
        }
        return []
    }

    private func fetchConversationReplies(
        channelID: String,
        ts: String,
        token: String
    ) async throws -> [SlackAPIMessage] {
        let request = try makeSlackGETRequest(
            endpoint: "conversations.replies",
            queryItems: [
                URLQueryItem(name: "channel", value: channelID),
                URLQueryItem(name: "ts", value: ts),
                URLQueryItem(name: "inclusive", value: "true"),
                URLQueryItem(name: "limit", value: "100"),
            ],
            token: token
        )
        let response: SlackMessagesResponse = try await performSlackRequest(request)
        if !response.ok {
            throw SlackClientError.apiError(response.error ?? "unknown_error")
        }
        return response.messages ?? []
    }

    private func fetchConversationHistory(
        channelID: String,
        ts: String,
        token: String
    ) async throws -> [SlackAPIMessage] {
        let request = try makeSlackGETRequest(
            endpoint: "conversations.history",
            queryItems: [
                URLQueryItem(name: "channel", value: channelID),
                URLQueryItem(name: "latest", value: ts),
                URLQueryItem(name: "oldest", value: ts),
                URLQueryItem(name: "inclusive", value: "true"),
                URLQueryItem(name: "limit", value: "1"),
            ],
            token: token
        )
        let response: SlackMessagesResponse = try await performSlackRequest(request)
        if !response.ok {
            throw SlackClientError.apiError(response.error ?? "unknown_error")
        }
        return response.messages ?? []
    }

    private func resolveUserName(userID: String, token: String) async -> String? {
        if let cached = cacheLock.withLock({ userNameCache[userID] }) {
            return cached
        }
        guard let request = try? makeSlackGETRequest(
            endpoint: "users.info",
            queryItems: [URLQueryItem(name: "user", value: userID)],
            token: token
        ) else {
            return nil
        }
        guard let response: SlackUserInfoResponse = try? await performSlackRequest(request),
            response.ok,
            let user = response.user
        else {
            return nil
        }
        let candidates = [
            user.profile?.displayName,
            user.profile?.realName,
            user.realName,
            user.name,
        ]
        guard let resolved = candidates
            .compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines) })
            .first(where: { !$0.isEmpty })
        else {
            return nil
        }
        cacheLock.withLock {
            userNameCache[userID] = resolved
        }
        return resolved
    }

    private func resolveSenderLabel(message: SlackAPIMessage, resolvedUsers: [String: String]) -> String {
        if let userID = message.user, let name = resolvedUsers[userID], !name.isEmpty {
            return name
        }
        if let botName = message.botProfile?.name?.trimmingCharacters(in: .whitespacesAndNewlines), !botName.isEmpty {
            return botName
        }
        if let username = message.username?.trimmingCharacters(in: .whitespacesAndNewlines), !username.isEmpty {
            return username
        }
        if let userID = message.user, !userID.isEmpty {
            return userID
        }
        return "Slack User"
    }

    private func currentToken() -> String? {
        guard let raw = tokenProvider()?.trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty
        else {
            return nil
        }
        return raw
    }

    private func makeSlackGETRequest(
        endpoint: String,
        queryItems: [URLQueryItem],
        token: String
    ) throws -> URLRequest {
        guard var components = URLComponents(string: "\(apiBaseURL)/\(endpoint)") else {
            throw SlackClientError.invalidAPIURL(apiBaseURL)
        }
        components.queryItems = queryItems
        guard let url = components.url else {
            throw SlackClientError.invalidAPIURL(apiBaseURL)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    private func performSlackRequest<T: Decodable>(_ request: URLRequest) async throws -> T {
        let (head, data) = try await transport.data(for: request)
        guard (200..<300).contains(head.statusCode) else {
            throw SlackClientError.httpStatus(head.statusCode)
        }
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw SlackClientError.decodingFailed(error.localizedDescription)
        }
    }

    private static func extractMentionUserIDs(from text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"<@([A-Za-z0-9]+)(?:\|[^>]+)?>"#) else {
            return []
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            Range(match.range(at: 1), in: text).map { String(text[$0]) }
        }
    }

    private static func formatUnixTimestamp(_ ts: String) -> String {
        guard let secondsString = ts.split(separator: ".").first,
            let seconds = TimeInterval(secondsString)
        else {
            return ts
        }
        let date = Date(timeIntervalSince1970: seconds)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }
}

// MARK: - Slack API Wire Models

private struct SlackMessagesResponse: Decodable {
    let ok: Bool
    let error: String?
    let messages: [SlackAPIMessage]?
}

private struct SlackAPIMessage: Decodable {
    let ts: String?
    let user: String?
    let text: String?
    let username: String?
    let botProfile: SlackBotProfile?

    private enum CodingKeys: String, CodingKey {
        case ts
        case user
        case text
        case username
        case botProfile = "bot_profile"
    }
}

private struct SlackBotProfile: Decodable {
    let name: String?
}

private struct SlackUserInfoResponse: Decodable {
    let ok: Bool
    let error: String?
    let user: SlackAPIUser?
}

private struct SlackAPIUser: Decodable {
    let id: String?
    let name: String?
    let realName: String?
    let profile: SlackAPIUserProfile?

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case realName = "real_name"
        case profile
    }
}

private struct SlackAPIUserProfile: Decodable {
    let displayName: String?
    let realName: String?

    private enum CodingKeys: String, CodingKey {
        case displayName = "display_name"
        case realName = "real_name"
    }
}
