import Foundation
import Testing

@testable import AmyCore

@Suite struct SessionStoreTests {
    @Test func createPersistListUpdateDeleteAndExportMarkdown() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = SessionStore(directoryURL: tempDir.appendingPathComponent("sessions", isDirectory: true))
        let t1 = Date(timeIntervalSince1970: 1_796_000_000)
        let t2 = Date(timeIntervalSince1970: 1_796_000_600)

        let s1 = try store.createSession(ritualKind: .morning, title: "Morning Check", now: t1)
        let s2 = try store.createSession(ritualKind: .qa, title: "Quick Question", now: t2)

        let msg1 = ChatMessage(role: .user, content: "What should I focus on?", createdAt: t1)
        let msg2 = ChatMessage(role: .assistant, content: "Top 1: Ship Amy.", createdAt: t1, harness: .claude, usedExternalQA: true)
        _ = try store.appendMessage(msg1, to: s1.id, now: t1.addingTimeInterval(30))
        _ = try store.appendMessage(msg2, to: s1.id, now: t1.addingTimeInterval(60))
        let updatedS1 = try store.recordPromotedCard("projects/task-0011", in: s1.id, now: t2.addingTimeInterval(100))

        // Sorted by updatedAt descending (updatedS1 should now be first)
        let listed = store.loadAll()
        #expect(listed.map(\.id) == [s1.id, s2.id])
        #expect(listed[0].promotedCardRefs == ["projects/task-0011"])

        let markdown = store.exportMarkdown(session: updatedS1)
        #expect(markdown.contains("# Morning Check"))
        #expect(markdown.contains("`projects/task-0011`"))
        #expect(markdown.contains("### You ·"))
        #expect(markdown.contains("### Amy ·"))
        #expect(markdown.contains("claude · External Q&A"))
        #expect(markdown.contains("Top 1: Ship Amy."))

        try store.delete(id: s2.id)
        #expect(store.load(id: s2.id) == nil)
        #expect(store.loadAll().map(\.id) == [s1.id])
    }

    @Test func saveToDailyNoteCreatesAndAppendsCleanly() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = SessionStore(directoryURL: tempDir.appendingPathComponent("sessions", isDirectory: true))
        let orgBrain = tempDir.appendingPathComponent("org-brain", isDirectory: true)

        var comps = DateComponents()
        comps.year = 2026
        comps.month = 12
        comps.day = 1
        comps.hour = 9
        comps.minute = 15
        comps.timeZone = TimeZone(secondsFromGMT: 0)
        let date = Calendar(identifier: .gregorian).date(from: comps)!

        let firstURL = try store.saveToDailyNote(
            text: "- Finish API review",
            date: date,
            orgBrainPath: orgBrain.path,
            sectionHeading: "Morning Plan",
            timeZone: TimeZone(secondsFromGMT: 0)!
        )
        #expect(firstURL.lastPathComponent == "2026-12-01.md")

        let secondURL = try store.saveToDailyNote(
            text: "Parked low-priority backlog cleanup.",
            date: date.addingTimeInterval(3600),
            orgBrainPath: orgBrain.path,
            timeZone: TimeZone(secondsFromGMT: 0)!
        )
        #expect(firstURL == secondURL)

        let contents = try String(contentsOf: firstURL, encoding: .utf8)
        #expect(contents.contains("# 2026-12-01"))
        #expect(contents.contains("## Morning Plan"))
        #expect(contents.contains("- Finish API review"))
        #expect(contents.contains("### Amy Note (10:15)"))
        #expect(contents.contains("Parked low-priority backlog cleanup."))
    }
}
