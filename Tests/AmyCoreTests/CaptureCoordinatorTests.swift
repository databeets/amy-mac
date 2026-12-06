import Foundation
import Testing

@testable import AmyCore

private final class MockCaptureURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var requestHandler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?

    static func setHandler(_ handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?) {
        lock.withLock {
            requestHandler = handler
        }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let handler = Self.lock.withLock { Self.requestHandler }
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        // URLSession converts httpBody to httpBodyStream inside URLProtocol; read stream when needed.
        var fullRequest = request
        if fullRequest.httpBody == nil, let bodyStream = request.httpBodyStream {
            bodyStream.open()
            defer { bodyStream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while bodyStream.hasBytesAvailable {
                let read = bodyStream.read(&buffer, maxLength: buffer.count)
                if read > 0 {
                    data.append(buffer, count: read)
                } else {
                    break
                }
            }
            fullRequest.httpBody = data
        }

        do {
            let (response, data) = try handler(fullRequest)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@Suite(.serialized) struct CaptureCoordinatorTests {
    @Test func urgencyDetectorExplicitToggleAndSpokenPhrasesOnly() {
        #expect(UrgencyDetector.isUrgent(toggle: true, comment: "take a look tomorrow"))
        #expect(UrgencyDetector.isUrgent(toggle: false, comment: "This needs attention now before deploy"))
        #expect(UrgencyDetector.isUrgent(toggle: false, comment: "URGENT: unblock customer"))
        #expect(UrgencyDetector.isUrgent(toggle: false, comment: "Requires Immediate Attention today"))
        #expect(UrgencyDetector.isUrgent(toggle: false, comment: "Please reply ASAP!"))

        // Defaults to Backlog unless explicit toggle or phrase
        #expect(!UrgencyDetector.isUrgent(toggle: false, comment: ""))
        #expect(!UrgencyDetector.isUrgent(toggle: false, comment: "Review the architecture RFC this week"))
        #expect(!UrgencyDetector.isUrgent(toggle: false, comment: "Critical bug but I can look Friday"))
    }

    @Test func cardBuilderPreservesVerbatimIntentAndSelfContainedSections() {
        let body = CaptureCardBuilder.buildBody(
            intent: "  Follow up with Alice verbatim\nLine two untouched  ",
            summary: "Thread asks for sign-off on API limits.",
            sourceLink: "https://acme.slack.com/archives/C123/p1700000000000100",
            threadSnapshot: "**Alice** (2026-12-03T10:00:00Z):\nNeed sign-off on RFC.",
            linkedDocuments: [
                LinkedDocumentExcerpt(
                    url: URL(string: "https://docs.google.com/document/d/abc/edit")!,
                    isGoogleDoc: true,
                    excerpt: "# API Limits RFC\nProposed quota is 1000 req/s."
                )
            ]
        )

        #expect(body.contains("## Intent\nFollow up with Alice verbatim\nLine two untouched"))
        #expect(body.contains("## Summary\nThread asks for sign-off on API limits."))
        #expect(body.contains("## Source\nhttps://acme.slack.com/archives/C123/p1700000000000100"))
        #expect(body.contains("## Thread Snapshot\n**Alice**"))
        #expect(body.contains("## Linked Documents"))
        #expect(body.contains("- **Google Doc**: https://docs.google.com/document/d/abc/edit"))
        #expect(body.contains("Proposed quota is 1000 req/s."))
    }

    @Test func backgroundPublishRoutesUrgentToUpNextAndDefaultToBacklogViaURLProtocol() async throws {
        defer { MockCaptureURLProtocol.setHandler(nil) }

        let lock = NSLock()
        final class RequestLog: @unchecked Sendable {
            private let lock = NSLock()
            var entries: [(method: String, path: String, json: [String: Any])] = []
            func append(method: String, path: String, json: [String: Any]) {
                lock.withLock { entries.append((method, path, json)) }
            }
            func snapshot() -> [(method: String, path: String, json: [String: Any])] {
                lock.withLock { entries }
            }
        }

        let log = RequestLog()
        _ = lock

        MockCaptureURLProtocol.setHandler { request in
            let url = request.url!
            if url.host == "slack.com" {
                if url.path.hasSuffix("/conversations.replies") {
                    let payload = #"{"ok":true,"messages":[{"ts":"1700000000.000100","user":"U1","text":"Review <https://docs.google.com/document/d/doc1/edit|Doc 1>"}]}"#
                    return (
                        HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!,
                        Data(payload.utf8)
                    )
                }
                if url.path.hasSuffix("/users.info") {
                    let payload = #"{"ok":true,"user":{"id":"U1","name":"alice","profile":{"display_name":"Alice"}}}"#
                    return (
                        HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!,
                        Data(payload.utf8)
                    )
                }
            }

            var jsonBody: [String: Any] = [:]
            if let body = request.httpBody,
                let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
            {
                jsonBody = obj
            }
            log.append(method: request.httpMethod ?? "GET", path: url.path, json: jsonBody)

            if url.path == "/api/v1/boards/personal/cards" && request.httpMethod == "POST" {
                let urgency = jsonBody["urgency"] as? Int ?? 1
                let cardID = urgency == 3 ? "task-0099" : "task-0098"
                let cardJSON = """
                {"id":"\(cardID)","board":"personal","title":"\(jsonBody["title"] as? String ?? "Title")","lane":"inbox","urgency":\(urgency),"revision":1}
                """
                return (
                    HTTPURLResponse(url: url, statusCode: 201, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!,
                    Data(cardJSON.utf8)
                )
            }

            if url.path.hasPrefix("/api/v1/boards/personal/cards/") && url.path.hasSuffix("/move") {
                let cardID = url.path.contains("task-0099") ? "task-0099" : "task-0098"
                let targetLane = jsonBody["lane"] as? String ?? "backlog"
                let urgency = cardID == "task-0099" ? 3 : 1
                let movedJSON = """
                {"id":"\(cardID)","board":"personal","title":"Landed","lane":"\(targetLane)","urgency":\(urgency),"revision":2}
                """
                return (
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!,
                    Data(movedJSON.utf8)
                )
            }

            return (
                HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!,
                Data()
            )
        }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = AmySettingsStore(
            fileURL: tempDir.appendingPathComponent("settings.json"),
            tokenStore: InMemoryTokenStore(),
            slackTokenStore: InMemoryTokenStore(initialToken: "xoxp-slack-readonly")
        )
        let settings = AmySettings(
            kabanBaseURL: "http://127.0.0.1:4180",
            orgBrainPath: tempDir.path,
            defaultHarness: .command,
            customCommandTemplate: #"printf 'TITLE: AI Shaped Title\nSUMMARY:\nAI summary body.\n'"#,
            personalBoard: "personal",
            docFetchCommand: "printf 'Doc excerpt for %s\\n' {url}",
            useAIForCapture: true
        )
        try store.save(settings)

        let transport = URLSessionHTTPTransport(protocolClasses: [MockCaptureURLProtocol.self])
        let coordinator = CaptureCoordinator(
            settingsStore: store,
            transport: transport,
            homeDirectory: tempDir.path,
            environment: [:]
        )

        // 1) Default capture (no urgent toggle/phrase) -> backlog, urgency=1
        let backlogResult = try await coordinator.capture(
            CaptureInput(
                link: "https://acme.slack.com/archives/C123/p1700000000000100",
                intent: "Review this design doc later",
                isUrgentToggle: false,
                targetBoard: "personal"
            )
        )
        #expect(!backlogResult.urgent)
        #expect(backlogResult.usedAI)
        #expect(backlogResult.fetchedThreadFromSlack)
        #expect(backlogResult.linkedDocumentCount == 1)
        #expect(backlogResult.card.lane == "backlog")
        #expect(backlogResult.card.urgency == 1)
        #expect(backlogResult.notificationBody.contains("Card landed on personal → Backlog"))

        // 2) Spoken urgency phrase with AI disabled -> up-next, urgency=3, deterministic fallback
        var noAISettings = settings
        noAISettings.useAIForCapture = false
        try store.save(noAISettings)

        let urgentResult = try await coordinator.capture(
            CaptureInput(
                link: "https://acme.slack.com/archives/C123/p1700000000000200",
                preview: "Service degraded",
                intent: "Needs attention now before noon",
                isUrgentToggle: false,
                targetBoard: "personal"
            )
        )
        #expect(urgentResult.urgent)
        #expect(!urgentResult.usedAI)
        #expect(urgentResult.card.lane == "up-next")
        #expect(urgentResult.card.urgency == 3)
        #expect(urgentResult.notificationBody.contains("Card landed on personal → Up Next"))

        let recorded = log.snapshot()
        #expect(recorded.count == 4)

        // Verify POST #1 (backlog)
        #expect(recorded[0].method == "POST")
        #expect(recorded[0].path == "/api/v1/boards/personal/cards")
        #expect(recorded[0].json["title"] as? String == "AI Shaped Title")
        #expect(recorded[0].json["urgency"] as? Int == 1)
        #expect(recorded[0].json["source"] as? String == "https://acme.slack.com/archives/C123/p1700000000000100")
        #expect(recorded[0].json["external_ref"] as? String == "slack-capture:C123:1700000000.000100")
        let body1 = recorded[0].json["body"] as? String ?? ""
        #expect(body1.contains("## Intent\nReview this design doc later"))
        #expect(body1.contains("## Summary\nAI summary body."))
        #expect(body1.contains("Doc excerpt for https://docs.google.com/document/d/doc1/edit"))

        // Verify MOVE #1 (backlog)
        #expect(recorded[1].path == "/api/v1/boards/personal/cards/task-0098/move")
        #expect(recorded[1].json["lane"] as? String == "backlog")

        // Verify POST #2 (up-next, urgency=3)
        #expect(recorded[2].json["urgency"] as? Int == 3)
        #expect(recorded[2].json["external_ref"] as? String == "slack-capture:C123:1700000000.000200")

        // Verify MOVE #2 (up-next)
        #expect(recorded[3].path == "/api/v1/boards/personal/cards/task-0099/move")
        #expect(recorded[3].json["lane"] as? String == "up-next")
    }

    @Test func captureUsesCustomAmyCaptureSkillAndRespectsOptionalKabanToken() async throws {
        defer { MockCaptureURLProtocol.setHandler(nil) }

        final class CapturedBodies: @unchecked Sendable {
            private let lock = NSLock()
            var bodies: [String] = []
            func append(_ value: String) { lock.withLock { bodies.append(value) } }
            func snapshot() -> [String] { lock.withLock { bodies } }
        }
        let captured = CapturedBodies()

        MockCaptureURLProtocol.setHandler { request in
            let url = request.url!
            if url.path == "/api/v1/boards/personal/cards" && request.httpMethod == "POST" {
                if let body = request.httpBody,
                    let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                    let cardBody = obj["body"] as? String
                {
                    captured.append(cardBody)
                }
                let cardJSON = #"{"id":"task-0101","board":"personal","title":"Custom Skill Title","lane":"inbox","urgency":1,"revision":1}"#
                return (
                    HTTPURLResponse(url: url, statusCode: 201, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!,
                    Data(cardJSON.utf8)
                )
            }
            if url.path == "/api/v1/boards/personal/cards/task-0101/move" {
                let movedJSON = #"{"id":"task-0101","board":"personal","title":"Custom Skill Title","lane":"backlog","urgency":1,"revision":2}"#
                return (
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!,
                    Data(movedJSON.utf8)
                )
            }
            return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let skillDir = tempDir.appendingPathComponent("skills/amy-capture", isDirectory: true)
        try FileManager.default.createDirectory(at: skillDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        try """
        ---
        name: amy-capture
        ---
        Custom amy-capture system instruction.
        """.write(to: skillDir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)

        let store = AmySettingsStore(
            fileURL: tempDir.appendingPathComponent("settings.json"),
            tokenStore: InMemoryTokenStore(),
            slackTokenStore: InMemoryTokenStore(initialToken: "xoxp-slack-secret-token")
        )
        let settings = AmySettings(
            kabanBaseURL: "http://127.0.0.1:4180",
            orgBrainPath: tempDir.path,
            skillsPath: tempDir.appendingPathComponent("skills").path,
            defaultHarness: .command,
            customCommandTemplate: #"printf 'TITLE: Custom Skill Title\nSUMMARY:\nsys=%s|ktok=%s|noconf=%s|stok=%s\n' "$AMY_SYSTEM_PROMPT" "${KABAN_TOKEN:-NONE}" "${KABAN_NO_CONFIG:-NONE}" "${SLACK_TOKEN:-NONE}""#,
            personalBoard: "personal",
            docFetchCommand: #"printf 'doc=%s|ktok=%s|noconf=%s|stok=%s\n' {url} "${KABAN_TOKEN:-NONE}" "${KABAN_NO_CONFIG:-NONE}" "${SLACK_TOKEN:-NONE}""#,
            useAIForCapture: true
        )
        try store.save(settings)

        let transport = URLSessionHTTPTransport(protocolClasses: [MockCaptureURLProtocol.self])
        let coordinator = CaptureCoordinator(
            settingsStore: store,
            transport: transport,
            homeDirectory: tempDir.path,
            environment: [:]
        )

        // 1) Identity off: KABAN_TOKEN omitted, KABAN_NO_CONFIG=1 set, Slack token never leaked.
        let unauthedResult = try await coordinator.capture(
            CaptureInput(
                preview: "See https://docs.google.com/document/d/doc9/edit for details",
                intent: "Verify skill and identity-off isolation",
                isUrgentToggle: false,
                targetBoard: "personal"
            )
        )
        #expect(unauthedResult.usedAI)

        // 2) Optional Kaban token configured: single token injected as KABAN_TOKEN alongside KABAN_NO_CONFIG=1.
        try store.saveToken("kaban-optional-token")
        let authedResult = try await coordinator.capture(
            CaptureInput(
                preview: "See https://docs.google.com/document/d/doc9/edit for details",
                intent: "Verify optional token pass-through",
                isUrgentToggle: false,
                targetBoard: "personal"
            )
        )
        #expect(authedResult.usedAI)

        let bodies = captured.snapshot()
        #expect(bodies.count == 2)
        #expect(bodies[0].contains("sys=Custom amy-capture system instruction."))
        #expect(bodies[0].contains("ktok=NONE|noconf=1|stok=NONE"))
        #expect(bodies[0].contains("doc=https://docs.google.com/document/d/doc9/edit|ktok=NONE|noconf=1|stok=NONE"))
        #expect(!bodies[0].contains("xoxp-slack-secret-token"))

        #expect(bodies[1].contains("ktok=kaban-optional-token|noconf=1|stok=NONE"))
        #expect(bodies[1].contains("doc=https://docs.google.com/document/d/doc9/edit|ktok=NONE|noconf=1|stok=NONE"))
        #expect(!bodies[1].contains("xoxp-slack-secret-token"))
    }

    @Test func promoteParkedCardUpdatesAndMovesCardWithFallbackOnHarnessFailure() async throws {
        defer { MockCaptureURLProtocol.setHandler(nil) }

        final class RequestLog: @unchecked Sendable {
            private let lock = NSLock()
            var entries: [(method: String, path: String, json: [String: Any])] = []
            func append(method: String, path: String, json: [String: Any]) {
                lock.withLock { entries.append((method, path, json)) }
            }
            func snapshot() -> [(method: String, path: String, json: [String: Any])] {
                lock.withLock { entries }
            }
        }

        let log = RequestLog()

        MockCaptureURLProtocol.setHandler { request in
            let url = request.url!
            var jsonBody: [String: Any] = [:]
            if let body = request.httpBody,
                let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
            {
                jsonBody = obj
            }
            log.append(method: request.httpMethod ?? "GET", path: url.path, json: jsonBody)

            if url.path == "/api/v1/boards/personal/cards/task-0010" && request.httpMethod == "PATCH" {
                let updatedJSON = """
                {"id":"task-0010","board":"personal","title":"\(jsonBody["title"] as? String ?? "T")","lane":"inbox","urgency":3,"revision":2,"body":"ok"}
                """
                return (
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!,
                    Data(updatedJSON.utf8)
                )
            }

            if url.path == "/api/v1/boards/personal/cards/task-0010/move" && request.httpMethod == "POST" {
                let movedJSON = """
                {"id":"task-0010","board":"personal","title":"T","lane":"up-next","urgency":3,"revision":3}
                """
                return (
                    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!,
                    Data(movedJSON.utf8)
                )
            }

            return (
                HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!,
                Data()
            )
        }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = AmySettingsStore(
            fileURL: tempDir.appendingPathComponent("settings.json"),
            tokenStore: InMemoryTokenStore(),
            slackTokenStore: InMemoryTokenStore()
        )
        // Failing harness verifies deterministic fallback still lands the card reliably!
        let settings = AmySettings(
            kabanBaseURL: "http://127.0.0.1:4180",
            orgBrainPath: tempDir.path,
            defaultHarness: .command,
            customCommandTemplate: "exit 1",
            personalBoard: "personal",
            useAIForCapture: true
        )
        try store.save(settings)

        let transport = URLSessionHTTPTransport(protocolClasses: [MockCaptureURLProtocol.self])
        let coordinator = CaptureCoordinator(
            settingsStore: store,
            transport: transport,
            homeDirectory: tempDir.path,
            environment: [:]
        )

        let parkedCard = CardSummary(
            id: "task-0010",
            board: "personal",
            title: "Parked Slack message",
            lane: "inbox",
            body: "**Alice**: Need help with deployment ASAP",
            source: "https://acme.slack.com/archives/C123/p1700000000000300",
            revision: 1
        )

        let result = try await coordinator.promoteParkedCard(
            parkedCard,
            intent: "Handle deployment check",
            isUrgentToggle: true
        )

        #expect(result.urgent)
        #expect(!result.usedAI)
        #expect(result.card.lane == "up-next")
        #expect(result.card.urgency == 3)

        let entries = log.snapshot()
        #expect(entries.count == 2)
        #expect(entries[0].method == "PATCH")
        #expect(entries[0].path == "/api/v1/boards/personal/cards/task-0010")
        #expect(entries[0].json["revision"] as? Int == 1)
        #expect(entries[0].json["urgency"] as? Int == 3)
        let patchedBody = entries[0].json["body"] as? String ?? ""
        #expect(patchedBody.contains("## Intent\nHandle deployment check"))
        #expect(patchedBody.contains("**Alice**: Need help with deployment ASAP"))
        #expect(entries[1].method == "POST")
        #expect(entries[1].path == "/api/v1/boards/personal/cards/task-0010/move")
        #expect(entries[1].json["lane"] as? String == "up-next")
    }
}
