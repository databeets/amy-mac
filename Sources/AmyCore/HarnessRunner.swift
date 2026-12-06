import Foundation
import Synchronization

public enum HarnessOutputFormat: String, Equatable, Sendable {
    case plainText
    case opencodeNDJSON
    case piNDJSON
}

public struct HarnessCommandSpec: Equatable, Sendable {
    public let harness: HarnessKind
    public let usesExternalQA: Bool
    public let executable: String
    public let arguments: [String]
    public let workingDirectory: String
    public let environment: [String: String]
    public let outputFormat: HarnessOutputFormat
    public let standardInputText: String?

    public init(
        harness: HarnessKind,
        usesExternalQA: Bool = false,
        executable: String,
        arguments: [String],
        workingDirectory: String,
        environment: [String: String],
        outputFormat: HarnessOutputFormat,
        standardInputText: String? = nil
    ) {
        self.harness = harness
        self.usesExternalQA = usesExternalQA
        self.executable = executable
        self.arguments = arguments
        self.workingDirectory = workingDirectory
        self.environment = environment
        self.outputFormat = outputFormat
        self.standardInputText = standardInputText
    }
}

public enum HarnessRunnerError: Error, Equatable, Sendable, LocalizedError {
    case emptyPrompt
    case missingCommandTemplate
    case missingExternalQACommand
    case executableNotFound(String)
    case launchFailed(String)
    case nonZeroExit(code: Int32, stderr: String)

    public var errorDescription: String? {
        switch self {
        case .emptyPrompt:
            "Prompt cannot be empty."
        case .missingCommandTemplate:
            "Custom command template is not configured in Settings."
        case .missingExternalQACommand:
            "External Q&A command is not configured in Settings."
        case .executableNotFound(let binary):
            "Could not find executable '\(binary)' on PATH."
        case .launchFailed(let message):
            "Failed to start harness process: \(message)"
        case .nonZeroExit(let code, let stderr):
            if stderr.isEmpty {
                "Process exited with status \(code)."
            } else {
                "Process exited with status \(code): \(stderr)"
            }
        }
    }
}

public enum HarnessCommandBuilder {
    private static let inheritedEnvKeys: Set<String> = [
        "HOME", "USER", "LOGNAME", "SHELL", "LANG", "TMPDIR", "TERM",
        "COLORTERM", "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME",
    ]

