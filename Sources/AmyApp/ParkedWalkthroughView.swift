import AmyCore
import AppKit
import SwiftUI

struct ParkedWalkthroughView: View {
    let model: AmyAppModel

    @Environment(\.dismiss) private var dismiss
    @FocusState private var intentFocused: Bool

    @State private var skippedCardIDs: Set<String> = []
    @State private var intentText: String = ""
    @State private var isUrgentToggle: Bool = false

    private var remainingCards: [CardSummary] {
        model.parkedCards.filter { !skippedCardIDs.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if model.parkedCards.isEmpty {
                emptyInboxView
            } else if let currentCard = remainingCards.first {
                reviewCardView(currentCard)
            } else {
                allSkippedView
            }
        }
        .padding(18)
        .frame(minWidth: 580, idealWidth: 640, minHeight: 500, idealHeight: 560)
        .onAppear {
            Task {
                await model.refreshParkedCards()
            }
        }
    }

    private var emptyInboxView: some View {
        VStack(spacing: 14) {
            Image(systemName: "tray")
                .font(.system(size: 36))
                .foregroundStyle(.teal)
            Text("Parked Inbox Clear")
                .font(.title3.weight(.semibold))
            Text("No parked items are waiting in \(model.settings.normalizedPersonalBoard)/inbox.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button("Refresh") {
                    Task { await model.refreshParkedCards() }
                }
                .buttonStyle(.bordered)
                Button("Close") {
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var allSkippedView: some View {
        VStack(spacing: 14) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 36))
                .foregroundStyle(.orange)
            Text("All \(model.parkedCards.count) Parked Item(s) Skipped")
                .font(.title3.weight(.semibold))
            Text("You can revisit skipped items now or leave them in \(model.settings.normalizedPersonalBoard)/inbox for later.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 10) {
                Button("Review Skipped Items") {
                    skippedCardIDs.removeAll()
                    resetDraftFields()
                }
                .buttonStyle(.bordered)
                Button("Close") {
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func reviewCardView(_ card: CardSummary) -> some View {
        let total = model.parkedCards.count
        let index = (model.parkedCards.firstIndex(where: { $0.id == card.id }) ?? 0) + 1
        let detectedUrgent = UrgencyDetector.isUrgent(toggle: false, comment: intentText)
        let effectiveUrgent = isUrgentToggle || detectedUrgent
        let permalinkURL = resolvedPermalinkURL(for: card)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("Item \(index) of \(total)")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.teal.opacity(0.15), in: Capsule())
                    .foregroundStyle(.teal)

                Text("\(card.board)/\(card.id)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)

                Spacer()

                Button {
                    Task { await model.refreshParkedCards() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .help("Refresh parked items")
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(card.title)
                    .font(.title3.weight(.semibold))
                    .textSelection(.enabled)

                if let permalinkURL {
                    Button {
                        NSWorkspace.shared.open(permalinkURL)
                    } label: {
                        Label(permalinkURL.absoluteString, systemImage: "link")
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .buttonStyle(.link)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Saved Thread Snapshot")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                ScrollView {
                    if let bodyText = card.body?.trimmingCharacters(in: .whitespacesAndNewlines), !bodyText.isEmpty {
                        MarkdownTranscriptBody(text: bodyText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Loading saved snapshot…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, minHeight: 150, maxHeight: 230)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
            }
            .task(id: card.id) {
                if card.body == nil {
                    await model.loadParkedCardBodyIfNeeded(board: card.board, cardId: card.id)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    intentFocused = true
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Your Context / Action Item")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                TextField(
                    "What's the action item? (Fn Fn to dictate)…",
                    text: $intentText,
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .lineLimit(2...4)
                .padding(10)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                )
                .focused($intentFocused)
            }

            HStack(spacing: 12) {
                Picker("Priority", selection: $isUrgentToggle) {
                    Text("Backlog").tag(false)
                    Text("Urgent → Up Next").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 260)

                if !isUrgentToggle && detectedUrgent {
                    Label("Urgent phrase detected → Up Next", systemImage: "flame.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }

                Spacer()
            }

            Divider()

            HStack(spacing: 10) {
                Button("Dismiss") {
                    model.dismissParkedCard(card)
                    resetDraftFields()
                }
                .buttonStyle(.bordered)
                .foregroundStyle(.secondary)

                Button("Skip for now") {
                    skippedCardIDs.insert(card.id)
                    resetDraftFields()
                }
                .buttonStyle(.bordered)

                Spacer()

                Button {
                    model.keepParkedCard(
                        card,
                        intent: intentText,
                        isUrgentToggle: isUrgentToggle
                    )
                    resetDraftFields()
                } label: {
                    Label(
                        effectiveUrgent ? "Keep & Move to Up Next" : "Keep & Create Card",
                        systemImage: effectiveUrgent ? "flame.fill" : "checkmark.circle.fill"
                    )
                }
                .buttonStyle(.borderedProminent)
                .tint(effectiveUrgent ? .orange : .accentColor)
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
    }

    private func resetDraftFields() {
        intentText = ""
        isUrgentToggle = false
    }

    private func resolvedPermalinkURL(for card: CardSummary) -> URL? {
        if let source = card.source?.trimmingCharacters(in: .whitespacesAndNewlines),
            let url = URL(string: source),
            let scheme = url.scheme?.lowercased(),
            scheme == "http" || scheme == "https"
        {
            return url
        }
        if let body = card.body, let parsed = SlackPermalink.findFirst(in: body) {
            return URL(string: parsed.url)
        }
        return nil
    }
}
