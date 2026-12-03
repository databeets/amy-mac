import Foundation
import Synchronization

// MARK: - HTTP Transport Abstraction

public struct HTTPResponseHead: Sendable, Equatable {
    public let statusCode: Int
    public let contentType: String?

    public init(statusCode: Int, contentType: String? = nil) {
        self.statusCode = statusCode
        self.contentType = contentType
    }

    public var mediaType: String? {
        contentType?
            .split(separator: ";")
            .first
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    }
}

public typealias HTTPByteChunkStream = AsyncThrowingStream<Data, any Error>

public protocol HTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (HTTPResponseHead, Data)
    func stream(for request: URLRequest) async throws -> (HTTPResponseHead, HTTPByteChunkStream)
}

/// Real `URLSession` transport with ephemeral sessions, disabled redirects, and streaming SSE support.
public final class URLSessionHTTPTransport: HTTPTransport {
    private let requestSession: URLSession
    private let streamSession: URLSession

    public init(
        requestTimeout: TimeInterval = 15,
        streamIdleTimeout: TimeInterval = 86_400,
        protocolClasses: [AnyClass]? = nil
    ) {
        let redirectRefuser = RedirectRefuser()
        self.requestSession = URLSession(
            configuration: Self.ephemeralConfiguration(timeout: requestTimeout, protocolClasses: protocolClasses),
            delegate: redirectRefuser,
            delegateQueue: nil
        )
        self.streamSession = URLSession(
            configuration: Self.ephemeralConfiguration(timeout: streamIdleTimeout, protocolClasses: protocolClasses),
            delegate: redirectRefuser,
            delegateQueue: nil
        )
    }

    deinit {
        requestSession.invalidateAndCancel()
        streamSession.invalidateAndCancel()
    }

    private static func ephemeralConfiguration(
        timeout: TimeInterval,
        protocolClasses: [AnyClass]? = nil
    ) -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = 7 * 86_400
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCredentialStorage = nil
        config.waitsForConnectivity = false
        if let protocolClasses {
            config.protocolClasses = protocolClasses
        }
        return config
    }

    public func data(for request: URLRequest) async throws -> (HTTPResponseHead, Data) {
        let (data, response) = try await requestSession.data(for: request)
        return (Self.head(from: response), data)
    }

    public func stream(for request: URLRequest) async throws -> (HTTPResponseHead, HTTPByteChunkStream) {
        let (stream, continuation) = HTTPByteChunkStream.makeStream()
        let delegate = StreamingTaskDelegate(continuation: continuation)
        let task = streamSession.dataTask(with: request)
        task.delegate = delegate
        continuation.onTermination = { _ in
            task.cancel()
        }
        let head = try await withTaskCancellationHandler {
            try await delegate.start(task)
        } onCancel: {
            task.cancel()
        }
        return (head, stream)
    }

    static func head(from response: URLResponse) -> HTTPResponseHead {
        guard let http = response as? HTTPURLResponse else {
            return HTTPResponseHead(statusCode: 0, contentType: nil)
        }
        return HTTPResponseHead(
            statusCode: http.statusCode,
            contentType: http.value(forHTTPHeaderField: "Content-Type")
        )
    }
}

private final class RedirectRefuser: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}

