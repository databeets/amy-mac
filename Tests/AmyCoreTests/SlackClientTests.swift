import Foundation
import Testing

@testable import AmyCore

private final class SlackMockTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _requestedPaths: [String] = []
    private let handler: @Sendable (URLRequest) async throws -> (HTTPResponseHead, Data)

    init(handler: @escaping @Sendable (URLRequest) async throws -> (HTTPResponseHead, Data)) {
        self.handler = handler
    }

    var requestedPaths: [String] {
        lock.withLock { _requestedPaths }
    }

    func data(for request: URLRequest) async throws -> (HTTPResponseHead, Data) {
        if let url = request.url {
            lock.withLock {
                _requestedPaths.append("\(url.path)?\(url.query ?? "")")
            }
        }
        return try await handler(request)
    }

    func stream(for request: URLRequest) async throws -> (HTTPResponseHead, HTTPByteChunkStream) {
        let (stream, cont) = HTTPByteChunkStream.makeStream()
        cont.finish()
        return (HTTPResponseHead(statusCode: 200), stream)
    }
}

@Suite struct SlackClientTests {
    @Test func permalinkParsingWithAndWithoutThreadTS() {
        let plain = SlackPermalink.parse("https://acme.slack.com/archives/C0123ABC/p1700000123456789")
        #expect(plain != nil)
        #expect(plain?.workspace == "acme")
        #expect(plain?.channelID == "C0123ABC")
        #expect(plain?.messageTS == "1700000123.456789")
        #expect(plain?.threadTS == nil)
        #expect(plain?.effectiveThreadTS == "1700000123.456789")
        #expect(plain?.externalRef == "slack-capture:C0123ABC:1700000123.456789")

        let reply = SlackPermalink.parse(
            "https://acme.slack.com/archives/C0123ABC/p1700000999111222?thread_ts=1700000123.456789&cid=C0123ABC"
        )
        #expect(reply?.messageTS == "1700000999.111222")
        #expect(reply?.threadTS == "1700000123.456789")
        #expect(reply?.effectiveThreadTS == "1700000123.456789")

        #expect(SlackPermalink.parse("http://acme.slack.com/archives/C0123ABC/p1700000123456789") == nil)
        #expect(SlackPermalink.parse("https://example.com/archives/C0123ABC/p1700000123456789") == nil)
        #expect(SlackPermalink.parse("https://acme.slack.com/archives/C0123ABC/p12345") == nil)
        #expect(SlackPermalink.parse("https://slack.com/archives/C0123ABC/p1700000123456789") == nil)
    }

