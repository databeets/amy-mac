import AmyCore
import SwiftUI

struct PromoteCardSheet: View {
    let model: AmyAppModel
    let initialDraft: SuggestedCardDraft

    @Environment(\.dismiss) private var dismiss

    @State private var board: String
    @State private var title: String
    @State private var cardBody: String
    @State private var cardType: String
    @State private var includeStartDate: Bool
    @State private var startDate: Date
    @State private var includeDueDate: Bool
    @State private var dueDate: Date
    @State private var parentId: String
    @State private var isSubmitting = false
    @State private var submitError: String?

    init(model: AmyAppModel, initialDraft: SuggestedCardDraft) {
        self.model = model
        self.initialDraft = initialDraft
        _board = State(initialValue: initialDraft.board)
        _title = State(initialValue: initialDraft.title)
        _cardBody = State(initialValue: initialDraft.body)
        _cardType = State(initialValue: initialDraft.type ?? "")
        let parsedStart = Self.parseISODate(initialDraft.startDate)
        _includeStartDate = State(initialValue: parsedStart != nil)
        _startDate = State(initialValue: parsedStart ?? Date())
        let parsedDue = Self.parseISODate(initialDraft.dueDate)
        _includeDueDate = State(initialValue: parsedDue != nil)
        _dueDate = State(initialValue: parsedDue ?? Date())
        _parentId = State(initialValue: "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Promote to Kaban Card", systemImage: "square.and.arrow.up")
                    .font(.headline)
                Spacer()
                Text("Human approval required")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Form {
                Picker("Board", selection: $board) {
                    ForEach(model.availableBoards, id: \.self) { key in
                        Text(key).tag(key)
                    }
                }

                TextField("Title", text: $title)

                Picker("Type", selection: $cardType) {
                    Text("Default").tag("")
                    Text("change").tag("change")
                    Text("note").tag("note")
                }

                HStack {
                    Toggle("Start date", isOn: $includeStartDate)
                    if includeStartDate {
                        DatePicker("", selection: $startDate, displayedComponents: .date)
                            .labelsHidden()
                    }
                    Spacer()
                    Toggle("Due date", isOn: $includeDueDate)
                    if includeDueDate {
                        DatePicker("", selection: $dueDate, displayedComponents: .date)
                            .labelsHidden()
                    }
                }

                TextField("Parent card ID (optional, e.g. task-0012)", text: $parentId)

                VStack(alignment: .leading, spacing: 4) {
                    Text("Body")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $cardBody)
                        .font(.body)
                        .frame(minHeight: 150)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                        )
                }
            }
            .formStyle(.grouped)

            if let submitError {
                Text(submitError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Button("Cancel", role: .cancel) {
                    model.promoteSheetDraft = nil
                    dismiss()
                }

                Spacer()

                Button {
                    submit()
                } label: {
                    if isSubmitting {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text("Create Card on \(board)")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(
                    title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSubmitting
                )
            }
        }
        .padding(18)
        .frame(minWidth: 520, minHeight: 500)
    }

    private func submit() {
        submitError = nil
        isSubmitting = true

        var updated = initialDraft
        updated.board = board
        updated.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.body = cardBody
        updated.type = cardType.isEmpty ? nil : cardType
        updated.startDate = includeStartDate ? OverviewSnapshot.dayString(from: startDate) : nil
        updated.dueDate = includeDueDate ? OverviewSnapshot.dayString(from: dueDate) : nil

        let trimmedParent = parentId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedParent.isEmpty {
            // Preserve parent reference cleanly in request when supported.
            let request = CreateCardRequest(
                title: updated.title,
                body: updated.body,
                type: updated.type,
                source: "amy-mac:promote",
                startDate: updated.startDate,
                dueDate: updated.dueDate,
                parentId: trimmedParent
            )
            Task {
                defer { isSubmitting = false }
                do {
                    let card = try await model.makeKabanClient().createCard(board: board, request: request)
                    let ref = "\(card.board)/\(card.id)"
                    if let sid = model.promoteSheetSessionID {
                        _ = try? model.sessionStore.recordPromotedCard(ref, in: sid)
                        model.reloadSessions()
                    }
                    model.promoteSheetDraft = nil
                    model.promoteSheetSessionID = nil
                    await model.refreshKabanState()
                    model.showBanner("Promoted card \(ref)")
                    dismiss()
                } catch {
                    submitError = error.localizedDescription
                }
            }
            return
        }

        Task {
            defer { isSubmitting = false }
            do {
                _ = try await model.commitPromotedCard(updated)
                dismiss()
            } catch {
                submitError = error.localizedDescription
            }
        }
    }

    private static func parseISODate(_ text: String?) -> Date? {
        guard let text, text.count >= 10 else { return nil }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.date(from: String(text.prefix(10)))
    }
}