private final class StreamingTaskDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let continuation: HTTPByteChunkStream.Continuation
    private var headContinuation: CheckedContinuation<HTTPResponseHead, any Error>?

    init(continuation: HTTPByteChunkStream.Continuation) {
        self.continuation = continuation
    }

    func start(_ task: URLSessionDataTask) async throws -> HTTPResponseHead {
        try await withCheckedThrowingContinuation { cont in
            lock.withLock {
                self.headContinuation = cont
            }
            task.resume()
        }
    }

    private func takeHeadContinuation() -> CheckedContinuation<HTTPResponseHead, any Error>? {
        lock.withLock {
            let pending = headContinuation
            headContinuation = nil
            return pending
        }
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse
    ) async -> URLSession.ResponseDisposition {
        takeHeadContinuation()?.resume(returning: URLSessionHTTPTransport.head(from: response))
        return .allow
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        continuation.yield(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        takeHeadContinuation()?.resume(throwing: error ?? URLError(.badServerResponse))
        if let error {
            continuation.finish(throwing: error)
        } else {
            continuation.finish()
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}

// MARK: - API Models

public struct OverviewCard: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let board: String
    public let title: String
    public let lane: String
    public let revision: Int?
    public let laneRevision: Int?
    public let type: String?
    public let goal: String?
    public let impact: Int?
    public let urgency: Int?
    public let source: String?
    public let externalRef: String?
    public let startDate: String?
    public let dueDate: String?
    public let parentId: String?
    public let eta: String?
    public let etaStatus: String?
    public let openQuestions: [String]
    public let created: String?
    public let updated: String?

    private enum CodingKeys: String, CodingKey {
        case id
        case board
        case title
        case lane
        case revision
        case laneRevision = "lane_revision"
        case type
        case goal
        case impact
        case urgency
        case source
        case externalRef = "external_ref"
        case startDate = "start_date"
        case dueDate = "due_date"
        case parentId = "parent_id"
        case eta
        case etaStatus = "eta_status"
        case openQuestions = "open_questions"
        case created
        case updated
    }

    public init(
        id: String,
        board: String,
        title: String,
        lane: String,
        revision: Int? = nil,
        laneRevision: Int? = nil,
        type: String? = nil,
        goal: String? = nil,
        impact: Int? = nil,
        urgency: Int? = nil,
        source: String? = nil,
        externalRef: String? = nil,
        startDate: String? = nil,
        dueDate: String? = nil,
        parentId: String? = nil,
        eta: String? = nil,
        etaStatus: String? = nil,
        openQuestions: [String] = [],
        created: String? = nil,
        updated: String? = nil
    ) {
        self.id = id
        self.board = board
        self.title = title
        self.lane = lane
        self.revision = revision
        self.laneRevision = laneRevision
        self.type = type
        self.goal = goal
        self.impact = impact
        self.urgency = urgency
        self.source = source
        self.externalRef = externalRef
        self.startDate = startDate
        self.dueDate = dueDate
        self.parentId = parentId
        self.eta = eta
        self.etaStatus = etaStatus
        self.openQuestions = openQuestions
        self.created = created
        self.updated = updated
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.board = try container.decode(String.self, forKey: .board)
        self.title = try container.decode(String.self, forKey: .title)
        self.lane = try container.decode(String.self, forKey: .lane)
        self.revision = try container.decodeIfPresent(Int.self, forKey: .revision)
        self.laneRevision = try container.decodeIfPresent(Int.self, forKey: .laneRevision)
        self.type = try container.decodeIfPresent(String.self, forKey: .type)
        self.goal = try container.decodeIfPresent(String.self, forKey: .goal)
        self.impact = try container.decodeIfPresent(Int.self, forKey: .impact)
        self.urgency = try container.decodeIfPresent(Int.self, forKey: .urgency)
        self.source = try container.decodeIfPresent(String.self, forKey: .source)
        self.externalRef = try container.decodeIfPresent(String.self, forKey: .externalRef)
        self.startDate = try container.decodeIfPresent(String.self, forKey: .startDate)
        self.dueDate = try container.decodeIfPresent(String.self, forKey: .dueDate)
        self.parentId = try container.decodeIfPresent(String.self, forKey: .parentId)
        self.eta = try container.decodeIfPresent(String.self, forKey: .eta)
        self.etaStatus = try container.decodeIfPresent(String.self, forKey: .etaStatus)
        self.openQuestions = try container.decodeIfPresent([String].self, forKey: .openQuestions) ?? []
        self.created = try container.decodeIfPresent(String.self, forKey: .created)
        self.updated = try container.decodeIfPresent(String.self, forKey: .updated)
    }

    public var asksForInput: Bool {
        lane == "needs-input" || !openQuestions.isEmpty
    }
}

public struct OverviewEntry: Codable, Equatable, Sendable, Identifiable {
    public let card: OverviewCard
    public let boardName: String
    public let laneName: String
    public let laneEntered: String?
    public let reasons: [String]
    public let overdue: Bool?
    public let dueSoon: Bool?

    public var id: String { "\(card.board)/\(card.id)" }

    private enum CodingKeys: String, CodingKey {
        case card
        case boardName = "board_name"
        case laneName = "lane_name"
        case laneEntered = "lane_entered"
        case reasons
        case overdue
        case dueSoon = "due_soon"
    }

    public init(
        card: OverviewCard,
        boardName: String,
        laneName: String,
        laneEntered: String? = nil,
        reasons: [String] = [],
        overdue: Bool? = nil,
        dueSoon: Bool? = nil
    ) {
        self.card = card
        self.boardName = boardName
        self.laneName = laneName
        self.laneEntered = laneEntered
        self.reasons = reasons
        self.overdue = overdue
        self.dueSoon = dueSoon
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.card = try container.decode(OverviewCard.self, forKey: .card)
        self.boardName = try container.decodeIfPresent(String.self, forKey: .boardName) ?? card.board
        self.laneName = try container.decodeIfPresent(String.self, forKey: .laneName) ?? card.lane
        self.laneEntered = try container.decodeIfPresent(String.self, forKey: .laneEntered)
        self.reasons = try container.decodeIfPresent([String].self, forKey: .reasons) ?? []
        self.overdue = try container.decodeIfPresent(Bool.self, forKey: .overdue)
        self.dueSoon = try container.decodeIfPresent(Bool.self, forKey: .dueSoon)
    }
}

public struct OverviewGroup: Codable, Equatable, Sendable {
    public let group: String
    public let count: Int
    public let entries: [OverviewEntry]

    public init(group: String, count: Int, entries: [OverviewEntry]) {
        self.group = group
        self.count = count
        self.entries = entries
    }

    private enum CodingKeys: String, CodingKey {
        case group
        case count
        case entries
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.group = try container.decode(String.self, forKey: .group)
        let entries = try container.decodeIfPresent([OverviewEntry].self, forKey: .entries) ?? []
        self.entries = entries
        self.count = try container.decodeIfPresent(Int.self, forKey: .count) ?? entries.count
    }
}

public struct OverviewSnapshot: Codable, Equatable, Sendable {
    public let at: String?
    public let lastEvent: String?
    public let groups: [OverviewGroup]
    public let overdue: [OverviewEntry]?

    private enum CodingKeys: String, CodingKey {
        case at
        case lastEvent = "last_event"
        case groups
        case overdue
    }

    public init(
        at: String? = nil,
        lastEvent: String? = nil,
        groups: [OverviewGroup] = [],
        overdue: [OverviewEntry]? = nil
    ) {
        self.at = at
        self.lastEvent = lastEvent
        self.groups = groups
        self.overdue = overdue
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.at = try container.decodeIfPresent(String.self, forKey: .at)
        self.lastEvent = try container.decodeIfPresent(String.self, forKey: .lastEvent)
        self.groups = try container.decodeIfPresent([OverviewGroup].self, forKey: .groups) ?? []
        self.overdue = try container.decodeIfPresent([OverviewEntry].self, forKey: .overdue)
    }

    public func group(named name: String) -> OverviewGroup? {
        groups.first { $0.group == name }
    }

    public var waitingEntries: [OverviewEntry] {
        group(named: "waiting-on-me")?.entries ?? []
    }

    public var stuckEntries: [OverviewEntry] {
        group(named: "stuck")?.entries ?? []
    }

    public var agentsWorkingEntries: [OverviewEntry] {
        group(named: "agents-working")?.entries ?? []
    }

    public var waitingOutsideEntries: [OverviewEntry] {
        group(named: "waiting-outside")?.entries ?? []
    }

    public var recentlyDoneEntries: [OverviewEntry] {
        group(named: "recently-done")?.entries ?? []
    }

    /// Total cards in gate lanes (`waiting-on-me`).
    public var waitingOnMeCount: Int {
        group(named: "waiting-on-me")?.count ?? 0
    }

    /// Gate cards specifically asking for user input (`needs-input` lane or open questions).
    public var needsInputCount: Int {
        waitingEntries.filter { $0.card.asksForInput }.count
    }

    /// Gate cards awaiting approval/decision excluding `needs-input` cards (when entries cover count).
    public var waitingGatesCount: Int {
        let total = waitingOnMeCount
        let entries = waitingEntries
        if entries.count >= total {
            return max(0, total - needsInputCount)
        }
        return total
    }

    /// Stalled / failed / aged runs and aged cards in the `stuck` group.
    public var stalledRunsCount: Int {
        group(named: "stuck")?.count ?? 0
    }

    /// Active non-done entries that are overdue according to top-level `overdue`, `entry.overdue`, or `due_date` strictly before `referenceDate` (`YYYY-MM-DD`).
    public func overdueEntries(
        asOf referenceDate: Date = Date(),
        timeZone: TimeZone = TimeZone(secondsFromGMT: 0)!
    ) -> [OverviewEntry] {
        let today = Self.dayString(from: referenceDate, timeZone: timeZone)
        let activeGroupNames: Set<String> = ["waiting-on-me", "agents-working", "waiting-outside", "stuck", "overdue"]
        var seen = Set<String>()
        var result: [OverviewEntry] = []

        if let topOverdue = overdue {
            for entry in topOverdue {
                guard seen.insert(entry.id).inserted else { continue }
                if entry.overdue != false {
                    result.append(entry)
                }
            }
        }

        for grp in groups where activeGroupNames.contains(grp.group) {
            for entry in grp.entries {
                guard seen.insert(entry.id).inserted else { continue }
                if grp.group == "overdue" {
                    if entry.overdue != false {
                        result.append(entry)
                    }
                } else if let serverOverdue = entry.overdue {
                    if serverOverdue {
                        result.append(entry)
                    }
                } else if let due = entry.card.dueDate, due.count >= 10 {
                    let dueDay = String(due.prefix(10))
                    if dueDay < today {
                        result.append(entry)
                    }
                }
            }
        }
        return result
    }

    public func overdueCount(
        asOf referenceDate: Date = Date(),
        timeZone: TimeZone = TimeZone(secondsFromGMT: 0)!
    ) -> Int {
        let derivedCount = overdueEntries(asOf: referenceDate, timeZone: timeZone).count
        let explicitGroupCount = group(named: "overdue")?.count ?? 0
        return max(derivedCount, explicitGroupCount)
    }

    public static func dayString(from date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d-%02d-%02d",
            components.year ?? 1970,
            components.month ?? 1,
            components.day ?? 1
        )
    }
}

