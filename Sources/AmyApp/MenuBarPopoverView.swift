import AmyCore
import AppKit
import SwiftUI

private enum QuickCaptureMode: String, CaseIterable, Identifiable {
    case askAmy = "Ask Amy"
    case captureKaban = "Capture to Kaban"

    var id: String { rawValue }
}

struct MenuBarPopoverView: View {
    let model: AmyAppModel

    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var inputFocused: Bool

    @State private var mode: QuickCaptureMode = .askAmy
    @State private var inputText: String = ""
    @State private var selectedBoard: String = AmySettings.defaultCaptureBoard
    @State private var includeDueDate: Bool = false
    @State private var dueDate: Date = Date()
    @State private var isSubmittingCapture = false
    @State private var captureFeedback: (board: String, cardID: String)?
    @State private var captureError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection
            overviewPulseSection
            captureAndParkedBar
            Divider()
            quickCaptureSection
            Divider()
            ritualsSection
            Divider()
            footerSection
        }
        .padding(14)
        .frame(width: 370)
        .onAppear {
            selectedBoard = model.settings.defaultCaptureBoard
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                inputFocused = true
            }
            Task {
                await model.refreshKabanState()
            }
        }
    }

    private var headerSection: some View {
        HStack(spacing: 10) {
            Group {
                if let avatar = AmyResources.avatarImage(for: colorScheme) {
                    Image(nsImage: avatar)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "person.crop.circle.fill")
                        .resizable()
                        .foregroundStyle(.teal)
                }
            }
            .frame(width: 34, height: 34)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text("Amy")
                    .font(.headline)
                Text("Chief of Staff · Draft-only")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 5) {
                Circle()
                    .fill(model.isConnected ? Color.green : Color.orange)
                    .frame(width: 7, height: 7)
                Text(model.isConnected ? "Kaban" : "Offline")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.quaternary.opacity(0.6), in: Capsule())
            .help(model.lastConnectionError ?? model.settings.normalizedKabanBaseURL)

            Button {
                Task { await model.refreshKabanState() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .help("Refresh Kaban Overview")
        }
    }

    private var overviewPulseSection: some View {
        HStack(spacing: 6) {
            PulsePill(
                label: "Needs Input",
                count: model.needsInputCount,
                tint: .orange
            ) {
                model.openKabanInBrowser()
            }
            PulsePill(
                label: "Ready Gates",
                count: model.readyGatesCount,
                tint: .blue
            ) {
                model.openKabanInBrowser()
            }
            PulsePill(
                label: "Stuck",
                count: model.stuckCount,
                tint: .red
            ) {
                model.openKabanInBrowser()
            }
            PulsePill(
                label: "Overdue",
                count: model.overdueCount,
                tint: .purple
            ) {
                model.openKabanInBrowser()
            }
        }
    }

    private var captureAndParkedBar: some View {
        HStack(spacing: 8) {
            Button {
                openParkedWindow()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "tray.full")
                        .font(.caption)
                    Text("Parked (\(model.parkedCount))")
                        .font(.caption.weight(.semibold))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .foregroundStyle(model.parkedCount > 0 ? Color.teal : Color.secondary)
                .background(
                    (model.parkedCount > 0 ? Color.teal.opacity(0.14) : Color.secondary.opacity(0.08)),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .help("Review parked items in \(model.settings.normalizedPersonalBoard)/inbox")

            Button {
                openClipboardCaptureWindow()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.caption)
                    Text("Capture Slack Link from Clipboard")
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("Read clipboard (Slack permalink or text) into Instant Capture window")
        }
    }

    private var quickCaptureSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Mode", selection: $mode) {
                ForEach(QuickCaptureMode.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            TextField(
                mode == .askAmy
                    ? "Ask Amy or dictate (Fn Fn)…"
                    : "Card title or quick task (Fn Fn)…",
                text: $inputText,
                axis: .vertical
            )
            .textFieldStyle(.roundedBorder)
            .lineLimit(2...5)
            .focused($inputFocused)
            .onSubmit {
                submitQuickInput()
            }

            if mode == .captureKaban {
                HStack(spacing: 8) {
                    Picker("Board", selection: $selectedBoard) {
                        ForEach(model.availableBoards, id: \.self) { board in
                            Text(board).tag(board)
                        }
                    }
                    .frame(maxWidth: 145)

                    Toggle("Due", isOn: $includeDueDate)
                        .toggleStyle(.checkbox)
                        .font(.caption)

                    if includeDueDate {
                        DatePicker(
                            "",
                            selection: $dueDate,
                            displayedComponents: .date
                        )
                        .labelsHidden()
                        .datePickerStyle(.compact)
                    }

                    Spacer()
                }
            } else {
                HStack {
                    if model.settings.isExternalQAConfigured {
                        Toggle(isOn: Binding(get: { model.useExternalQA }, set: { model.useExternalQA = $0 })) {
                            Label("External Q&A", systemImage: "sparkles")
                                .font(.caption)
                        }
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                    } else {
                        Text("Harness: \(model.selectedHarness.displayName)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }

            HStack {
                if let feedback = captureFeedback {
                    Button {
                        model.openKabanInBrowser(board: feedback.board, cardID: feedback.cardID)
                    } label: {
                        Label("\(feedback.board)/\(feedback.cardID) ↗", systemImage: "checkmark.circle.fill")
                            .font(.caption)
                    }
                    .buttonStyle(.link)
                    .foregroundStyle(.green)
                } else if let captureError {
                    Text(captureError)
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                } else {
                    Text("⌘↩ to submit")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                Spacer()

                Button {
                    submitQuickInput()
                } label: {
                    if isSubmittingCapture {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text(mode == .askAmy ? "Ask Amy" : "Save Card")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(
                    inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || isSubmittingCapture
                )
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
    }

    private var ritualsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Start Ritual Session")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                spacing: 8
            ) {
                ForEach(RitualKind.menuBarRituals) { ritual in
                    Button {
                        launchRitualInStudio(ritual)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: ritual.symbolName)
                                .foregroundStyle(.teal)
                            Text(ritual.title)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity)
                        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 7))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var footerSection: some View {
        HStack(spacing: 10) {
            Button("Open Studio") {
                openStudioWindow()
            }
            .buttonStyle(.borderless)
            .font(.caption)

            Button("Open Kaban") {
                model.openKabanInBrowser()
            }
            .buttonStyle(.borderless)
            .font(.caption)

            Spacer()

            Button("Settings…") {
                NSApp.activate(ignoringOtherApps: true)
                openSettings()
            }
            .buttonStyle(.borderless)
            .font(.caption)

            Button("Quit") {
                NSApp.terminate(nil)
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func submitQuickInput() {
        let trimmed = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        captureFeedback = nil
        captureError = nil

        switch mode {
        case .askAmy:
            inputText = ""
            openStudioWindow()
            model.startRitual(.qa, initialInput: trimmed)

        case .captureKaban:
            isSubmittingCapture = true
            let due = includeDueDate ? OverviewSnapshot.dayString(from: dueDate) : nil
            let parts = trimmed.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true)
            let title = parts.first.map(String.init) ?? trimmed
            let notes = parts.count > 1 ? String(parts[1]) : nil

            Task {
                defer { isSubmittingCapture = false }
                do {
                    let card = try await model.captureToKaban(
                        title: title,
                        board: selectedBoard,
                        dueDate: due,
                        notes: notes
                    )
                    inputText = ""
                    captureFeedback = (card.board, card.id)
                } catch {
                    captureError = error.localizedDescription
                }
            }
        }
    }

    private func launchRitualInStudio(_ ritual: RitualKind) {
        openStudioWindow()
        model.startRitual(ritual)
    }

    private func openStudioWindow() {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "main")
    }

    private func openParkedWindow() {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "parked")
    }

    private func openClipboardCaptureWindow() {
        _ = model.prepareCaptureFromClipboard()
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "capture")
    }
}

private struct PulsePill: View {
    let label: String
    let count: Int
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Text("\(count)")
                    .font(.system(.callout, design: .rounded).weight(.bold))
                    .foregroundStyle(count > 0 ? tint : .secondary)
                Text(label)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(
                (count > 0 ? tint.opacity(0.12) : Color.secondary.opacity(0.08)),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .help("Open Kaban in browser")
    }
}
