import Foundation
import Synchronization
import Testing

@testable import AmyCore

private final class MockHTTPTransport: HTTPTransport, @unchecked Sendable {
    struct RecordedRequest: Sendable {
        let method: String
        let url: URL?
        let headers: [String: String]
        let body: Data?
    }

    private let lock = NSLock()
    private var _requests: [RecordedRequest] = []
    private let dataHandler: @Sendable (URLRequest) async throws -> (HTTPResponseHead, Data)
    private let streamHandler: @Sendable (URLRequest) async throws -> (HTTPResponseHead, HTTPByteChunkStream)

    init(
        dataHandler: @escaping @Sendable (URLRequest) async throws -> (HTTPResponseHead, Data),
        streamHandler: @escaping @Sendable (URLRequest) async throws -> (HTTPResponseHead, HTTPByteChunkStream) = { _ in
            let (stream, cont) = HTTPByteChunkStream.makeStream()
            cont.finish()
            return (HTTPResponseHead(statusCode: 200, contentType: "text/event-stream"), stream)
        }
    ) {
        self.dataHandler = dataHandler
        self.streamHandler = streamHandler
    }

    var requests: [RecordedRequest] {
        lock.withLock { _requests }
    }

    func data(for request: URLRequest) async throws -> (HTTPResponseHead, Data) {
        record(request)
        return try await dataHandler(request)
    }

    func stream(for request: URLRequest) async throws -> (HTTPResponseHead, HTTPByteChunkStream) {
        record(request)
        return try await streamHandler(request)
    }

    private func record(_ request: URLRequest) {
        lock.withLock {
            _requests.append(
                RecordedRequest(
                    method: request.httpMethod ?? "GET",
                    url: request.url,
                    headers: request.allHTTPHeaderFields ?? [:],
                    body: request.httpBody
                )
            )
        }
    }
}