public struct BoardSummary: Codable, Equatable, Sendable, Identifiable {
    public let key: String
    public let name: String
    public let created: String?

    public var id: String { key }

    public init(key: String, name: String, created: String? = nil) {
        self.key = key
        self.name = name
        self.created = created
    }
}

private struct BoardsEnvelope: Decodable {
    let boards: [BoardSummary]
}

public struct CardSummary: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let board: String
    public let title: String
    public let lane: String
    public let body: String?
    public let type: String?
    public let goal: String?
    public let impact: Int?
    public let urgency: Int?
    public let source: String?
    public let repo: String?
    public let change: String?
    public let dependsOn: [String]
    public let aiBudgetUsd: Double?
    public let externalRef: String?
    public let startDate: String?
    public let dueDate: String?
    public let parentId: String?
    public let eta: String?
    public let etaStatus: String?
    public let etaNote: String?
    public let revision: Int?
    public let laneRevision: Int?
    public let previousLane: String?
    public let commentCount: Int?
    public let openQuestions: [String]
    public let created: String?
    public let updated: String?

    private enum CodingKeys: String, CodingKey {
        case id
        case board
        case title
        case lane
        case body
        case type
        case goal
        case impact
        case urgency
        case source
        case repo
        case change
        case dependsOn = "depends_on"
        case aiBudgetUsd = "ai_budget_usd"
        case externalRef = "external_ref"
        case startDate = "start_date"
        case dueDate = "due_date"
        case parentId = "parent_id"
        case eta
        case etaStatus = "eta_status"
        case etaNote = "eta_note"
        case revision
        case laneRevision = "lane_revision"
        case previousLane = "previous_lane"
        case commentCount = "comment_count"
        case openQuestions = "open_questions"
        case created
        case updated
    }

    public init(
        id: String,
        board: String,
        title: String,
        lane: String,
        body: String? = nil,
        type: String? = nil,
        goal: String? = nil,
        impact: Int? = nil,
        urgency: Int? = nil,
        source: String? = nil,
        repo: String? = nil,
        change: String? = nil,
        dependsOn: [String] = [],
        aiBudgetUsd: Double? = nil,
        externalRef: String? = nil,
        startDate: String? = nil,
        dueDate: String? = nil,
        parentId: String? = nil,
        eta: String? = nil,
        etaStatus: String? = nil,
        etaNote: String? = nil,
        revision: Int? = nil,
        laneRevision: Int? = nil,
        previousLane: String? = nil,
        commentCount: Int? = nil,
        openQuestions: [String] = [],
        created: String? = nil,
        updated: String? = nil
    ) {
        self.id = id
        self.board = board
        self.title = title
        self.lane = lane
        self.body = body
        self.type = type
        self.goal = goal
        self.impact = impact
        self.urgency = urgency
        self.source = source
        self.repo = repo
        self.change = change
        self.dependsOn = dependsOn
        self.aiBudgetUsd = aiBudgetUsd
        self.externalRef = externalRef
        self.startDate = startDate
        self.dueDate = dueDate
        self.parentId = parentId
        self.eta = eta
        self.etaStatus = etaStatus
        self.etaNote = etaNote
        self.revision = revision
        self.laneRevision = laneRevision
        self.previousLane = previousLane
        self.commentCount = commentCount
        self.openQuestions = openQuestions
        self.created = created
        self.updated = updated
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.board = try container.decode(String.self, forKey: .board)
        self.title = try container.decode(String.self, forKey: .title)
        self.lane = try container.decode(String.self, forKey: .lane)
        self.body = try container.decodeIfPresent(String.self, forKey: .body)
        self.type = try container.decodeIfPresent(String.self, forKey: .type)
        self.goal = try container.decodeIfPresent(String.self, forKey: .goal)
        self.impact = try container.decodeIfPresent(Int.self, forKey: .impact)
        self.urgency = try container.decodeIfPresent(Int.self, forKey: .urgency)
        self.source = try container.decodeIfPresent(String.self, forKey: .source)
        self.repo = try container.decodeIfPresent(String.self, forKey: .repo)
        self.change = try container.decodeIfPresent(String.self, forKey: .change)
        self.dependsOn = try container.decodeIfPresent([String].self, forKey: .dependsOn) ?? []
        self.aiBudgetUsd = try container.decodeIfPresent(Double.self, forKey: .aiBudgetUsd)
        self.externalRef = try container.decodeIfPresent(String.self, forKey: .externalRef)
        self.startDate = try container.decodeIfPresent(String.self, forKey: .startDate)
        self.dueDate = try container.decodeIfPresent(String.self, forKey: .dueDate)
        self.parentId = try container.decodeIfPresent(String.self, forKey: .parentId)
        self.eta = try container.decodeIfPresent(String.self, forKey: .eta)
        self.etaStatus = try container.decodeIfPresent(String.self, forKey: .etaStatus)
        self.etaNote = try container.decodeIfPresent(String.self, forKey: .etaNote)
        self.revision = try container.decodeIfPresent(Int.self, forKey: .revision)
        self.laneRevision = try container.decodeIfPresent(Int.self, forKey: .laneRevision)
        self.previousLane = try container.decodeIfPresent(String.self, forKey: .previousLane)
        self.commentCount = try container.decodeIfPresent(Int.self, forKey: .commentCount)
        self.openQuestions = try container.decodeIfPresent([String].self, forKey: .openQuestions) ?? []
        self.created = try container.decodeIfPresent(String.self, forKey: .created)
        self.updated = try container.decodeIfPresent(String.self, forKey: .updated)
    }
}

