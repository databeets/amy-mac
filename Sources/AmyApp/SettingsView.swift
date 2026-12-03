import AmyCore
import AppKit
import SwiftUI

struct SettingsView: View {
    let model: AmyAppModel

    @State private var draft: AmySettings
    @State private var tokenInput: String = ""
    @State private var tokenEdited: Bool = false
    @State private var agentTokenInput: String = ""
    @State private var agentTokenEdited: Bool = false
    @State private var slackTokenInput: String = ""
    @State private var slackTokenEdited: Bool = false
    @State private var connectionResult: ConnectionCheckResult?
    @State private var isTestingConnection = false

    init(model: AmyAppModel) {
        self.model = model
        _draft = State(initialValue: model.settings)
    }

    var body: some View {
        TabView {
            connectionTab
                .tabItem {
                    Label("Connection", systemImage: "network")
                }

            captureTab
                .tabItem {
                    Label("Capture", systemImage: "bolt.circle")
                }

            workspaceTab
                .tabItem {
                    Label("Workspace", systemImage: "folder")
                }

            harnessTab
                .tabItem {
                    Label("Harness", systemImage: "terminal")
                }
        }
        .padding(16)
        .frame(width: 560, height: 520)
        .onAppear {
            draft = model.settings
            tokenInput = ""
            tokenEdited = false
            agentTokenInput = ""
            agentTokenEdited = false
            slackTokenInput = ""
            slackTokenEdited = false
            connectionResult = nil
        }
    }

