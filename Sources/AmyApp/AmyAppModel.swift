import AmyCore
import AppKit
import Foundation
import Observation

struct ConnectionCheckResult: Equatable {
    let ok: Bool
    let message: String
}

@MainActor
@Observable
final class AmyAppModel {
    static let shared = AmyAppModel()
    static let fallbackBoardKeys = ["amy", "projects", "reviews", "writing", "incidents", "factory"]

    let settingsStore: AmySettingsStore
    let sessionStore: SessionStore
    let harnessRunner: HarnessRunner

    var settings: AmySettings
    var hasSavedToken: Bool
    var hasSavedAgentToken: Bool
    var sessions: [AmySession] = []
    var selectedSessionID: UUID?

    var overview: OverviewSnapshot?
    var boards: [BoardSummary] = []
    var isConnected: Bool = false
    var lastConnectionError: String?
    var lastUpdatedAt: Date?

    var selectedHarness: HarnessKind
    var useExternalQA: Bool = false

    var streamingSessionID: UUID?
    var streamingMessageID: UUID?
    var statusBanner: String?
    var errorBanner: String?

    var promoteSheetDraft: SuggestedCardDraft?
    var promoteSheetSessionID: UUID?

    private var monitorTask: Task<Void, Never>?
    private var sseTask: Task<Void, Never>?
    private var activeRunTask: Task<Void, Never>?
    private var refreshInFlight = false

    init(
        settingsStore: AmySettingsStore = AmySettingsStore(),
        sessionStore: SessionStore = SessionStore(),
        harnessRunner: HarnessRunner = HarnessRunner()
    ) {
        self.settingsStore = settingsStore
        self.sessionStore = sessionStore
        self.harnessRunner = harnessRunner

        let loadedSettings = settingsStore.load()
        self.settings = loadedSettings
        self.selectedHarness = loadedSettings.defaultHarness
        self.hasSavedToken = settingsStore.resolveToken() != nil
        self.hasSavedAgentToken = settingsStore.resolveAgentToken() != nil
        self.sessions = sessionStore.loadAll()
        self.selectedSessionID = self.sessions.first?.id
    }

    var selectedSession: AmySession? {
        guard let selectedSessionID else { return nil }
        return sessions.first { $0.id == selectedSessionID }
    }

    var availableBoards: [String] {
        let fetched = boards.map(\.key)
        var seen = Set<String>()
        var merged: [String] = []
        for key in [settings.defaultCaptureBoard] + fetched + Self.fallbackBoardKeys where !key.isEmpty {
            if seen.insert(key).inserted {
                merged.append(key)
            }
        }
        return merged
    }

    var needsInputCount: Int {
        overview?.needsInputCount ?? 0
    }

    var readyGatesCount: Int {
        overview?.waitingGatesCount ?? 0
    }

    var stuckCount: Int {
        overview?.stalledRunsCount ?? 0
    }

    var overdueCount: Int {
        overview?.overdueCount() ?? 0
    }

    var isStreaming: Bool {
        streamingSessionID != nil
    }

    func makeKabanClient(
        baseURLOverride: String? = nil,
        tokenOverride: String? = nil,
        actorOverride: String? = nil
    ) -> KabanClient {
        let url = baseURLOverride ?? settings.normalizedKabanBaseURL
        let token = tokenOverride ?? settingsStore.resolveToken()
        let actor = actorOverride ?? settings.defaultActor
        return KabanClient(baseURL: url, token: token, defaultActor: actor)
    }

    // MARK: - Live Overview Polling & SSE