private struct CardsEnvelope: Decodable {
    let cards: [CardSummary]
}

private struct SingleCardEnvelope: Decodable {
    let card: CardSummary
}

public struct CreateCardRequest: Codable, Equatable, Sendable {
    public var title: String
    public var body: String?
    public var type: String?
    public var lane: String?
    public var urgency: Int?
    public var source: String?
    public var externalRef: String?
    public var startDate: String?
    public var dueDate: String?
    public var parentId: String?
    public var actor: String?

    private enum CodingKeys: String, CodingKey {
        case title
        case body
        case type
        case lane
        case urgency
        case source
        case externalRef = "external_ref"
        case startDate = "start_date"
        case dueDate = "due_date"
        case parentId = "parent_id"
        case actor
    }

    public init(
        title: String,
        body: String? = nil,
        type: String? = nil,
        lane: String? = nil,
        urgency: Int? = nil,
        source: String? = nil,
        externalRef: String? = nil,
        startDate: String? = nil,
        dueDate: String? = nil,
        parentId: String? = nil,
        actor: String? = nil
    ) {
        self.title = title
        self.body = body
        self.type = type
        self.lane = lane
        self.urgency = urgency
        self.source = source
        self.externalRef = externalRef
        self.startDate = startDate
        self.dueDate = dueDate
        self.parentId = parentId
        self.actor = actor
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(title, forKey: .title)
        try container.encodeIfPresent(Self.nonEmpty(body), forKey: .body)
        try container.encodeIfPresent(Self.nonEmpty(type), forKey: .type)
        // Kaban's POST /cards uses extra="forbid" and rejects "lane"; KabanClient.createCard moves afterward when specified.
        try container.encodeIfPresent(urgency, forKey: .urgency)
        try container.encodeIfPresent(Self.nonEmpty(source), forKey: .source)
        try container.encodeIfPresent(Self.nonEmpty(externalRef), forKey: .externalRef)
        try container.encodeIfPresent(Self.nonEmpty(startDate), forKey: .startDate)
        try container.encodeIfPresent(Self.nonEmpty(dueDate), forKey: .dueDate)
        try container.encodeIfPresent(Self.nonEmpty(parentId), forKey: .parentId)
        try container.encodeIfPresent(Self.nonEmpty(actor), forKey: .actor)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}

public struct UpdateCardRequest: Codable, Equatable, Sendable {
    public var revision: Int
    public var title: String?
    public var body: String?
    public var urgency: Int?
    public var source: String?
    public var externalRef: String?
    public var actor: String?