@Suite struct KabanClientTests {
    @Test func overviewResilientDecodingAndCounts() async throws {
        let overviewJSON = #"""
        {
          "at": "2026-12-01T12:00:00Z",
          "last_event": "evt-009",
          "extra_top_level": "ignored",
          "groups": [
            {
              "group": "waiting-on-me",
              "count": 2,
              "entries": [
                {
                  "card": {
                    "id": "task-0001",
                    "board": "amy",
                    "title": "Approve daily Top 3",
                    "lane": "decide",
                    "revision": 1,
                    "lane_revision": 1,
                    "due_date": "2026-11-30",
                    "open_questions": [],
                    "unknown_field": 42
                  },
                  "board_name": "Amy Chief of Staff",
                  "lane_name": "Decide",
                  "reasons": []
                },
                {
                  "card": {
                    "id": "task-0002",
                    "board": "projects",
                    "title": "Clarify milestone owner",
                    "lane": "needs-input",
                    "revision": 2,
                    "lane_revision": 2,
                    "open_questions": ["c1"]
                  },
                  "board_name": "Projects",
                  "lane_name": "Needs input",
                  "reasons": []
                }
              ]
            },
            {
              "group": "stuck",
              "count": 1,
              "entries": [
                {
                  "card": {
                    "id": "task-0003",
                    "board": "factory",
                    "title": "Fix flaky integration test",
                    "lane": "implement",
                    "due_date": "2026-11-29"
                  },
                  "board_name": "Factory",
                  "lane_name": "Implement",
                  "reasons": ["run-stalled"]
                }
              ]
            },
            {
              "group": "recently-done",
              "count": 1,
              "entries": [
                {
                  "card": {
                    "id": "task-0004",
                    "board": "amy",
                    "title": "Completed task with old due date",
                    "lane": "done",
                    "due_date": "2026-11-01"
                  },
                  "board_name": "Amy",
                  "lane_name": "Done",
                  "reasons": []
                }
              ]
            }
          ]
        }
        """#

        let transport = MockHTTPTransport { _ in
            (HTTPResponseHead(statusCode: 200, contentType: "application/json"), Data(overviewJSON.utf8))
        }
        let client = KabanClient(baseURL: "http://127.0.0.1:4180", token: "tok-abc", transport: transport)
        let snapshot = try await client.fetchOverview()

        #expect(snapshot.lastEvent == "evt-009")
        #expect(snapshot.waitingOnMeCount == 2)
        #expect(snapshot.needsInputCount == 1)
        #expect(snapshot.waitingGatesCount == 1)
        #expect(snapshot.stalledRunsCount == 1)

        var comps = DateComponents()
        comps.year = 2026
        comps.month = 12
        comps.day = 1
        comps.timeZone = TimeZone(secondsFromGMT: 0)
        let dec1 = Calendar(identifier: .gregorian).date(from: comps)!
        // task-0001 (due 2026-11-30) and task-0003 (due 2026-11-29) are overdue; recently-done task-0004 is excluded.
        #expect(snapshot.overdueCount(asOf: dec1, timeZone: TimeZone(secondsFromGMT: 0)!) == 2)

        let req = try #require(transport.requests.first)
        #expect(req.url?.path == "/api/v1/overview")
        #expect(req.headers["Authorization"] == "Bearer tok-abc")
    }

    @Test func overviewTopLevelOverdueAndEntryFlags() async throws {
        let overviewJSON = #"""
        {
          "at": "2026-12-01T12:00:00Z",
          "last_event": "evt-010",
          "groups": [
            {
              "group": "waiting-on-me",
              "count": 2,
              "entries": [
                {
                  "card": {
                    "id": "task-0001",
                    "board": "amy",
                    "title": "Server-flagged overdue without due_date",
                    "lane": "decide"
                  },
                  "board_name": "Amy",
                  "lane_name": "Decide",
                  "reasons": [],
                  "overdue": true,
                  "due_soon": false
                },
                {
                  "card": {
                    "id": "task-0002",
                    "board": "amy",
                    "title": "Due soon gate card",
                    "lane": "decide",
                    "due_date": "2026-12-02"
                  },
                  "board_name": "Amy",
                  "lane_name": "Decide",
                  "reasons": [],
                  "overdue": false,
                  "due_soon": true
                }
              ]
            },
            {
              "group": "stuck",
              "count": 1,
              "entries": [
                {
                  "card": {
                    "id": "task-0003",
                    "board": "factory",
                    "title": "Omitted flag fallback overdue",
                    "lane": "implement",
                    "due_date": "2026-11-29"
                  },
                  "board_name": "Factory",
                  "lane_name": "Implement",
                  "reasons": ["run-stalled"]
                }
              ]
            }
          ],
          "overdue": [
            {
              "card": {
                "id": "task-0010",
                "board": "projects",
                "title": "Queued card past due",
                "lane": "backlog",
                "due_date": "2026-11-25"
              },
              "board_name": "Projects",
              "lane_name": "Backlog",
              "reasons": ["overdue"],
              "overdue": true,
              "due_soon": false
            },
            {
              "card": {
                "id": "task-0001",
                "board": "amy",
                "title": "Duplicate already in waiting-on-me",
                "lane": "decide"
              },
              "board_name": "Amy",
              "lane_name": "Decide",
              "reasons": ["overdue"],
              "overdue": true,
              "due_soon": false
            }
          ]
        }
        """#

        let transport = MockHTTPTransport { _ in
            (HTTPResponseHead(statusCode: 200, contentType: "application/json"), Data(overviewJSON.utf8))
        }
        let client = KabanClient(baseURL: "http://127.0.0.1:4180", transport: transport)
        let snapshot = try await client.fetchOverview()

        let topOverdue = try #require(snapshot.overdue)
        #expect(topOverdue.count == 2)
        #expect(topOverdue[0].card.id == "task-0010")
        #expect(topOverdue[0].card.lane == "backlog")
        #expect(topOverdue[0].overdue == true)
        #expect(topOverdue[0].dueSoon == false)

        let waitingEntries = snapshot.waitingEntries
        #expect(waitingEntries[0].overdue == true)
        #expect(waitingEntries[0].dueSoon == false)
        #expect(waitingEntries[1].overdue == false)
        #expect(waitingEntries[1].dueSoon == true)

        var comps = DateComponents()
        comps.year = 2026
        comps.month = 12
        comps.day = 1
        comps.timeZone = TimeZone(secondsFromGMT: 0)
        let dec1 = Calendar(identifier: .gregorian).date(from: comps)!

        // Deduplicated: projects/task-0010, amy/task-0001, factory/task-0003 => 3 overdue cards.
        let entries = snapshot.overdueEntries(asOf: dec1)
        #expect(entries.map(\.id) == ["projects/task-0010", "amy/task-0001", "factory/task-0003"])
        #expect(snapshot.overdueCount(asOf: dec1) == 3)
    }

    @Test func fetchBoardsAndCards() async throws {
        let boardsJSON = #"{"boards":[{"key":"amy","name":"Amy Chief of Staff","created":"2026-12-01T00:00:00Z"},{"key":"projects","name":"Projects"}]}"#
        let cardsJSON = #"{"cards":[{"id":"task-0010","board":"projects","title":"Launch API","lane":"planned","start_date":"2026-12-01","due_date":"2026-12-15","parent_id":"task-0001","open_questions":[]}]}"#

        let transport = MockHTTPTransport { request in
            if request.url?.path == "/api/v1/boards" {
                return (HTTPResponseHead(statusCode: 200, contentType: "application/json"), Data(boardsJSON.utf8))
            }
            return (HTTPResponseHead(statusCode: 200, contentType: "application/json"), Data(cardsJSON.utf8))
        }
        let client = KabanClient(baseURL: "http://127.0.0.1:4180", transport: transport)

        let boards = try await client.fetchBoards()
        #expect(boards.map(\.key) == ["amy", "projects"])

        let cards = try await client.fetchCards(board: "projects")
        #expect(cards.count == 1)
        #expect(cards[0].startDate == "2026-12-01")
        #expect(cards[0].dueDate == "2026-12-15")
        #expect(cards[0].parentId == "task-0001")
    }

    @Test func createCardPayloadAndAddComment() async throws {
        let createdCardJSON = #"{"id":"task-0042","board":"projects","title":"Ship Milestone 1","lane":"inbox","start_date":"2026-12-02","due_date":"2026-12-20","parent_id":"task-0001"}"#
        let movedCardJSON = #"{"id":"task-0042","board":"projects","title":"Ship Milestone 1","lane":"planned","start_date":"2026-12-02","due_date":"2026-12-20","parent_id":"task-0001"}"#
        let commentJSON = #"{"id":"c1","kind":"comment","answers":null,"author":"owner","created":"2026-12-01T12:00:00Z","text":"Looks good"}"#

        let transport = MockHTTPTransport { request in
            switch request.url?.path {
            case "/api/v1/boards/projects/cards":
                return (HTTPResponseHead(statusCode: 201, contentType: "application/json"), Data(createdCardJSON.utf8))
            case "/api/v1/boards/projects/cards/task-0042/move":
                return (HTTPResponseHead(statusCode: 200, contentType: "application/json"), Data(movedCardJSON.utf8))
            default:
                return (HTTPResponseHead(statusCode: 201, contentType: "application/json"), Data(commentJSON.utf8))
            }
        }

        let client = KabanClient(baseURL: "http://127.0.0.1:4180", token: nil, defaultActor: "owner", transport: transport)
        let card = try await client.createCard(
            board: "projects",
            request: CreateCardRequest(
                title: "Ship Milestone 1",
                body: "Details here",
                type: "change",
                lane: "planned",
                source: "amy-mac:promote",
                externalRef: "amy:msg:123",
                startDate: "2026-12-02",
                dueDate: "2026-12-20",
                parentId: "task-0001"
            )
        )
        #expect(card.id == "task-0042")
        #expect(card.lane == "planned")
        #expect(transport.requests.count == 2)

        let createReq = transport.requests[0]
        #expect(createReq.method == "POST")
        #expect(createReq.url?.path == "/api/v1/boards/projects/cards")
        #expect(createReq.headers["Content-Type"]?.contains("application/json") == true)
        let sentBody = try #require(createReq.body)
        let jsonObject = try #require(try JSONSerialization.jsonObject(with: sentBody) as? [String: Any])
        #expect(jsonObject["title"] as? String == "Ship Milestone 1")
        #expect(jsonObject["body"] as? String == "Details here")
        #expect(jsonObject["type"] as? String == "change")
        #expect(jsonObject["lane"] == nil)
        #expect(jsonObject["source"] as? String == "amy-mac:promote")
        #expect(jsonObject["external_ref"] as? String == "amy:msg:123")
        #expect(jsonObject["start_date"] as? String == "2026-12-02")
        #expect(jsonObject["due_date"] as? String == "2026-12-20")
        #expect(jsonObject["parent_id"] as? String == "task-0001")
        #expect(jsonObject["actor"] as? String == "owner")

        let moveReq = transport.requests[1]
        #expect(moveReq.method == "POST")
        #expect(moveReq.url?.path == "/api/v1/boards/projects/cards/task-0042/move")
        let moveBody = try #require(moveReq.body)
        let moveJSON = try #require(try JSONSerialization.jsonObject(with: moveBody) as? [String: Any])
        #expect(moveJSON["lane"] as? String == "planned")
        #expect(moveJSON["to"] == nil)
        #expect(moveJSON["actor"] as? String == "owner")

        let comment = try await client.addComment(board: "projects", cardId: "task-0042", body: "Looks good")
        #expect(comment.id == "c1")
        #expect(comment.text == "Looks good")
        let commentReq = transport.requests[2]
        let commentBody = try #require(try JSONSerialization.jsonObject(with: commentReq.body!) as? [String: Any])
        #expect(commentBody["text"] as? String == "Looks good")
        #expect(commentBody["actor"] as? String == "owner")

        // When lane is nil or already matches the created card's lane, no /move call is made.
        let noMoveTransport = MockHTTPTransport { _ in
            (HTTPResponseHead(statusCode: 201, contentType: "application/json"), Data(createdCardJSON.utf8))
        }
        let noMoveClient = KabanClient(baseURL: "http://127.0.0.1:4180", token: "tok", transport: noMoveTransport)
        let inboxCard = try await noMoveClient.createCard(
            board: "projects",
            request: CreateCardRequest(title: "Stay in inbox", lane: "inbox")
        )
        #expect(inboxCard.lane == "inbox")
        #expect(noMoveTransport.requests.count == 1)
        let noMoveBody = try #require(try JSONSerialization.jsonObject(with: noMoveTransport.requests[0].body!) as? [String: Any])
        #expect(noMoveBody["lane"] == nil)

        // Direct moveCard with bearer token sends "lane" and omits "actor" unless explicitly provided.
        let authedMoveTransport = MockHTTPTransport { _ in
            (HTTPResponseHead(statusCode: 200, contentType: "application/json"), Data(movedCardJSON.utf8))
        }
        let authedClient = KabanClient(
            baseURL: "http://127.0.0.1:4180",
            token: "owner-tok",
            defaultActor: "owner",
            transport: authedMoveTransport
        )
        _ = try await authedClient.moveCard(board: "projects", cardId: "task-0042", to: "planned")
        let authedMoveReq = try #require(authedMoveTransport.requests.first)
        #expect(authedMoveReq.headers["Authorization"] == "Bearer owner-tok")
        let authedMoveBody = try #require(authedMoveReq.body)
        let authedMoveJSON = try #require(try JSONSerialization.jsonObject(with: authedMoveBody) as? [String: Any])
        #expect(authedMoveJSON["lane"] as? String == "planned")
        #expect(authedMoveJSON["to"] == nil)
        #expect(authedMoveJSON["actor"] == nil)

        // Direct moveCard with explicit actor preserves the requested actor alongside "lane".
        _ = try await authedClient.moveCard(board: "projects", cardId: "task-0042", to: "decide", actor: "amy")
        let explicitMoveReq = try #require(authedMoveTransport.requests.last)
        let explicitMoveBody = try #require(explicitMoveReq.body)
        let explicitMoveJSON = try #require(try JSONSerialization.jsonObject(with: explicitMoveBody) as? [String: Any])
        #expect(explicitMoveJSON["lane"] as? String == "decide")
        #expect(explicitMoveJSON["actor"] as? String == "amy")
    }

    @Test func overviewSSEParserAndStreamFallback() async throws {
        var parser = OverviewSSEParser()
        let bomChunk = Data([0xEF, 0xBB, 0xBF]) + Data(": connected\r\n\r\nevent: stream.ping\r\ndata: {\"kind\":\"stream.ping\"}\r\n\r\n".utf8)
        let firstEvents = parser.feed(bomChunk)
        #expect(firstEvents.count == 1)
        #expect(firstEvents[0].isPing)
        #expect(!firstEvents[0].shouldTriggerOverviewRefresh)

        let secondEvents = parser.feed("event: card.moved\nid: evt-010\ndata: {\"board\":\"amy\"}\n\n")
        #expect(secondEvents.count == 1)
        #expect(secondEvents[0].event == "card.moved")
        #expect(secondEvents[0].id == "evt-010")
        #expect(secondEvents[0].hasOwnID)
        #expect(secondEvents[0].shouldTriggerOverviewRefresh)

        // Multi-line data + CRLF split across chunks
        let split1 = parser.feed("event: card.updated\nid: evt-011\ndata: line1\n")
        #expect(split1.isEmpty)
        let split2 = parser.feed("data: line2\r\n\r\n")
        #expect(split2.count == 1)
        #expect(split2[0].data == "line1\nline2")

        // Verify fallback from /api/v1/events/stream (404) -> /api/v1/events (200)
        let transport = MockHTTPTransport(
            dataHandler: { _ in (HTTPResponseHead(statusCode: 200), Data()) },
            streamHandler: { request in
                if request.url?.path == "/api/v1/events/stream" {
                    let (stream, cont) = HTTPByteChunkStream.makeStream()
                    cont.finish()
                    return (HTTPResponseHead(statusCode: 404, contentType: "application/json"), stream)
                }
                let (stream, cont) = HTTPByteChunkStream.makeStream()
                cont.yield(Data("event: stream.ping\ndata: {\"kind\":\"stream.ping\"}\n\n".utf8))
                cont.yield(Data("event: card.moved\nid: evt-100\ndata: {\"id\":\"evt-100\"}\n\n".utf8))
                cont.finish()
                return (HTTPResponseHead(statusCode: 200, contentType: "text/event-stream"), stream)
            }
        )
        let client = KabanClient(baseURL: "http://127.0.0.1:4180", transport: transport)
        var received: [KabanSSEEvent] = []
        for try await evt in client.eventStream() {
            received.append(evt)
        }
        #expect(received.count == 2)
        #expect(received[0].isPing)
        #expect(received[1].id == "evt-100")
        #expect(transport.requests.map { $0.url?.path } == ["/api/v1/events/stream", "/api/v1/events"])
    }

    @Test func errorHandlingAndInvalidSegmentGuards() async throws {
        let transport = MockHTTPTransport { _ in
            (
                HTTPResponseHead(statusCode: 401, contentType: "application/json"),
                Data(#"{"error":"invalid token"}"#.utf8)
            )
        }
        let client = KabanClient(baseURL: "http://127.0.0.1:4180", transport: transport)

        await #expect(throws: KabanClientError.httpStatus(401, message: "invalid token")) {
            _ = try await client.fetchOverview()
        }

        await #expect(throws: KabanClientError.invalidPathSegment("../etc")) {
            _ = try await client.fetchCards(board: "../etc")
        }

        let badClient = KabanClient(baseURL: "not-a-url", transport: transport)
        await #expect(throws: KabanClientError.invalidBaseURL("not-a-url")) {
            _ = try await badClient.fetchBoards()
        }
    }
}