    func startMonitoring() {
        guard monitorTask == nil else { return }

        monitorTask = Task { [weak self] in
            guard let self else { return }
            await self.refreshKabanState()
            while !Task.isCancelled {
                let interval = UInt64(max(5, self.settings.pollIntervalSeconds)) * 1_000_000_000
                try? await Task.sleep(nanoseconds: interval)
                guard !Task.isCancelled else { break }
                await self.refreshKabanState()
            }
        }

        sseTask = Task { [weak self] in
            guard let self else { return }
            var lastEventID: String?
            while !Task.isCancelled {
                do {
                    let client = self.makeKabanClient()
                    for try await event in client.eventStream(lastEventID: lastEventID) {
                        if Task.isCancelled { break }
                        if let id = event.id, !id.isEmpty {
                            lastEventID = id
                        }
                        if event.shouldTriggerOverviewRefresh {
                            await self.refreshKabanState()
                        }
                    }
                } catch {
                    if Task.isCancelled { break }
                }
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    func stopMonitoring() {
        monitorTask?.cancel()
        monitorTask = nil
        sseTask?.cancel()
        sseTask = nil
    }

    func refreshKabanState() async {
        guard !refreshInFlight else { return }
        refreshInFlight = true
        defer { refreshInFlight = false }

        let client = makeKabanClient()
        do {
            async let overviewTask = client.fetchOverview(limit: 500)
            async let boardsTask = client.fetchBoards()
            let (snapshot, fetchedBoards) = try await (overviewTask, boardsTask)
            self.overview = snapshot
            self.boards = fetchedBoards
            self.isConnected = true
            self.lastConnectionError = nil
            self.lastUpdatedAt = Date()
        } catch {
            self.isConnected = false
            self.lastConnectionError = error.localizedDescription
        }
    }

    func testConnection(
        baseURL: String,
        token: String?,
        actor: String
    ) async -> ConnectionCheckResult {
        let resolvedToken = (token?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? token
            : settingsStore.resolveToken()
        let client = makeKabanClient(
            baseURLOverride: baseURL,
            tokenOverride: resolvedToken,
            actorOverride: actor
        )
        do {
            let snapshot = try await client.fetchOverview(limit: 50)
            let fetchedBoards = try await client.fetchBoards()
            return ConnectionCheckResult(
                ok: true,
                message: "Connected · \(fetchedBoards.count) boards · \(snapshot.waitingOnMeCount) waiting"
            )
        } catch {
            return ConnectionCheckResult(ok: false, message: error.localizedDescription)
        }
    }

    // MARK: - Settings

    func saveSettings(_ updated: AmySettings, newToken: String?, newAgentToken: String? = nil) {
        do {
            var sanitized = updated
            sanitized.pollIntervalSeconds = AmySettings.clampedPollInterval(updated.pollIntervalSeconds)
            try settingsStore.save(sanitized)
            if let newToken {
                try settingsStore.saveToken(newToken)
            }
            if let newAgentToken {
                try settingsStore.saveAgentToken(newAgentToken)
            }
            self.settings = sanitized
            self.selectedHarness = sanitized.defaultHarness
            if !sanitized.isExternalQAConfigured {
                self.useExternalQA = false
            }
            self.hasSavedToken = settingsStore.resolveToken() != nil
            self.hasSavedAgentToken = settingsStore.resolveAgentToken() != nil
            self.errorBanner = nil
            self.showBanner("Settings saved.")

            stopMonitoring()
            startMonitoring()
        } catch {
            self.errorBanner = error.localizedDescription
        }
    }

    func clearStoredToken() {
        do {
            try settingsStore.saveToken(nil)
            self.hasSavedToken = settingsStore.resolveToken() != nil
            self.showBanner("Keychain token removed.")
        } catch {
            self.errorBanner = error.localizedDescription
        }
    }

    func clearStoredAgentToken() {
        do {
            try settingsStore.saveAgentToken(nil)
            self.hasSavedAgentToken = settingsStore.resolveAgentToken() != nil
            self.showBanner("Agent Keychain token removed.")
        } catch {
            self.errorBanner = error.localizedDescription
        }
    }

    // MARK: - Sessions & Rituals

    @discardableResult
    func createNewScratchSession() -> AmySession? {
        do {
            let session = try sessionStore.createSession(
                ritualKind: .qa,
                title: "Q&A · \(Self.shortTimeStamp())"
            )
            reloadSessions()
            selectedSessionID = session.id
            return session
        } catch {
            errorBanner = error.localizedDescription
            return nil
        }
    }

    func startRitual(
        _ kind: RitualKind,
        initialInput: String? = nil,
        harnessOverride: HarnessKind? = nil,
        useExternalQAOverride: Bool? = nil
    ) {
        stopStreaming()

        let resolved = RitualCatalog.resolve(
            kind,
            settings: settings,
            overview: overview,
            focusInput: initialInput
        )
        let title: String
        if let input = initialInput?.trimmingCharacters(in: .whitespacesAndNewlines),
            !input.isEmpty,
            kind == .qa
        {
            let compact = input.replacingOccurrences(of: "\n", with: " ")
            title = String(compact.prefix(48))
        } else {
            title = "\(kind.title) · \(Self.shortTimeStamp())"
        }

        let userText: String
        if let input = initialInput?.trimmingCharacters(in: .whitespacesAndNewlines), !input.isEmpty {
            userText = input
        } else {
            userText = "Run \(kind.title) (\(kind.skillName))"
        }

        let chosenHarness = harnessOverride ?? selectedHarness
        let shouldUseExternalQA = (useExternalQAOverride ?? useExternalQA) && settings.isExternalQAConfigured

        do {
            let userMessage = ChatMessage(role: .user, content: userText)
            let assistantPlaceholder = ChatMessage(
                role: .assistant,
                content: "",
                harness: chosenHarness,
                usedExternalQA: shouldUseExternalQA
            )
            let session = try sessionStore.createSession(
                ritualKind: kind,
                title: title,
                messages: [userMessage, assistantPlaceholder]
            )
            reloadSessions()
            selectedSessionID = session.id

            executeHarnessTurn(
                sessionID: session.id,
                assistantMessageID: assistantPlaceholder.id,
                prompt: resolved.initialPrompt,
                systemPrompt: resolved.systemPrompt,
                harness: chosenHarness,
                useExternalQA: shouldUseExternalQA
            )
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    func sendTurn(_ rawText: String, in sessionID: UUID) {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isStreaming else { return }
        guard let existing = sessions.first(where: { $0.id == sessionID }) else { return }

        let resolved = RitualCatalog.resolve(
            existing.ritualKind,
            settings: settings,
            overview: overview,
            focusInput: trimmed
        )
        let contextualPrompt = buildFollowUpPrompt(
            session: existing,
            latestUserInput: trimmed,
            basePrompt: resolved.initialPrompt
        )

        let chosenHarness = selectedHarness
        let shouldUseExternalQA = useExternalQA && settings.isExternalQAConfigured

        do {
            let userMessage = ChatMessage(role: .user, content: trimmed)
            _ = try sessionStore.appendMessage(userMessage, to: sessionID)
            let assistantPlaceholder = ChatMessage(
                role: .assistant,
                content: "",
                harness: chosenHarness,
                usedExternalQA: shouldUseExternalQA
            )
            _ = try sessionStore.appendMessage(assistantPlaceholder, to: sessionID)
            reloadSessions()

            executeHarnessTurn(
                sessionID: sessionID,
                assistantMessageID: assistantPlaceholder.id,
                prompt: contextualPrompt,
                systemPrompt: resolved.systemPrompt,
                harness: chosenHarness,
                useExternalQA: shouldUseExternalQA
            )
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    func stopStreaming() {
        activeRunTask?.cancel()
        activeRunTask = nil
        streamingSessionID = nil
        streamingMessageID = nil
    }

    func deleteSession(_ id: UUID) {
        if streamingSessionID == id {
            stopStreaming()
        }
        do {
            try sessionStore.delete(id: id)
            reloadSessions()
            if selectedSessionID == id {
                selectedSessionID = sessions.first?.id
            }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    func reloadSessions() {
        sessions = sessionStore.loadAll()
    }

    // MARK: - Kaban Capture & Promotion & Daily Notes

    func captureToKaban(
        title: String,
        board: String,
        dueDate: String? = nil,
        notes: String? = nil
    ) async throws -> CardSummary {
        let request = CreateCardRequest(
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            body: notes?.trimmingCharacters(in: .whitespacesAndNewlines),
            source: "amy-mac:quick-capture",
            dueDate: dueDate
        )
        let card = try await makeKabanClient().createCard(board: board, request: request)
        await refreshKabanState()
        showBanner("Captured \(card.board)/\(card.id)")
        return card
    }

    func openPromoteSheet(for text: String, sessionID: UUID?) {
        promoteSheetDraft = DraftExtractor.primaryCardSuggestion(
            from: text,
            defaultBoard: settings.defaultCaptureBoard
        )
        promoteSheetSessionID = sessionID
    }

    func commitPromotedCard(_ draft: SuggestedCardDraft) async throws -> CardSummary {
        let request = CreateCardRequest(
            title: draft.title.trimmingCharacters(in: .whitespacesAndNewlines),
            body: draft.body.trimmingCharacters(in: .whitespacesAndNewlines),
            type: draft.type,
            source: "amy-mac:promote",
            startDate: draft.startDate,
            dueDate: draft.dueDate
        )
        let card = try await makeKabanClient().createCard(board: draft.board, request: request)
        let ref = "\(card.board)/\(card.id)"
        if let sessionID = promoteSheetSessionID {
            _ = try? sessionStore.recordPromotedCard(ref, in: sessionID)
            reloadSessions()
        }
        promoteSheetDraft = nil
        promoteSheetSessionID = nil
        await refreshKabanState()
        showBanner("Promoted card \(ref)")
        return card
    }

    func saveMessageToDailyNote(_ text: String) {
        do {
            let url = try sessionStore.saveToDailyNote(
                text: text,
                orgBrainPath: settings.orgBrainPath
            )
            showBanner("Saved to \(url.lastPathComponent)")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showBanner("Copied draft to clipboard.")
    }

    func openKabanInBrowser(board: String? = nil, cardID: String? = nil) {
        guard var components = URLComponents(string: settings.normalizedKabanBaseURL) else {
            return
        }
        if let board, !board.isEmpty {
            if let cardID, !cardID.isEmpty {
                components.path = "/boards/\(board)/cards/\(cardID)"
            } else {
                components.path = "/boards/\(board)"
            }
        }
        if let url = components.url {
            NSWorkspace.shared.open(url)
        }
    }

    func exportSessionMarkdownWithPanel(_ session: AmySession) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "\(session.ritualKind.skillName)-\(OverviewSnapshot.dayString(from: session.createdAt)).md"
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let markdown = sessionStore.exportMarkdown(session: session)
                try markdown.write(to: url, atomically: true, encoding: .utf8)
                showBanner("Exported \(url.lastPathComponent)")
            } catch {
                errorBanner = error.localizedDescription
            }
        }
    }

    func showBanner(_ message: String) {
        statusBanner = message
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if self?.statusBanner == message {
                self?.statusBanner = nil
            }
        }
    }

    // MARK: - Private Streaming Runner

    private func executeHarnessTurn(
        sessionID: UUID,
        assistantMessageID: UUID,
        prompt: String,
        systemPrompt: String?,
        harness: HarnessKind,
        useExternalQA: Bool
    ) {
        streamingSessionID = sessionID
        streamingMessageID = assistantMessageID
        errorBanner = nil

        let settingsSnapshot = settings
        let agentToken = settingsStore.resolveAgentToken()

        activeRunTask = Task { [weak self] in
            guard let self else { return }
            var accumulated = ""
            var lastPersistTime = Date.distantPast

            do {
                let spec = try HarnessCommandBuilder.buildSpec(
                    prompt: prompt,
                    systemPrompt: systemPrompt,
                    harness: harness,
                    settings: settingsSnapshot,
                    agentKabanToken: agentToken,
                    useExternalQA: useExternalQA
                )

                for try await chunk in harnessRunner.run(spec: spec) {
                    if Task.isCancelled { break }
                    accumulated.append(chunk)
                    updateInMemoryMessage(
                        sessionID: sessionID,
                        messageID: assistantMessageID,
                        content: accumulated
                    )
                    let now = Date()
                    if now.timeIntervalSince(lastPersistTime) >= 0.4 {
                        _ = try? sessionStore.updateMessage(
                            id: assistantMessageID,
                            in: sessionID,
                            content: accumulated
                        )
                        lastPersistTime = now
                    }
                }

                if Task.isCancelled {
                    if accumulated.isEmpty {
                        accumulated = "_Cancelled._"
                    } else {
                        accumulated += "\n\n_Stopped by user._"
                    }
                } else if accumulated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    accumulated = "_No output returned._"
                }

                updateInMemoryMessage(
                    sessionID: sessionID,
                    messageID: assistantMessageID,
                    content: accumulated
                )
                _ = try? sessionStore.updateMessage(
                    id: assistantMessageID,
                    in: sessionID,
                    content: accumulated
                )
                reloadSessions()
            } catch {
                let messageText: String
                if accumulated.isEmpty {
                    messageText = "Error: \(error.localizedDescription)"
                } else {
                    messageText = "\(accumulated)\n\n---\n_Error: \(error.localizedDescription)_"
                }
                updateInMemoryMessage(
                    sessionID: sessionID,
                    messageID: assistantMessageID,
                    content: messageText
                )
                _ = try? sessionStore.updateMessage(
                    id: assistantMessageID,
                    in: sessionID,
                    content: messageText
                )
                errorBanner = error.localizedDescription
                reloadSessions()
            }

            if streamingMessageID == assistantMessageID {
                streamingSessionID = nil
                streamingMessageID = nil
                activeRunTask = nil
            }
        }
    }

    private func updateInMemoryMessage(sessionID: UUID, messageID: UUID, content: String) {
        guard let sessionIdx = sessions.firstIndex(where: { $0.id == sessionID }),
            let msgIdx = sessions[sessionIdx].messages.firstIndex(where: { $0.id == messageID })
        else {
            return
        }
        sessions[sessionIdx].messages[msgIdx].content = content
        sessions[sessionIdx].updatedAt = Date()
    }

    private func buildFollowUpPrompt(
        session: AmySession,
        latestUserInput: String,
        basePrompt: String
    ) -> String {
        let recent = session.messages
            .filter { $0.role != .system && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .suffix(8)

        guard !recent.isEmpty else {
            return basePrompt
        }

        var lines: [String] = [
            "Org Brain: \(settings.resolvedOrgBrainPath())",
            "Kaban Server: \(settings.normalizedKabanBaseURL)",
            "",
            "Recent session transcript (\(session.ritualKind.title)):",
        ]
        for msg in recent {
            lines.append("[\(msg.role.displayLabel)]: \(msg.content)")
        }
        lines.append("")
        lines.append("Latest user message:")
        lines.append(latestUserInput)
        return lines.joined(separator: "\n")
    }

    private static func shortTimeStamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d, HH:mm"
        return formatter.string(from: Date())
    }
}