    private enum CodingKeys: String, CodingKey {
        case revision
        case title
        case body
        case urgency
        case source
        case externalRef = "external_ref"
        case actor
    }

    public init(
        revision: Int,
        title: String? = nil,
        body: String? = nil,
        urgency: Int? = nil,
        source: String? = nil,
        externalRef: String? = nil,
        actor: String? = nil
    ) {
        self.revision = revision
        self.title = title
        self.body = body
        self.urgency = urgency
        self.source = source
        self.externalRef = externalRef
        self.actor = actor
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(revision, forKey: .revision)
        try container.encodeIfPresent(title.flatMap { $0.isEmpty ? nil : $0 }, forKey: .title)
        try container.encodeIfPresent(body, forKey: .body)
        try container.encodeIfPresent(urgency, forKey: .urgency)
        try container.encodeIfPresent(source.flatMap { $0.isEmpty ? nil : $0 }, forKey: .source)
        try container.encodeIfPresent(externalRef.flatMap { $0.isEmpty ? nil : $0 }, forKey: .externalRef)
        try container.encodeIfPresent(actor.flatMap { $0.isEmpty ? nil : $0 }, forKey: .actor)
    }
}

public struct CommentSummary: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let kind: String?
    public let answers: String?
    public let author: String?
    public let created: String?
    public let text: String

    public init(
        id: String,
        kind: String? = nil,
        answers: String? = nil,
        author: String? = nil,
        created: String? = nil,
        text: String
    ) {
        self.id = id
        self.kind = kind
        self.answers = answers
        self.author = author
        self.created = created
        self.text = text
    }
}

private struct MoveCardPayload: Encodable {
    let lane: String
    let actor: String?
}

private struct AddCommentPayload: Encodable {
    let text: String
    let actor: String?
    let kind: String?
    let answers: String?

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(text, forKey: .text)
        if let actor, !actor.isEmpty { try container.encode(actor, forKey: .actor) }
        if let kind, !kind.isEmpty { try container.encode(kind, forKey: .kind) }
        if let answers, !answers.isEmpty { try container.encode(answers, forKey: .answers) }
    }

    private enum CodingKeys: String, CodingKey {
        case text
        case actor
        case kind
        case answers
    }
}

private struct APIErrorEnvelope: Decodable {
    let error: String
}

// MARK: - SSE Parser

public struct KabanSSEEvent: Equatable, Sendable {
    public let event: String
    public let data: String
    public let id: String?
    public let hasOwnID: Bool

    public init(event: String, data: String, id: String? = nil, hasOwnID: Bool = false) {
        self.event = event
        self.data = data
        self.id = id
        self.hasOwnID = hasOwnID
    }

