import AmyCore
import AppKit
import SwiftUI

struct CaptureWindowView: View {
    let model: AmyAppModel

    @Environment(\.dismiss) private var dismiss
    @FocusState private var intentFocused: Bool

    @State private var linkText: String = ""
    @State private var intentText: String = ""
    @State private var isUrgentToggle: Bool = false
    @State private var selectedBoard: String = AmySettings.defaultPersonalBoard
    @State private var threadPreview: String = ""
    @State private var isLoadingThread: Bool = false
    @State private var fetchedFromSlack: Bool = false
    @State private var previewStatusNote: String?

    var body: some View {
        let detectedUrgentPhrase = UrgencyDetector.isUrgent(toggle: false, comment: intentText)
        let effectiveUrgent = isUrgentToggle || detectedUrgentPhrase

        VStack(alignment: .leading, spacing: 12) {
            headerSection
            sourceLinkSection
            threadPreviewSection
            intentSection
            priorityAndBoardSection(detectedUrgentPhrase: detectedUrgentPhrase)
            Divider()
            actionBar(effectiveUrgent: effectiveUrgent)
        }
        .padding(16)
        .frame(minWidth: 500, idealWidth: 520, minHeight: 400, idealHeight: 420)
        .background(CaptureWindowConfigurator())
        .onAppear {
            applyCurrentPrefill()
        }
        .onChange(of: model.activeCaptureRequestID) { _, _ in
            applyCurrentPrefill()
        }
        .task(id: model.activeCaptureRequestID) {
            await loadLiveSlackPreviewIfPossible()
        }
    }

    private var headerSection: some View {
        HStack(spacing: 8) {
            Image(systemName: "bolt.circle.fill")
                .font(.title3)
                .foregroundStyle(.teal)
            VStack(alignment: .leading, spacing: 1) {
                Text("Capture to Kaban")
                    .font(.headline)
                Text("Runs Slack snapshot, linked docs & card creation in background")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if isLoadingThread {
                HStack(spacing: 5) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Loading thread…")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var sourceLinkSection: some View {
        let trimmedLink = linkText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = SlackPermalink.parse(trimmedLink) {
            HStack(spacing: 8) {
                Label("\(parsed.workspace).slack.com · #\(parsed.channelID)", systemImage: "number.square.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.teal)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.teal.opacity(0.12), in: Capsule())

                if let url = URL(string: parsed.url) {
                    Button("Open in Slack ↗") {
                        NSWorkspace.shared.open(url)
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }

                Spacer()

                Button("Clear") {
                    linkText = ""
                }
                .buttonStyle(.borderless)
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        } else {
            HStack(spacing: 8) {
                Image(systemName: "link")
                    .foregroundStyle(.secondary)
                    .font(.caption)
                TextField("Slack permalink or URL (optional)", text: $linkText)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
            }
        }
    }

    private var threadPreviewSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Thread Preview")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if fetchedFromSlack {
                    Label("Live Slack thread", systemImage: "checkmark.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(.green)
                } else if let previewStatusNote {
                    Text(previewStatusNote)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            ScrollView {
                let displayText = threadPreview.trimmingCharacters(in: .whitespacesAndNewlines)
                if displayText.isEmpty {
                    Text(
                        isLoadingThread
                            ? "Fetching thread context from Slack (keep typing your intent below)…"
                            : "No thread preview loaded yet. Your intent and link will still be captured."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(displayText)
                        .font(.caption)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, minHeight: 82, maxHeight: 130)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private var intentSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Intent / Action Item")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            TextField(
                "What's the action item? (Fn Fn to dictate)",
                text: $intentText,
                axis: .vertical
            )
            .textFieldStyle(.plain)
            .lineLimit(3...5)
            .padding(10)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(intentFocused ? Color.accentColor.opacity(0.6) : Color.secondary.opacity(0.25), lineWidth: 1)
            )
            .focused($intentFocused)
        }
    }

    private func priorityAndBoardSection(detectedUrgentPhrase: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Picker("Priority", selection: $isUrgentToggle) {
                    Text("Backlog").tag(false)
                    Text("Urgent → Up Next").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 260)

                Spacer()

                Picker("Board", selection: $selectedBoard) {
                    ForEach(model.availableBoards, id: \.self) { board in
                        Text(board).tag(board)
                    }
                }
                .frame(maxWidth: 170)
            }

            if !isUrgentToggle && detectedUrgentPhrase {
                Label("Urgent phrase detected in comment → routes to Up Next", systemImage: "flame.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
    }

    private func actionBar(effectiveUrgent: Bool) -> some View {
        HStack {
            Button("Cancel", role: .cancel) {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)

            Spacer()

            Text("⌘↩ to capture")
                .font(.caption2)
                .foregroundStyle(.tertiary)

            Button {
                submitAndClose()
            } label: {
                Label(
                    effectiveUrgent ? "Capture Urgent & Close" : "Capture & Close",
                    systemImage: effectiveUrgent ? "flame.fill" : "paperplane.fill"
                )
            }
            .buttonStyle(.borderedProminent)
            .tint(effectiveUrgent ? .orange : .accentColor)
            .disabled(!canSubmit)
            .keyboardShortcut(.return, modifiers: .command)
        }
    }

    private var canSubmit: Bool {
        !intentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !threadPreview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func applyCurrentPrefill() {
        let prefill = model.activeCapturePrefill
        linkText = prefill?.link ?? ""
        intentText = prefill?.intent ?? ""
        threadPreview = prefill?.preview ?? ""
        isUrgentToggle = false
        selectedBoard = model.settings.normalizedPersonalBoard
        fetchedFromSlack = false
        previewStatusNote = nil
        isLoadingThread = false

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            intentFocused = true
        }
    }

    private func loadLiveSlackPreviewIfPossible() async {
        let link = linkText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !link.isEmpty, SlackPermalink.parse(link) != nil else {
            return
        }
        isLoadingThread = true
        defer { isLoadingThread = false }

        let snapshot = await model.fetchSlackPreview(link: link, fallbackPreview: threadPreview)
        guard !Task.isCancelled else { return }

        if snapshot.fetchedFromAPI {
            threadPreview = snapshot.markdown
            fetchedFromSlack = true
            previewStatusNote = nil
        } else {
            fetchedFromSlack = false
            if let reason = snapshot.fallbackReason, !reason.isEmpty {
                previewStatusNote = "Preview fallback (offline or no Slack token)"
            }
            if threadPreview.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                threadPreview = snapshot.markdown
            }
        }
    }

    private func submitAndClose() {
        guard canSubmit else { return }
        let prefill = model.activeCapturePrefill
        let input = CaptureInput(
            link: linkText,
            preview: threadPreview,
            channel: prefill?.channel,
            ts: prefill?.ts,
            intent: intentText,
            isUrgentToggle: isUrgentToggle,
            targetBoard: selectedBoard
        )
        model.submitBackgroundCapture(input)
        dismiss()
    }
}

private struct CaptureWindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window {
                window.level = .floating
                window.isRestorable = false
                window.makeKeyAndOrderFront(nil)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
