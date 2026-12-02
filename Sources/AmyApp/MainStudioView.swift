import AmyCore
import AppKit
import SwiftUI

struct MainStudioView: View {
    let model: AmyAppModel

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openSettings) private var openSettings
    @State private var composerText: String = ""

    var body: some View {
        @Bindable var bindableModel = model

        NavigationSplitView {
            sidebarContent
        } detail: {
            detailContent
        }
        .navigationTitle("Amy — Chief of Staff")
        .sheet(item: $bindableModel.promoteSheetDraft) { draft in
            PromoteCardSheet(model: model, initialDraft: draft)
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    model.openKabanInBrowser()
                } label: {
                    Label("Open Kaban", systemImage: "rectangle.stack")
                }

                Button {
                    Task { await model.refreshKabanState() }
                } label: {
                    Label("Refresh Overview", systemImage: "arrow.clockwise")
                }

                Button {
                    openSettings()
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
            }
        }
    }

    private var sidebarContent: some View {
        List(selection: Binding(
            get: { model.selectedSessionID },
            set: { model.selectedSessionID = $0 }
        )) {
            Section {
                HStack(spacing: 10) {
                    if let avatar = AmyResources.avatarImage(for: colorScheme) {
                        Image(nsImage: avatar)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 36, height: 36)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Amy Studio")
                            .font(.headline)
                        Text(model.isConnected ? "Kaban connected" : "Kaban offline")
                            .font(.caption)
                            .foregroundStyle(model.isConnected ? .green : .orange)
                    }
                    Spacer()
                    Button {
                        _ = model.createNewScratchSession()
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                    .buttonStyle(.borderless)
                    .help("New short-lived Q&A session")
                }
                .padding(.vertical, 4)
            }

            Section("Quick Rituals") {
                ForEach(RitualKind.menuBarRituals) { ritual in
                    Button {
                        model.startRitual(ritual)
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(ritual.title)
                                    .font(.subheadline.weight(.medium))
                                Text(ritual.subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        } icon: {
                            Image(systemName: ritual.symbolName)
                                .foregroundStyle(.teal)
                        }
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 2)
                }
            }

            Section("Short Sessions") {
                if model.sessions.isEmpty {
                    Text("No sessions yet. Start a ritual or ask a question.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.sessions) { session in
                        HStack(spacing: 8) {
                            Image(systemName: session.ritualKind.symbolName)
                                .foregroundStyle(.secondary)
                                .frame(width: 16)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(session.title)
                                    .font(.subheadline)
                                    .lineLimit(1)
                                HStack(spacing: 6) {
                                    Text(session.updatedAt, style: .relative)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    if !session.promotedCardRefs.isEmpty {
                                        Text("\(session.promotedCardRefs.count) card")
                                            .font(.caption2)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(.teal.opacity(0.15), in: Capsule())
                                    }
                                }
                            }
                        }
                        .tag(session.id)
                        .contextMenu {
                            Button("Export Markdown…") {
                                model.exportSessionMarkdownWithPanel(session)
                            }
                            Divider()
                            Button("Delete Session", role: .destructive) {
                                model.deleteSession(session.id)
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .frame(minWidth: 230, idealWidth: 260)
    }

    @ViewBuilder
    private var detailContent: some View {
        if let session = model.selectedSession {
            VStack(spacing: 0) {
                sessionHeader(session)
                if let banner = model.statusBanner {
                    toastBanner(text: banner, isError: false)
                } else if let error = model.errorBanner {
                    toastBanner(text: error, isError: true)
                }
                Divider()
                transcriptView(session)
                Divider()
                composerBar(session)
            }
        } else {
            emptyStateView
        }
    }

    private func sessionHeader(_ session: AmySession) -> some View {
        HStack(spacing: 10) {
            Image(systemName: session.ritualKind.symbolName)
                .foregroundStyle(.teal)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.title)
                    .font(.headline)
                HStack(spacing: 8) {
                    Text(session.ritualKind.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("·")
                        .foregroundStyle(.tertiary)
                    Label("Draft-only · Never auto-sends", systemImage: "lock.shield")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            ForEach(session.promotedCardRefs, id: \.self) { ref in
                let parts = ref.split(separator: "/", maxSplits: 1).map(String.init)
                Button {
                    if parts.count == 2 {
                        model.openKabanInBrowser(board: parts[0], cardID: parts[1])
                    } else {
                        model.openKabanInBrowser()
                    }
                } label: {
                    Label(ref, systemImage: "arrow.up.right.square")
                        .font(.caption2.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

            Button {
                model.exportSessionMarkdownWithPanel(session)
            } label: {
                Label("Export .md", systemImage: "square.and.arrow.down")
                    .font(.caption)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func toastBanner(text: String, isError: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? .red : .green)
            Text(text)
                .font(.caption)
            Spacer()
            Button {
                if isError { model.errorBanner = nil } else { model.statusBanner = nil }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background((isError ? Color.red : Color.green).opacity(0.1))
    }

    private func transcriptView(_ session: AmySession) -> some View {
        let visibleMessages = session.messages.filter { $0.role != .system }
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if visibleMessages.isEmpty {
                        Text("Short-lived \(session.ritualKind.title) session ready. Ask a question or run a ritual turn below.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.top, 24)
                    }

                    ForEach(visibleMessages) { message in
                        MessageRowView(
                            message: message,
                            isStreaming: model.streamingMessageID == message.id,
                            onPromote: {
                                model.openPromoteSheet(for: message.content, sessionID: session.id)
                            },
                            onSaveDaily: {
                                model.saveMessageToDailyNote(message.content)
                            },
                            onCopy: {
                                model.copyToClipboard(message.content)
                            }
                        )
                        .id(message.id)
                    }
                }
                .padding(18)
            }
            .onChange(of: visibleMessages.last?.content) { _, _ in
                if let lastID = visibleMessages.last?.id {
                    proxy.scrollTo(lastID, anchor: .bottom)
                }
            }
        }
    }

    private func composerBar(_ session: AmySession) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(
                "Reply to Amy or dictate (Fn Fn)…",
                text: $composerText,
                axis: .vertical
            )
            .textFieldStyle(.plain)
            .lineLimit(2...6)
            .padding(10)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
            )
            .onSubmit {
                submitComposer(for: session.id)
            }

            HStack(spacing: 10) {
                Picker("Harness", selection: Binding(
                    get: { model.selectedHarness },
                    set: { model.selectedHarness = $0 }
                )) {
                    ForEach(HarnessKind.allCases) { kind in
                        Text(kind.rawValue).tag(kind)
                    }
                }
                .labelsHidden()
                .frame(width: 130)

                if model.settings.isExternalQAConfigured {
                    Toggle(isOn: Binding(get: { model.useExternalQA }, set: { model.useExternalQA = $0 })) {
                        Label("External Q&A", systemImage: "sparkles")
                            .font(.caption)
                    }
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                }

                Text("Draft-only · Never auto-sends")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                Spacer()

                if model.isStreaming {
                    Button {
                        model.stopStreaming()
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                } else {
                    Button {
                        submitComposer(for: session.id)
                    } label: {
                        Label("Send", systemImage: "paperplane.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .keyboardShortcut(.return, modifiers: .command)
                }
            }
        }
        .padding(14)
        .background(.bar)
    }

    private var emptyStateView: some View {
        VStack(spacing: 18) {
            if let avatar = AmyResources.avatarImage(for: colorScheme) {
                Image(nsImage: avatar)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 84, height: 84)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            }

            VStack(spacing: 4) {
                Text("Amy — Chief of Staff")
                    .font(.title2.weight(.semibold))
                Text("Short-lived ritual & Q&A sessions backed by Kaban and Org Brain.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            LazyVGrid(
                columns: [GridItem(.fixed(220), spacing: 12), GridItem(.fixed(220), spacing: 12)],
                spacing: 12
            ) {
                ForEach(RitualKind.menuBarRituals) { ritual in
                    Button {
                        model.startRitual(ritual)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Image(systemName: ritual.symbolName)
                                    .foregroundStyle(.teal)
                                Text(ritual.title)
                                    .font(.headline)
                            }
                            Text(ritual.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }

    private func submitComposer(for sessionID: UUID) {
        let text = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !model.isStreaming else { return }
        composerText = ""
        model.sendTurn(text, in: sessionID)
    }
}

private struct MessageRowView: View {
    let message: ChatMessage
    let isStreaming: Bool
    let onPromote: () -> Void
    let onSaveDaily: () -> Void
    let onCopy: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(message.role.displayLabel)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(message.role == .user ? Color.primary : Color.teal)

                if let harness = message.harness {
                    Text(message.usedExternalQA ? "\(harness.rawValue) + External Q&A" : harness.rawValue)
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                }

                if isStreaming {
                    ProgressView()
                        .controlSize(.mini)
                    Text("Streaming…")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Text(message.createdAt, style: .time)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            if message.role == .user {
                Text(message.content)
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            } else {
                let drafts = DraftExtractor.extractDraftReplies(from: message.content)
                if !drafts.isEmpty {
                    Label(DraftReply.draftOnlyBanner, systemImage: "envelope.badge.shield.half.filled")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(.orange.opacity(0.14), in: Capsule())
                }

                MarkdownTranscriptBody(text: message.content)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))

                if !isStreaming && !message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    HStack(spacing: 8) {
                        Button(action: onPromote) {
                            Label("Promote to Kaban", systemImage: "square.and.arrow.up")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button(action: onSaveDaily) {
                            Label("Save to Daily Note", systemImage: "note.text.badge.plus")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button(action: onCopy) {
                            Label("Copy Draft", systemImage: "doc.on.doc")
                                .font(.caption)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Spacer()
                    }
                }
            }
        }
    }
}

private struct MarkdownTranscriptBody: View {
    let text: String

    private enum Block: Identifiable {
        case prose(id: Int, text: String)
        case code(id: Int, language: String, text: String)

        var id: Int {
            switch self {
            case .prose(let id, _): id
            case .code(let id, _, _): id
            }
        }
    }

    var body: some View {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            Text("Thinking…")
                .font(.callout)
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(parseBlocks(trimmed)) { block in
                    switch block {
                    case .prose(_, let content):
                        if let attributed = try? AttributedString(
                            markdown: content,
                            options: AttributedString.MarkdownParsingOptions(
                                interpretedSyntax: .inlineOnlyPreservingWhitespace
                            )
                        ) {
                            Text(attributed)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            Text(content)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                    case .code(_, let language, let code):
                        VStack(alignment: .leading, spacing: 4) {
                            if !language.isEmpty {
                                Text(language)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            ScrollView(.horizontal, showsIndicators: true) {
                                Text(code)
                                    .font(.system(.callout, design: .monospaced))
                                    .textSelection(.enabled)
                            }
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .textBackgroundColor).opacity(0.8), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
        }
    }

    private func parseBlocks(_ input: String) -> [Block] {
        let lines = input.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [Block] = []
        var proseLines: [String] = []
        var codeLines: [String] = []
        var inCode = false
        var codeLang = ""
        var nextID = 0

        func flushProse() {
            let joined = proseLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                blocks.append(.prose(id: nextID, text: joined))
                nextID += 1
            }
            proseLines.removeAll()
        }

        func flushCode() {
            let joined = codeLines.joined(separator: "\n")
            blocks.append(.code(id: nextID, language: codeLang, text: joined))
            nextID += 1
            codeLines.removeAll()
            codeLang = ""
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inCode {
                    flushCode()
                    inCode = false
                } else {
                    flushProse()
                    inCode = true
                    codeLang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                }
            } else if inCode {
                codeLines.append(line)
            } else {
                proseLines.append(line)
            }
        }
        if inCode {
            flushCode()
        } else {
            flushProse()
        }
        return blocks
    }
}