    public var isPing: Bool {
        event == "stream.ping" || (!hasOwnID && data.contains("\"stream.ping\""))
    }

    public var shouldTriggerOverviewRefresh: Bool {
        if isPing { return false }
        if hasOwnID { return true }
        return event == "message"
            || event.hasPrefix("card.")
            || event.hasPrefix("run.")
            || event.hasPrefix("board.")
            || event.hasPrefix("workflow.")
    }
}

/// Pure, incremental Server-Sent Events parser for `/api/v1/events/stream` and `/api/v1/events`.
public struct OverviewSSEParser: Sendable {
    public static let maxLineBytes = 1_048_576

    public private(set) var lineTooLong = false
    private var lineBuffer: [UInt8] = []
    private var lastWasCR = false
    private var atStreamStart = true
    private var eventType = ""
    private var dataLines: [String] = []
    private var hasData = false
    private var hasOwnID = false
    private var lastEventID: String?

    public init() {}

    public mutating func feed(_ text: String) -> [KabanSSEEvent] {
        feed(Array(text.utf8))
    }

    public mutating func feed(_ data: Data) -> [KabanSSEEvent] {
        feed(Array(data))
    }

    public mutating func feed<Bytes: Sequence>(_ bytes: Bytes) -> [KabanSSEEvent] where Bytes.Element == UInt8 {
        var events: [KabanSSEEvent] = []
        guard !lineTooLong else { return events }

        for byte in bytes {
            if lastWasCR {
                lastWasCR = false
                if byte == 0x0A { continue }
            }
            switch byte {
            case 0x0D:
                lastWasCR = true
                if let event = finishLine() { events.append(event) }
            case 0x0A:
                if let event = finishLine() { events.append(event) }
            default:
                guard lineBuffer.count < Self.maxLineBytes else {
                    lineTooLong = true
                    lineBuffer.removeAll()
                    return events
                }
                lineBuffer.append(byte)
            }
        }
        return events
    }

    private mutating func finishLine() -> KabanSSEEvent? {
        var bytes = lineBuffer
        lineBuffer.removeAll(keepingCapacity: true)
        if atStreamStart {
            atStreamStart = false
            if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
                bytes.removeFirst(3)
            }
        }
        if bytes.isEmpty {
            return dispatch()
        }
        if bytes.first == 0x3A {
            return nil
        }

        let text = String(decoding: bytes, as: UTF8.self)
        let field: Substring
        var value: Substring
        if let colon = text.firstIndex(of: ":") {
            field = text[..<colon]
            value = text[text.index(after: colon)...]
            if value.first == " " {
                value = value.dropFirst()
            }
        } else {
            field = Substring(text)
            value = ""
        }

        switch field {
        case "event":
            eventType = String(value)
        case "data":
            dataLines.append(String(value))
            hasData = true
        case "id":
            if !value.contains("\0") {
                let idString = String(value)
                lastEventID = idString
                hasOwnID = !idString.isEmpty
            }
        default:
            break
        }
        return nil
    }

    private mutating func dispatch() -> KabanSSEEvent? {
        defer {
            eventType = ""
            dataLines.removeAll(keepingCapacity: true)
            hasData = false
            hasOwnID = false
        }
        guard hasData else { return nil }
        let type = eventType.isEmpty ? "message" : eventType
        return KabanSSEEvent(
            event: type,
            data: dataLines.joined(separator: "\n"),
            id: lastEventID,
            hasOwnID: hasOwnID
        )
    }
}

// MARK: - Client & Errors

public enum KabanClientError: Error, Equatable, Sendable, LocalizedError {
    case invalidBaseURL(String)
    case httpStatus(Int, message: String)
    case decodingFailed(String)
    case invalidPathSegment(String)
    case invalidEventStream(String)

    public var errorDescription: String? {
        switch self {
        case .invalidBaseURL(let url):
            "Invalid Kaban server URL: \(url)"
        case .httpStatus(let code, let message):
            "Kaban API returned HTTP \(code): \(message)"
        case .decodingFailed(let detail):
            "Failed to decode Kaban API response: \(detail)"
        case .invalidPathSegment(let segment):
            "Invalid board or card identifier: \(segment)"
        case .invalidEventStream(let detail):
            "Invalid Kaban event stream: \(detail)"
        }
    }
}

/// Async/await HTTP client for Kaban's REST and SSE API.
public final class KabanClient: @unchecked Sendable {
    private let baseURLString: String
    private let tokenProvider: @Sendable () -> String?
    private let defaultActor: String
    private let transport: any HTTPTransport
    private let decoder: JSONDecoder
    private let encoder: JSONEncoder

    public convenience init(
        baseURL: String = AmySettings.defaultKabanBaseURL,
        token: String? = nil,
        defaultActor: String = AmySettings.defaultActorName,
        transport: any HTTPTransport = URLSessionHTTPTransport()
    ) {
        self.init(
            baseURL: baseURL,
            tokenProvider: { token },
            defaultActor: defaultActor,
            transport: transport
        )
    }