    public static func buildSpec(
        prompt: String,
        systemPrompt: String? = nil,
        harness: HarnessKind? = nil,
        settings: AmySettings,
        kabanToken: String? = nil,
        useExternalQA: Bool = false,
        homeDirectory: String = NSHomeDirectory(),
        baseEnvironment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> HarnessCommandSpec {
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty else {
            throw HarnessRunnerError.emptyPrompt
        }

        let workdir = settings.resolvedOrgBrainPath(homeDirectory: homeDirectory)
        let selectedHarness = harness ?? settings.defaultHarness
        let trimmedSystem = systemPrompt?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveSystem = (trimmedSystem?.isEmpty == false) ? trimmedSystem : nil
        let trimmedModel = settings.harnessModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveModel = trimmedModel.isEmpty ? nil : trimmedModel

        var env = buildEnvironment(
            settings: settings,
            workingDirectory: workdir,
            kabanToken: kabanToken,
            homeDirectory: homeDirectory,
            baseEnvironment: baseEnvironment
        )

        if useExternalQA {
            let externalQATemplate = settings.externalQACommand.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !externalQATemplate.isEmpty else {
                throw HarnessRunnerError.missingExternalQACommand
            }
            let (shellCommand, stdinText) = buildShellTemplateInvocation(
                template: externalQATemplate,
                prompt: trimmedPrompt,
                systemPrompt: effectiveSystem
            )
            env["AMY_PROMPT"] = trimmedPrompt
            if let effectiveSystem {
                env["AMY_SYSTEM_PROMPT"] = effectiveSystem
            }
            return HarnessCommandSpec(
                harness: selectedHarness,
                usesExternalQA: true,
                executable: "/bin/zsh",
                arguments: ["-lc", shellCommand],
                workingDirectory: workdir,
                environment: env,
                outputFormat: .plainText,
                standardInputText: stdinText
            )
        }

        switch selectedHarness {
        case .claude:
            var args = ["-p", trimmedPrompt, "--output-format", "text"]
            if settings.yolo {
                args.append("--dangerously-skip-permissions")
            }
            if let effectiveSystem {
                args.append(contentsOf: ["--append-system-prompt", effectiveSystem])
            }
            if let effectiveModel {
                args.append(contentsOf: ["--model", effectiveModel])
            }
            return HarnessCommandSpec(
                harness: .claude,
                executable: "claude",
                arguments: args,
                workingDirectory: workdir,
                environment: env,
                outputFormat: .plainText
            )

        case .opencode:
            let combinedPrompt = combineSystemAndPrompt(systemPrompt: effectiveSystem, prompt: trimmedPrompt)
            var args = ["run", "--standalone", "--archived", "--format", "json"]
            if settings.yolo {
                args.append("--auto")
            }
            if let effectiveModel {
                args.append(contentsOf: ["-m", effectiveModel])
            }
            args.append(contentsOf: ["--", combinedPrompt])
            return HarnessCommandSpec(
                harness: .opencode,
                executable: "opencode",
                arguments: args,
                workingDirectory: workdir,
                environment: env,
                outputFormat: .opencodeNDJSON
            )

        case .agy:
            let combinedPrompt = combineSystemAndPrompt(systemPrompt: effectiveSystem, prompt: trimmedPrompt)
            var args = ["-p", combinedPrompt, "--output-format", "text"]
            if let effectiveModel {
                args.append(contentsOf: ["--model", effectiveModel])
            }
            if settings.yolo {
                args.append("--dangerously-skip-permissions")
            }
            return HarnessCommandSpec(
                harness: .agy,
                executable: "agy",
                arguments: args,
                workingDirectory: workdir,
                environment: env,
                outputFormat: .plainText
            )

        case .pi:
            let guardedPrompt = guardPiLeadingAt(trimmedPrompt)
            var args = ["--mode", "json", "--no-session"]
            if let effectiveModel {
                args.append(contentsOf: ["--model", effectiveModel])
            }
            if settings.yolo {
                args.append("--approve")
            }
            if let effectiveSystem {
                args.append(contentsOf: ["--append-system-prompt", effectiveSystem])
            }
            args.append(contentsOf: ["--", guardedPrompt])
            return HarnessCommandSpec(
                harness: .pi,
                executable: "pi",
                arguments: args,
                workingDirectory: workdir,
                environment: env,
                outputFormat: .piNDJSON
            )

        case .command:
            let template = settings.customCommandTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !template.isEmpty else {
                throw HarnessRunnerError.missingCommandTemplate
            }
            let (shellCommand, stdinText) = buildShellTemplateInvocation(
                template: template,
                prompt: trimmedPrompt,
                systemPrompt: effectiveSystem
            )
            env["AMY_PROMPT"] = trimmedPrompt
            if let effectiveSystem {
                env["AMY_SYSTEM_PROMPT"] = effectiveSystem
            }
            return HarnessCommandSpec(
                harness: .command,
                executable: "/bin/zsh",
                arguments: ["-lc", shellCommand],
                workingDirectory: workdir,
                environment: env,
                outputFormat: .plainText,
                standardInputText: stdinText
            )
        }
    }

    /// Guards leading `@` in `pi` positional prompts so Pi never mistakes text for `@file` inclusion.
    public static func guardPiLeadingAt(_ prompt: String) -> String {
        if prompt.hasPrefix("@") {
            return "Prompt:\n\n\(prompt)"
        }
        return prompt
    }

    public static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func combineSystemAndPrompt(systemPrompt: String?, prompt: String) -> String {
        guard let systemPrompt, !systemPrompt.isEmpty else {
            return prompt
        }
        return "\(systemPrompt)\n\n---\n\n\(prompt)"
    }

    static func buildShellTemplateInvocation(
        template: String,
        prompt: String,
        systemPrompt: String?
    ) -> (command: String, stdinText: String?) {
        var expanded = template
        let hasPromptPlaceholder = expanded.contains("{prompt}")
        if hasPromptPlaceholder {
            expanded = expanded.replacingOccurrences(of: "{prompt}", with: shellQuote(prompt))
        }
        if expanded.contains("{system_prompt}") {
            expanded = expanded.replacingOccurrences(
                of: "{system_prompt}",
                with: shellQuote(systemPrompt ?? "")
            )
        }
        return (expanded, hasPromptPlaceholder ? nil : prompt + "\n")
    }

    static func buildEnvironment(
        settings: AmySettings,
        workingDirectory: String,
        kabanToken: String? = nil,
        homeDirectory: String,
        baseEnvironment: [String: String]
    ) -> [String: String] {
        var env: [String: String] = [:]
        for (key, value) in baseEnvironment {
            if inheritedEnvKeys.contains(key) || key.hasPrefix("LC_") {
                env[key] = value
            }
        }
        env["HOME"] = env["HOME"] ?? homeDirectory
        env["PATH"] = augmentedPATH(existing: baseEnvironment["PATH"], homeDirectory: homeDirectory)
        env["PWD"] = workingDirectory
        env["AMY_ORG_BRAIN"] = workingDirectory
        env["KABAN_URL"] = settings.normalizedKabanBaseURL
        // Isolate spawned CLI harnesses from ~/.config/databeets/kaban.toml and Keychain lookups inside child CLIs.
        env["KABAN_NO_CONFIG"] = "1"
        // Pass KABAN_TOKEN only when a Kaban token is configured; omit when identity is off.
        if let token = kabanToken?.trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty {
            env["KABAN_TOKEN"] = token
        }
        return env
    }

    static func augmentedPATH(existing: String?, homeDirectory: String) -> String {
        let extra = [
            "\(homeDirectory)/.local/bin",
            "\(homeDirectory)/.npm-global/bin",
            "\(homeDirectory)/.cargo/bin",
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin",
        ]
        var parts: [String] = []
        var seen = Set<String>()
        let all = (existing?.split(separator: ":").map(String.init) ?? []) + extra
        for entry in all where !entry.isEmpty {
            if seen.insert(entry).inserted {
                parts.append(entry)
            }
        }
        return parts.joined(separator: ":")
    }
}

// MARK: - Incremental Stream Parser

/// Converts raw stdout chunks into displayable text fragments according to `HarnessOutputFormat`.
public struct HarnessOutputParser: Sendable {
    public let format: HarnessOutputFormat
    private var lineBuffer = Data()
    private var sawPiDelta = false
    private var emittedOpenCodeSegment = false
    public private(set) var capturedErrors: [String] = []