    @Test func linkedURLAndGoogleDocsExtraction() {
        let sample = """
        Hey <@U111> please check <https://docs.google.com/document/d/doc-123/edit|Q4 RFC>
        and the sheet https://docs.google.com/spreadsheets/d/sheet-456/edit#gid=0.
        Also see https://github.com/databeets/kaban/pull/12 and <https://docs.google.com/document/d/doc-123/edit|duplicate>.
        """

        let links = SlackClient.extractLinks(from: sample)
        #expect(links.count == 3)
        #expect(links.map(\.absoluteString) == [
            "https://docs.google.com/document/d/doc-123/edit",
            "https://docs.google.com/spreadsheets/d/sheet-456/edit#gid=0",
            "https://github.com/databeets/kaban/pull/12",
        ])

        let gdocs = SlackClient.extractGoogleDocsLinks(from: sample)
        #expect(gdocs.count == 2)
        #expect(gdocs.allSatisfy { SlackClient.isGoogleDocsURL($0) })
    }

    @Test func fetchesRepliesResolvesUsersAndRendersSnapshot() async throws {
        let repliesJSON = #"""
        {
          "ok": true,
          "messages": [
            {
              "ts": "1700000123.000100",
              "user": "U100",
              "text": "Please review <https://docs.google.com/document/d/abc/edit|API RFC> with <@U200>."
            },
            {
              "ts": "1700000200.000200",
              "user": "U200",
              "text": "Will inspect https://status.example.com/incidents/9 &amp; follow up."
            }
          ]
        }
        """#
        let user100JSON = #"{"ok":true,"user":{"id":"U100","name":"alice","profile":{"display_name":"Alice Chen"}}}"#
        let user200JSON = #"{"ok":true,"user":{"id":"U200","name":"bob","real_name":"Bob Rivera"}}"#

        let transport = SlackMockTransport { request in
            let path = request.url?.path ?? ""
            let query = request.url?.query ?? ""
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer xoxp-readonly")
            #expect(request.httpMethod == "GET")
            if path.hasSuffix("/conversations.replies") {
                return (HTTPResponseHead(statusCode: 200, contentType: "application/json"), Data(repliesJSON.utf8))
            }
            if path.hasSuffix("/users.info") && query.contains("user=U100") {
                return (HTTPResponseHead(statusCode: 200, contentType: "application/json"), Data(user100JSON.utf8))
            }
            if path.hasSuffix("/users.info") && query.contains("user=U200") {
                return (HTTPResponseHead(statusCode: 200, contentType: "application/json"), Data(user200JSON.utf8))
            }
            return (HTTPResponseHead(statusCode: 404), Data())
        }

        let client = SlackClient(token: "xoxp-readonly", transport: transport)
        let permalink = try #require(
            SlackPermalink.parse("https://acme.slack.com/archives/C999/p1700000200000200?thread_ts=1700000123.000100")
        )
        let snapshot = try await client.fetchThread(permalink: permalink)

        #expect(snapshot.fetchedFromAPI)
        #expect(snapshot.messages.count == 2)
        #expect(snapshot.messages[0].senderName == "Alice Chen")
        #expect(snapshot.messages[0].text == "Please review [API RFC](https://docs.google.com/document/d/abc/edit) with @Bob Rivera.")
        #expect(snapshot.messages[1].senderName == "Bob Rivera")
        #expect(snapshot.messages[1].text.contains("& follow up."))
        #expect(snapshot.googleDocsLinks.map(\.absoluteString) == ["https://docs.google.com/document/d/abc/edit"])
        #expect(snapshot.markdown.contains("**Alice Chen**"))
        #expect(snapshot.markdown.contains("**Bob Rivera**"))
        #expect(snapshot.markdown.contains("Google Docs:"))
        #expect(transport.requestedPaths.contains { $0.contains("conversations.replies") && $0.contains("ts=1700000123.000100") })
    }

    @Test func fallsBackToHistoryAndGracefullyHandlesMissingToken() async {
        let historyJSON = #"""
        {
          "ok": true,
          "messages": [
            {
              "ts": "1700000123.000100",
              "username": "Deploy Bot",
              "text": "Prod canary completed"
            }
          ]
        }
        """#

        let fallbackTransport = SlackMockTransport { request in
            if request.url?.path.hasSuffix("/conversations.replies") == true {
                return (
                    HTTPResponseHead(statusCode: 200, contentType: "application/json"),
                    Data(#"{"ok":false,"error":"thread_not_found"}"#.utf8)
                )
            }
            return (HTTPResponseHead(statusCode: 200, contentType: "application/json"), Data(historyJSON.utf8))
        }

        let client = SlackClient(token: "xoxb-test", transport: fallbackTransport)
        let snapshot = await client.fetchThreadSnapshot(
            link: "https://acme.slack.com/archives/C123/p1700000123000100",
            preview: "Fallback preview"
        )
        #expect(snapshot.fetchedFromAPI)
        #expect(snapshot.messages.count == 1)
        #expect(snapshot.messages[0].senderName == "Deploy Bot")
        #expect(snapshot.markdown.contains("Prod canary completed"))

        // Without token, capture never blocks and returns preview + extracted links cleanly.
        let noTokenClient = SlackClient(token: nil, transport: fallbackTransport)
        let noTokenSnapshot = await noTokenClient.fetchThreadSnapshot(
            link: "https://acme.slack.com/archives/C123/p1700000123000100",
            preview: "Check https://docs.google.com/document/d/xyz/edit"
        )
        #expect(!noTokenSnapshot.fetchedFromAPI)
        #expect(noTokenSnapshot.markdown == "Check https://docs.google.com/document/d/xyz/edit")
        #expect(noTokenSnapshot.googleDocsLinks.map(\.absoluteString) == ["https://docs.google.com/document/d/xyz/edit"])
    }
}