    public init(
        baseURL: String,
        tokenProvider: @escaping @Sendable () -> String?,
        defaultActor: String = AmySettings.defaultActorName,
        transport: any HTTPTransport = URLSessionHTTPTransport()
    ) {
        var normalized = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while normalized.hasSuffix("/") {
            normalized.removeLast()
        }
        self.baseURLString = normalized
        self.tokenProvider = tokenProvider
        self.defaultActor = defaultActor
        self.transport = transport
        self.decoder = JSONDecoder()
        self.encoder = JSONEncoder()
    }

    public func fetchOverview(group: String? = nil, limit: Int? = nil) async throws -> OverviewSnapshot {
        var queryItems: [URLQueryItem] = []
        if let group, !group.isEmpty {
            queryItems.append(URLQueryItem(name: "group", value: group))
        }
        if let limit {
            queryItems.append(URLQueryItem(name: "limit", value: String(limit)))
        }
        let request = try makeRequest(path: "/api/v1/overview", queryItems: queryItems, method: "GET")
        let (head, data) = try await transport.data(for: request)
        try validateStatus(head, data: data)
        return try decode(OverviewSnapshot.self, from: data)
    }

    public func fetchBoards() async throws -> [BoardSummary] {
        let request = try makeRequest(path: "/api/v1/boards", method: "GET")
        let (head, data) = try await transport.data(for: request)
        try validateStatus(head, data: data)
        if let envelope = try? decoder.decode(BoardsEnvelope.self, from: data) {
            return envelope.boards
        }
        return try decode([BoardSummary].self, from: data)
    }

    public func fetchCards(board: String, lane: String? = nil) async throws -> [CardSummary] {
        let safeBoard = try validatedSegment(board)
        var queryItems: [URLQueryItem] = []
        if let lane, !lane.isEmpty {
            queryItems.append(URLQueryItem(name: "lane", value: lane))
        }
        let request = try makeRequest(
            path: "/api/v1/boards/\(safeBoard)/cards",
            queryItems: queryItems,
            method: "GET"
        )
        let (head, data) = try await transport.data(for: request)
        try validateStatus(head, data: data)
        if let envelope = try? decoder.decode(CardsEnvelope.self, from: data) {
            return envelope.cards
        }
        return try decode([CardSummary].self, from: data)
    }

    public func fetchCard(board: String, cardId: String) async throws -> CardSummary {
        let safeBoard = try validatedSegment(board)
        let safeCardId = try validatedSegment(cardId)
        let request = try makeRequest(
            path: "/api/v1/boards/\(safeBoard)/cards/\(safeCardId)",
            method: "GET"
        )
        let (head, data) = try await transport.data(for: request)
        try validateStatus(head, data: data)
        return try decodeCard(from: data)
    }

    public func createCard(board: String, request cardRequest: CreateCardRequest) async throws -> CardSummary {
        let safeBoard = try validatedSegment(board)
        var payload = cardRequest
        payload.actor = resolvedActor(explicit: cardRequest.actor)
        let bodyData = try encoder.encode(payload)
        let request = try makeRequest(
            path: "/api/v1/boards/\(safeBoard)/cards",
            method: "POST",
            body: bodyData
        )
        let (head, data) = try await transport.data(for: request)
        try validateStatus(head, data: data)
        let createdCard = try decodeCard(from: data)

        if let targetLane = cardRequest.lane?.trimmingCharacters(in: .whitespacesAndNewlines),
            !targetLane.isEmpty,
            targetLane != createdCard.lane
        {
            return try await moveCard(
                board: safeBoard,
                cardId: createdCard.id,
                to: targetLane,
                actor: cardRequest.actor
            )
        }
        return createdCard
    }

    @discardableResult
    public func updateCard(
        board: String,
        cardId: String,
        request editRequest: UpdateCardRequest
    ) async throws -> CardSummary {
        let safeBoard = try validatedSegment(board)
        let safeCardId = try validatedSegment(cardId)
        var payload = editRequest
        payload.actor = resolvedActor(explicit: editRequest.actor)
        let bodyData = try encoder.encode(payload)
        let request = try makeRequest(
            path: "/api/v1/boards/\(safeBoard)/cards/\(safeCardId)",
            method: "PATCH",
            body: bodyData
        )
        let (head, data) = try await transport.data(for: request)
        try validateStatus(head, data: data)
        return try decodeCard(from: data)
    }

    @discardableResult
    public func moveCard(
        board: String,
        cardId: String,
        to lane: String,
        actor: String? = nil
    ) async throws -> CardSummary {
        let safeBoard = try validatedSegment(board)
        let safeCardId = try validatedSegment(cardId)
        let payload = MoveCardPayload(lane: lane, actor: resolvedActor(explicit: actor))
        let bodyData = try encoder.encode(payload)
        let request = try makeRequest(
            path: "/api/v1/boards/\(safeBoard)/cards/\(safeCardId)/move",
            method: "POST",
            body: bodyData
        )
        let (head, data) = try await transport.data(for: request)
        try validateStatus(head, data: data)
        return try decodeCard(from: data)
    }