    public init(format: HarnessOutputFormat) {
        self.format = format
    }

    public mutating func feed(_ chunk: Data) -> [String] {
        switch format {
        case .plainText:
            let text = String(decoding: chunk, as: UTF8.self)
            return text.isEmpty ? [] : [text]

        case .opencodeNDJSON, .piNDJSON:
            lineBuffer.append(chunk)
            var outputs: [String] = []
            while let newlineIndex = lineBuffer.firstIndex(of: 0x0A) {
                let lineData = lineBuffer[..<newlineIndex]
                lineBuffer.removeSubrange(...newlineIndex)
                let line = String(decoding: lineData, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !line.isEmpty, let parsed = parseNDJSONLine(line) {
                    outputs.append(parsed)
                }
            }
            return outputs
        }
    }

    public mutating func finish() -> [String] {
        guard !lineBuffer.isEmpty else { return [] }
        let trailing = String(decoding: lineBuffer, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        lineBuffer.removeAll()
        guard !trailing.isEmpty else { return [] }
        switch format {
        case .plainText:
            return [trailing]
        case .opencodeNDJSON, .piNDJSON:
            if let parsed = parseNDJSONLine(trailing) {
                return [parsed]
            }
            return []
        }
    }

    private mutating func parseNDJSONLine(_ line: String) -> String? {
        guard line.hasPrefix("{"),
            let data = line.data(using: .utf8),
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else {
            return format == .plainText ? line : nil
        }

        switch format {
        case .plainText:
            return line

        case .opencodeNDJSON:
            guard let type = object["type"] as? String else { return nil }
            if type == "text",
                let part = object["part"] as? [String: Any],
                let text = part["text"] as? String,
                !text.isEmpty
            {
                let prefix = emittedOpenCodeSegment ? "\n\n" : ""
                emittedOpenCodeSegment = true
                return prefix + text
            }
            if type == "error" {
                let message = extractOpenCodeError(object)
                if !message.isEmpty {
                    capturedErrors.append(message)
                }
            }
            return nil

        case .piNDJSON:
            guard let type = object["type"] as? String else { return nil }
            if type == "message_update",
                let assistantEvent = object["assistantMessageEvent"] as? [String: Any],
                let subType = assistantEvent["type"] as? String,
                subType == "text_delta",
                let delta = assistantEvent["delta"] as? String,
                !delta.isEmpty
            {
                sawPiDelta = true
                return delta
            }
            if type == "message_end",
                let message = object["message"] as? [String: Any],
                (message["role"] as? String) == "assistant"
            {
                if let errorMessage = message["errorMessage"] as? String,
                    !errorMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                {
                    capturedErrors.append(errorMessage.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                defer { sawPiDelta = false }
                if !sawPiDelta {
                    let texts = extractPiAssistantTexts(message)
                    if !texts.isEmpty {
                        return texts.joined(separator: "\n\n")
                    }
                }
            }
            return nil
        }
    }

    private func extractOpenCodeError(_ object: [String: Any]) -> String {
        if let err = object["error"] as? [String: Any] {
            if let message = err["message"] as? String, !message.isEmpty { return message }
            if let data = err["data"] as? [String: Any], let msg = data["message"] as? String, !msg.isEmpty {
                return msg
            }
        }
        if let err = object["error"] as? String, !err.isEmpty { return err }
        if let message = object["message"] as? String, !message.isEmpty { return message }
        return ""
    }

    private func extractPiAssistantTexts(_ message: [String: Any]) -> [String] {
        if let content = message["content"] as? [[String: Any]] {
            return content.compactMap { part in
                guard (part["type"] as? String) == "text",
                    let text = part["text"] as? String,
                    !text.isEmpty
                else {
                    return nil
                }
                return text
            }
        }
        if let content = message["content"] as? String, !content.isEmpty {
            return [content]
        }
        return []
    }
}

// MARK: - Process Execution

/// Executes `HarnessCommandSpec` via `Foundation.Process` with live stdout/stderr streaming and cancellation.
public final class HarnessRunner: Sendable {
    public init() {}

    public func run(spec: HarnessCommandSpec) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { continuation in
            let runnerState = ProcessStreamState(
                format: spec.outputFormat,
                continuation: continuation
            )

            guard let resolvedPath = Self.resolveExecutable(spec.executable, pathEnv: spec.environment["PATH"]) else {
                continuation.finish(throwing: HarnessRunnerError.executableNotFound(spec.executable))
                return
            }

            let process = Process()
            process.executableURL = URL(fileURLWithPath: resolvedPath)
            process.arguments = spec.arguments
            process.environment = spec.environment

            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: spec.workingDirectory, isDirectory: &isDir), isDir.boolValue {
                process.currentDirectoryURL = URL(fileURLWithPath: spec.workingDirectory, isDirectory: true)
            } else {
                process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
            }

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            var stdinPipe: Pipe?
            if spec.standardInputText != nil {
                let pipe = Pipe()
                process.standardInput = pipe
                stdinPipe = pipe
            }

            let stdoutHandle = stdoutPipe.fileHandleForReading
            let stderrHandle = stderrPipe.fileHandleForReading

            stdoutHandle.readabilityHandler = { handle in
                let data = handle.availableData
                runnerState.handleStdout(data, handle: handle)
            }

            stderrHandle.readabilityHandler = { handle in
                let data = handle.availableData
                runnerState.handleStderr(data, handle: handle)
            }

            process.terminationHandler = { proc in
                runnerState.handleTermination(
                    status: proc.terminationStatus,
                    stdoutHandle: stdoutHandle,
                    stderrHandle: stderrHandle
                )
            }

            continuation.onTermination = { @Sendable _ in
                runnerState.cancel()
                if process.isRunning {
                    process.terminate()
                }
            }

            do {
                try process.run()
                if let stdinText = spec.standardInputText, let stdinPipe {
                    let writeHandle = stdinPipe.fileHandleForWriting
                    if let data = stdinText.data(using: .utf8) {
                        try? writeHandle.write(contentsOf: data)
                    }
                    try? writeHandle.close()
                }
            } catch {
                stdoutHandle.readabilityHandler = nil
                stderrHandle.readabilityHandler = nil
                continuation.finish(throwing: HarnessRunnerError.launchFailed(error.localizedDescription))
            }
        }
    }

    public static func resolveExecutable(
        _ name: String,
        pathEnv: String?,
        fileManager: FileManager = .default
    ) -> String? {
        if name.contains("/") {
            return fileManager.isExecutableFile(atPath: name) ? name : nil
        }
        let searchEntries = (pathEnv ?? "").split(separator: ":").map(String.init)
        for directory in searchEntries where !directory.isEmpty {
            let candidate = URL(fileURLWithPath: directory, isDirectory: true)
                .appendingPathComponent(name, isDirectory: false)
                .path
            if fileManager.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }
}

private final class ProcessStreamState: @unchecked Sendable {
    private struct Inner {
        var parser: HarnessOutputParser
        var stderrChunks: [String] = []
        var stderrBytes = 0
        var terminated = false
        var cancelled = false
    }

    private let maxBufferedStderrBytes = 65_536
    private let state: Mutex<Inner>
    private let continuation: AsyncThrowingStream<String, any Error>.Continuation

    init(format: HarnessOutputFormat, continuation: AsyncThrowingStream<String, any Error>.Continuation) {
        self.state = Mutex(Inner(parser: HarnessOutputParser(format: format)))
        self.continuation = continuation
    }

    func cancel() {
        state.withLock { inner in
            inner.cancelled = true
        }
    }

    func handleStdout(_ data: Data, handle: FileHandle) {
        if data.isEmpty {
            handle.readabilityHandler = nil
            return
        }
        let chunks = state.withLock { inner -> [String] in
            guard !inner.cancelled, !inner.terminated else { return [] }
            return inner.parser.feed(data)
        }
        for chunk in chunks {
            continuation.yield(chunk)
        }
    }

    func handleStderr(_ data: Data, handle: FileHandle) {
        if data.isEmpty {
            handle.readabilityHandler = nil
            return
        }
        let text = String(decoding: data, as: UTF8.self)
        let shouldYield: Bool = state.withLock { inner in
            guard !inner.cancelled, !inner.terminated else { return false }
            if inner.stderrBytes < maxBufferedStderrBytes {
                inner.stderrChunks.append(text)
                inner.stderrBytes += data.count
            }
            return inner.parser.format == .plainText
        }
        if shouldYield && !text.isEmpty {
            continuation.yield(text)
        }
    }

    func handleTermination(status: Int32, stdoutHandle: FileHandle, stderrHandle: FileHandle) {
        stdoutHandle.readabilityHandler = nil
        stderrHandle.readabilityHandler = nil

        let remainingStdout = stdoutHandle.readDataToEndOfFile()
        let remainingStderr = stderrHandle.readDataToEndOfFile()

        let result: (chunks: [String], cancelled: Bool, stderr: String, parserErrors: [String], format: HarnessOutputFormat) = state.withLock { inner in
            if inner.terminated {
                return ([], true, "", [], inner.parser.format)
            }
            inner.terminated = true
            var out: [String] = []
            if !remainingStdout.isEmpty {
                out.append(contentsOf: inner.parser.feed(remainingStdout))
            }
            out.append(contentsOf: inner.parser.finish())

            if !remainingStderr.isEmpty {
                let errText = String(decoding: remainingStderr, as: UTF8.self)
                if inner.stderrBytes < maxBufferedStderrBytes {
                    inner.stderrChunks.append(errText)
                    inner.stderrBytes += remainingStderr.count
                }
                if inner.parser.format == .plainText && !errText.isEmpty && !inner.cancelled {
                    out.append(errText)
                }
            }

            let joinedStderr = inner.stderrChunks.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            return (out, inner.cancelled, joinedStderr, inner.parser.capturedErrors, inner.parser.format)
        }

        if result.cancelled {
            continuation.finish()
            return
        }

        for chunk in result.chunks {
            continuation.yield(chunk)
        }

        if status == 0 {
            if !result.parserErrors.isEmpty {
                continuation.finish(
                    throwing: HarnessRunnerError.nonZeroExit(
                        code: status,
                        stderr: result.parserErrors.joined(separator: "; ")
                    )
                )
            } else {
                continuation.finish()
            }
        } else {
            let errorDetail = result.stderr.isEmpty
                ? result.parserErrors.joined(separator: "; ")
                : result.stderr
            continuation.finish(throwing: HarnessRunnerError.nonZeroExit(code: status, stderr: errorDetail))
        }
    }
}
