import Foundation
import Testing

@testable import AmyCore

@Suite struct AmyURLRouterTests {
    @Test func parsesCaptureURLWithAndWithoutOptionalParams() throws {
        let fullURL = try #require(
            URL(
                string:
                    "amy://capture?link=https%3A%2F%2Fteam.slack.com%2Farchives%2FC0123%2Fp1700000000000100&preview=Hey%20team%20check%20RFC&channel=C0123&ts=1700000000.000100&intent=Review%20this"
            )
        )
        #expect(
            AmyURLRouter.parse(fullURL)
                == .capture(
                    CapturePrefill(
                        link: "https://team.slack.com/archives/C0123/p1700000000000100",
                        preview: "Hey team check RFC",
                        channel: "C0123",
                        ts: "1700000000.000100",
                        intent: "Review this"
                    )
                )
        )

        let minimalCaptureURL = try #require(URL(string: "amy://capture?link=https%3A%2F%2Fteam.slack.com%2Farchives%2FC1%2Fp1700000000000100"))
        #expect(
            AmyURLRouter.parse(minimalCaptureURL)
                == .capture(
                    CapturePrefill(
                        link: "https://team.slack.com/archives/C1/p1700000000000100"
                    )
                )
        )

        let emptyCaptureURL = try #require(URL(string: "AMY://capture?intent=%20%20"))
        #expect(AmyURLRouter.parse(emptyCaptureURL) == .capture(CapturePrefill()))
    }

    @Test func parsesParkedAndNotifyURLs() throws {
        let parkedURL = try #require(URL(string: "amy://parked"))
        #expect(AmyURLRouter.parse(parkedURL) == .parkedWalkthrough)

        let parkedSlashURL = try #require(URL(string: "amy://parked/"))
        #expect(AmyURLRouter.parse(parkedSlashURL) == .parkedWalkthrough)

        let notifyURL = try #require(
            URL(string: "amy://notify?title=VIP%20Slack%20DM&body=Can%20you%20review%20today%3F&link=https%3A%2F%2Fteam.slack.com%2Farchives%2FD123%2Fp1700000000000200")
        )
        #expect(
            AmyURLRouter.parse(notifyURL)
                == .notify(
                    AmyNotificationPayload(
                        title: "VIP Slack DM",
                        body: "Can you review today?",
                        link: "https://team.slack.com/archives/D123/p1700000000000200"
                    )
                )
        )

        let notifyNoLink = try #require(URL(string: "amy://notify?title=Ping"))
        #expect(
            AmyURLRouter.parse(notifyNoLink)
                == .notify(AmyNotificationPayload(title: "Ping", body: "", link: nil))
        )
    }

    @Test func rejectsInvalidAndUnknownURLs() throws {
        let invalidStrings = [
            "https://team.slack.com/archives/C123/p1700000000000100",
            "kaban://capture?link=foo",
            "amy://",
            "amy://unknown",
            "amy://capture/extra/path",
            "amy://parked/sub",
            "amy://notify",
            "amy://notify?title=%20%20&body=missingTitle",
            "amy://notify?link=https://example.com",
        ]

        for raw in invalidStrings {
            let url = try #require(URL(string: raw))
            #expect(AmyURLRouter.parse(url) == nil, "Expected nil for \(raw)")
        }
    }
}
