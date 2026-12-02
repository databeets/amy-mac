import Foundation
import Testing

@testable import AmyCore

@Suite struct DraftExtractorTests {
    @Test func extractsSuggestedCardsWithBoardAndDates() {
        let response = """
        Here is your plan for today:

        ### Proposed Card: Finalize telemetry schema (board: projects, start: 2026-12-02, due: 2026-12-05)
        Align OpenTelemetry attributes with the platform working group.

        - [ ] [reviews] Review storage migration RFC — due 2026-12-04
        """

        let cards = DraftExtractor.extractCardSuggestions(from: response, defaultBoard: "amy")
        #expect(cards.count == 2)

        #expect(cards[0].title == "Finalize telemetry schema")
        #expect(cards[0].board == "projects")
        #expect(cards[0].startDate == "2026-12-02")
        #expect(cards[0].dueDate == "2026-12-05")
        #expect(cards[0].body.contains("OpenTelemetry"))

        #expect(cards[1].title == "Review storage migration RFC")
        #expect(cards[1].board == "reviews")
        #expect(cards[1].dueDate == "2026-12-04")
    }

    @Test func primaryCardSuggestionFallsBackCleanlyOnPlainProse() {
        let prose = """
        ## Check build pipeline stability

        The nightly runner stalled twice due to an expired cache key (due_date: 2026-12-06).
        """
        let suggestion = DraftExtractor.primaryCardSuggestion(from: prose, defaultBoard: "incidents")
        #expect(suggestion.title == "Check build pipeline stability")
        #expect(suggestion.board == "incidents")
        #expect(suggestion.dueDate == "2026-12-06")
        #expect(suggestion.body.contains("nightly runner"))
    }

    @Test func extractsDraftRepliesAlwaysTaggedDraftOnly() {
        let response = """
        ### Draft Reply (Slack)
        > DRAFT — DO NOT AUTO-SEND
        > To: @infra-oncall
        > Hey team, we're holding the rollout until tomorrow morning's verification completes.

        ### Stakeholder Status Update
        > **DRAFT — DO NOT AUTO-SEND**
        >
        > Channel: Email
        > Subject: Weekly Milestone Check-in
        > Status is Yellow while we await final benchmark numbers.
        """

        let drafts = DraftExtractor.extractDraftReplies(from: response)
        #expect(drafts.count == 2)

        #expect(drafts[0].isDraftOnly)
        #expect(drafts[0].safetyTag == DraftReply.draftOnlyBanner)
        #expect(drafts[0].channel == "slack")
        #expect(drafts[0].recipient == "@infra-oncall")
        #expect(drafts[0].body.contains("holding the rollout"))

        #expect(drafts[1].isDraftOnly)
        #expect(drafts[1].channel == "email")
        #expect(drafts[1].subject == "Weekly Milestone Check-in")
        #expect(drafts[1].body.contains("Status is Yellow"))
    }
}