    private var connectionTab: some View {
        Form {
            Section("Kaban Server") {
                TextField("Kaban Base URL", text: $draft.kabanBaseURL)
                    .textFieldStyle(.roundedBorder)

                TextField("Default Capture Board", text: $draft.defaultCaptureBoard)
                    .textFieldStyle(.roundedBorder)

                TextField("Default Actor (when auth is off)", text: $draft.defaultActor)
                    .textFieldStyle(.roundedBorder)

                Stepper(
                    "Overview poll interval: \(draft.pollIntervalSeconds)s",
                    value: $draft.pollIntervalSeconds,
                    in: 5...3600,
                    step: 5
                )
            }

            Section("Owner Access Token (macOS Keychain)") {
                SecureField(
                    model.hasSavedToken
                        ? "Token saved in Keychain / KABAN_TOKEN (enter to replace)"
                        : "Optional owner Bearer token",
                    text: Binding(
                        get: { tokenInput },
                        set: {
                            tokenInput = $0
                            tokenEdited = true
                        }
                    )
                )
                .textFieldStyle(.roundedBorder)

                Text("Used only for direct Amy UI actions (Overview, Capture, Promote). Never passed to spawned CLI harnesses.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                HStack {
                    Button("Test Connection") {
                        runConnectionTest()
                    }
                    .disabled(isTestingConnection)

                    if model.hasSavedToken {
                        Button("Clear Keychain Token") {
                            tokenInput = ""
                            tokenEdited = false
                            model.clearStoredToken()
                        }
                    }

                    Spacer()
                }

                if let result = connectionResult {
                    Label(
                        result.message,
                        systemImage: result.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(result.ok ? .green : .red)
                }
            }

            Section("Agent Kaban Token (scoped, for spawned harnesses)") {
                SecureField(
                    model.hasSavedAgentToken
                        ? "Agent token saved in Keychain / KABAN_AGENT_TOKEN (enter to replace)"
                        : "Optional scoped agent Bearer token",
                    text: Binding(
                        get: { agentTokenInput },
                        set: {
                            agentTokenInput = $0
                            agentTokenEdited = true
                        }
                    )
                )
                .textFieldStyle(.roundedBorder)

                Text("Injected as KABAN_TOKEN into spawned CLI harnesses only when explicitly set. Leave blank to pass KABAN_URL only — Amy never leaks your owner token to spawned processes.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                HStack {
                    if model.hasSavedAgentToken {
                        Button("Clear Agent Token") {
                            agentTokenInput = ""
                            agentTokenEdited = false
                            model.clearStoredAgentToken()
                        }
                    }

                    Spacer()

                    saveButton
                }
            }
        }
        .formStyle(.grouped)
    }

    private var captureTab: some View {
        Form {
            Section("Personal Capture & Parked Inbox") {
                TextField("Personal Board", text: $draft.personalBoard)
                    .textFieldStyle(.roundedBorder)

                Toggle("Enable native macOS notifications", isOn: $draft.enableNotifications)

                Toggle("Use AI harness (amy-capture) to refine title & summary", isOn: $draft.useAIForCapture)
                Text("When disabled or offline, capture reliably lands cards using deterministic fallback summaries.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Section("Read-Only Slack Token (macOS Keychain)") {
                SecureField(
                    model.hasSavedSlackToken
                        ? "Slack token saved in Keychain / SLACK_TOKEN (enter to replace)"
                        : "Optional read-only Slack token (xoxp-/xoxb-)",
                    text: Binding(
                        get: { slackTokenInput },
                        set: {
                            slackTokenInput = $0
                            slackTokenEdited = true
                        }
                    )
                )
                .textFieldStyle(.roundedBorder)

                Text("Used strictly read-only for conversations.replies, conversations.history, and users.info. Never passed to spawned AI harnesses.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                HStack {
                    if model.hasSavedSlackToken {
                        Button("Clear Slack Token") {
                            slackTokenInput = ""
                            slackTokenEdited = false
                            model.clearStoredSlackToken()
                        }
                    }
                    Spacer()
                }
            }

            Section("Optional Linked Document Fetch Command") {
                TextField("Doc fetch CLI command (blank by default)", text: $draft.docFetchCommand)
                    .textFieldStyle(.roundedBorder)

                Text("Optional command to fetch Markdown from linked docs (e.g. Google Docs). Supports {url}, $AMY_DOC_URL, or stdin.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                HStack {
                    Spacer()
                    saveButton
                }
            }
        }
        .formStyle(.grouped)
    }

    private var workspaceTab: some View {
        Form {
            Section("Org Brain & Skills") {
                HStack {
                    TextField("Org Brain Folder", text: $draft.orgBrainPath)
                        .textFieldStyle(.roundedBorder)
                    Button("Choose…") {
                        pickFolder { path in
                            draft.orgBrainPath = path
                        }
                    }
                }

                HStack {
                    TextField("Skills Folder", text: $draft.skillsPath)
                        .textFieldStyle(.roundedBorder)
                    Button("Choose…") {
                        pickFolder { path in
                            draft.skillsPath = path
                        }
                    }
                }
            }

            Section("Auto-Discovered Skill Search Order") {
                let paths = draft.discoveredSkillSearchPaths()
                ForEach(paths, id: \.self) { path in
                    HStack {
                        Image(systemName: FileManager.default.fileExists(atPath: path) ? "checkmark.circle.fill" : "circle.dashed")
                            .foregroundStyle(FileManager.default.fileExists(atPath: path) ? .green : .secondary)
                            .font(.caption)
                        Text(path)
                            .font(.caption.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                HStack {
                    Spacer()
                    saveButton
                }
            }
        }
        .formStyle(.grouped)
    }

    private var harnessTab: some View {
        Form {
            Section("Default AI Harness") {
                Picker("Harness", selection: $draft.defaultHarness) {
                    ForEach(HarnessKind.allCases) { kind in
                        Text(kind.displayName).tag(kind)
                    }
                }

                TextField("Model override (optional)", text: $draft.harnessModel)
                    .textFieldStyle(.roundedBorder)

                TextField("Custom command template (when harness = command)", text: $draft.customCommandTemplate)
                    .textFieldStyle(.roundedBorder)
                Text("Use {prompt} placeholder or read stdin / $AMY_PROMPT.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Section("Optional External Q&A Connector") {
                TextField("External Q&A CLI command (blank by default)", text: $draft.externalQACommand)
                    .textFieldStyle(.roundedBorder)
                Text("Optional external Q&A CLI command (e.g. an internal knowledge base CLI). Keep blank when unused; supports {prompt} or stdin.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                HStack {
                    Spacer()
                    saveButton
                }
            }
        }
        .formStyle(.grouped)
    }

    private var saveButton: some View {
        Button("Save Settings") {
            let updatedToken = tokenEdited ? tokenInput : nil
            let updatedAgentToken = agentTokenEdited ? agentTokenInput : nil
            let updatedSlackToken = slackTokenEdited ? slackTokenInput : nil
            model.saveSettings(
                draft,
                newToken: updatedToken,
                newAgentToken: updatedAgentToken,
                newSlackToken: updatedSlackToken
            )
            tokenInput = ""
            tokenEdited = false
            agentTokenInput = ""
            agentTokenEdited = false
            slackTokenInput = ""
            slackTokenEdited = false
        }
        .buttonStyle(.borderedProminent)
    }

    private func runConnectionTest() {
        isTestingConnection = true
        connectionResult = nil
        let tokenToUse = tokenEdited ? tokenInput : nil
        Task {
            let result = await model.testConnection(
                baseURL: draft.kabanBaseURL,
                token: tokenToUse,
                actor: draft.defaultActor
            )
            connectionResult = result
            isTestingConnection = false
        }
    }

    private func pickFolder(_ apply: @escaping (String) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            apply(url.path)
        }
    }
}