    private func resolvedActor(explicit: String?) -> String? {
        let trimmed = explicit?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmed, !trimmed.isEmpty {
            return trimmed
        }
        if currentToken() == nil {
            let fallback = defaultActor.trimmingCharacters(in: .whitespacesAndNewlines)
            return fallback.isEmpty ? AmySettings.defaultActorName : fallback
        }
        return nil
    }

    private func decodeCard(from data: Data) throws -> CardSummary {
        if let card = try? decoder.decode(CardSummary.self, from: data) {
            return card
        }
        return try decode(SingleCardEnvelope.self, from: data).card
    }

    @discardableResult
    public func addComment(
        board: String,
        cardId: String,
        body: String,
        kind: String? = nil,
        answers: String? = nil
    ) async throws -> CommentSummary {
        let safeBoard = try validatedSegment(board)
        let safeCardId = try validatedSegment(cardId)
        let payload = AddCommentPayload(
            text: body,
            actor: currentToken() == nil ? defaultActor : nil,
            kind: kind,
            answers: answers
        )
        let bodyData = try encoder.encode(payload)
        let request = try makeRequest(
            path: "/api/v1/boards/\(safeBoard)/cards/\(safeCardId)/comments",
            method: "POST",
            body: bodyData
        )
        let (head, data) = try await transport.data(for: request)
        try validateStatus(head, data: data)
        return try decode(CommentSummary.self, from: data)
    }

    /// Opens an SSE subscription to `/api/v1/events/stream` (falling back to `/api/v1/events` on 404).
    public func eventStream(
        board: String? = nil,
        lastEventID: String? = nil
    ) -> AsyncThrowingStream<KabanSSEEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var queryItems: [URLQueryItem] = []
                    if let board, !board.isEmpty {
                        queryItems.append(URLQueryItem(name: "board", value: board))
                    }
                    let primary = try makeStreamRequest(
                        path: "/api/v1/events/stream",
                        queryItems: queryItems,
                        lastEventID: lastEventID
                    )
                    var (head, chunks) = try await transport.stream(for: primary)
                    if head.statusCode == 404 {
                        let fallback = try makeStreamRequest(
                            path: "/api/v1/events",
                            queryItems: queryItems,
                            lastEventID: lastEventID
                        )
                        (head, chunks) = try await transport.stream(for: fallback)
                    }

                    guard head.statusCode == 200 else {
                        throw KabanClientError.httpStatus(head.statusCode, message: "SSE stream refused")
                    }
                    if let mediaType = head.mediaType, mediaType != "text/event-stream" {
                        throw KabanClientError.invalidEventStream("Unexpected Content-Type: \(mediaType)")
                    }

                    var parser = OverviewSSEParser()
                    for try await chunk in chunks {
                        let events = parser.feed(chunk)
                        if parser.lineTooLong {
                            throw KabanClientError.invalidEventStream("SSE line exceeded 1 MiB limit")
                        }
                        for event in events {
                            continuation.yield(event)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    // MARK: - Helpers

    private func currentToken() -> String? {
        guard let raw = tokenProvider()?.trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty
        else {
            return nil
        }
        return raw
    }

    private func makeStreamRequest(
        path: String,
        queryItems: [URLQueryItem],
        lastEventID: String?
    ) throws -> URLRequest {
        var request = try makeRequest(
            path: path,
            queryItems: queryItems,
            method: "GET",
            accept: "text/event-stream"
        )
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        if let lastEventID, !lastEventID.isEmpty {
            request.setValue(lastEventID, forHTTPHeaderField: "Last-Event-ID")
        }
        return request
    }

    public func makeRequest(
        path: String,
        queryItems: [URLQueryItem] = [],
        method: String = "GET",
        accept: String = "application/json",
        body: Data? = nil
    ) throws -> URLRequest {
        guard let baseURL = URL(string: baseURLString),
            let scheme = baseURL.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            baseURL.host != nil,
            var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        else {
            throw KabanClientError.invalidBaseURL(baseURLString)
        }

        let basePath = components.path == "/" ? "" : components.path
        components.path = basePath + path
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        guard let url = components.url else {
            throw KabanClientError.invalidBaseURL(baseURLString)
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue(accept, forHTTPHeaderField: "Accept")
        if let token = currentToken() {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func validatedSegment(_ value: String) throws -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            trimmed != ".",
            trimmed != "..",
            !trimmed.contains("/"),
            !trimmed.contains("\\"),
            trimmed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
        else {
            throw KabanClientError.invalidPathSegment(value)
        }
        return trimmed
    }

    private func validateStatus(_ head: HTTPResponseHead, data: Data) throws {
        guard (200..<300).contains(head.statusCode) else {
            let message: String
            if let envelope = try? decoder.decode(APIErrorEnvelope.self, from: data),
                !envelope.error.isEmpty
            {
                message = envelope.error
            } else {
                let text = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                message = text.isEmpty ? HTTPURLResponse.localizedString(forStatusCode: head.statusCode) : text
            }
            throw KabanClientError.httpStatus(head.statusCode, message: message)
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw KabanClientError.decodingFailed(error.localizedDescription)
        }
    }
}
