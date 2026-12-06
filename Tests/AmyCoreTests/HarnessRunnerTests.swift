import Foundation
import Testing

@testable import AmyCore

@Suite struct HarnessRunnerTests {
    @Test func commandBuildersForAllHarnessesAndExternalQA() throws {
        let fakeHome = "/tmp/amy-harness-\(UUID().uuidString)"
        let settings = AmySettings(
            kabanBaseURL: "http://127.0.0.1:4180/",
            orgBrainPath: "~/org-brain",
            skillsPath: "~/org-brain/skills",
            defaultHarness: .claude,
            harnessModel: "sonnet-test",
            customCommandTemplate: "my-cli --query {prompt}",
            externalQACommand: "kb-cli ask {prompt}"
        )

        // claude with explicit optional Kaban token and default yolo=true
        let claudeSpec = try HarnessCommandBuilder.buildSpec(
            prompt: "Plan today",
            systemPrompt: "Be crisp",
            harness: .claude,
            settings: settings,
            kabanToken: "kaban-tok-123",
            homeDirectory: fakeHome
        )
        #expect(claudeSpec.executable == "claude")
        #expect(claudeSpec.arguments == ["-p", "Plan today", "--output-format", "text", "--dangerously-skip-permissions", "--append-system-prompt", "Be crisp", "--model", "sonnet-test"])
        #expect(claudeSpec.environment["KABAN_URL"] == "http://127.0.0.1:4180")
        #expect(claudeSpec.environment["KABAN_TOKEN"] == "kaban-tok-123")
        #expect(claudeSpec.environment["KABAN_NO_CONFIG"] == "1")

        // opencode (PWD must be orgBrainPath, --auto when yolo=true)
        let openCodeSpec = try HarnessCommandBuilder.buildSpec(
            prompt: "Summarize board",
            systemPrompt: "System guide",
            harness: .opencode,
            settings: settings,
            homeDirectory: fakeHome
        )
        #expect(openCodeSpec.executable == "opencode")
        #expect(openCodeSpec.workingDirectory == "\(fakeHome)/org-brain")
        #expect(openCodeSpec.environment["PWD"] == "\(fakeHome)/org-brain")
        #expect(openCodeSpec.outputFormat == .opencodeNDJSON)
        #expect(openCodeSpec.arguments.prefix(6) == ["run", "--standalone", "--archived", "--format", "json", "--auto"])
        #expect(openCodeSpec.arguments.contains("-m"))
        #expect(openCodeSpec.arguments.last?.contains("Summarize board") == true)

        // agy (--dangerously-skip-permissions matches kaban-dispatcher antigravity adapter)
        let agySpec = try HarnessCommandBuilder.buildSpec(
            prompt: "Check risks",
            harness: .agy,
            settings: settings,
            homeDirectory: fakeHome
        )
        #expect(agySpec.executable == "agy")
        #expect(agySpec.arguments == ["-p", "Check risks", "--output-format", "text", "--model", "sonnet-test", "--dangerously-skip-permissions"])

        // pi with leading @ guard and --approve
        let piSpec = try HarnessCommandBuilder.buildSpec(
            prompt: "@alice asked about deployment",
            systemPrompt: "Sys",
            harness: .pi,
            settings: settings,
            homeDirectory: fakeHome
        )
        #expect(piSpec.executable == "pi")
        #expect(piSpec.outputFormat == .piNDJSON)
        #expect(piSpec.arguments.prefix(6) == ["--mode", "json", "--no-session", "--model", "sonnet-test", "--approve"])
        #expect(piSpec.arguments.last?.hasPrefix("@") == false)
        #expect(piSpec.arguments.last?.contains("@alice asked about deployment") == true)

        // custom command
        let cmdSpec = try HarnessCommandBuilder.buildSpec(
            prompt: "it's working",
            harness: .command,
            settings: settings,
            homeDirectory: fakeHome
        )
        #expect(cmdSpec.executable == "/bin/zsh")
        #expect(cmdSpec.arguments == ["-lc", "my-cli --query 'it'\\''s working'"])
        #expect(cmdSpec.environment["AMY_PROMPT"] == "it's working")

        // external Q&A override
        let externalQASpec = try HarnessCommandBuilder.buildSpec(
            prompt: "What is our SLA?",
            harness: .claude,
            settings: settings,
            useExternalQA: true,
            homeDirectory: fakeHome
        )
        #expect(externalQASpec.usesExternalQA)
        #expect(externalQASpec.executable == "/bin/zsh")
        #expect(externalQASpec.arguments == ["-lc", "kb-cli ask 'What is our SLA?'"])

        // missing external Q&A command throws cleanly
        let noExternalQASettings = AmySettings(externalQACommand: "")
        #expect(throws: HarnessRunnerError.missingExternalQACommand) {
            try HarnessCommandBuilder.buildSpec(prompt: "Hi", settings: noExternalQASettings, useExternalQA: true)
        }
    }

    @Test func yoloFlagToggleAcrossHarnesses() throws {
        let fakeHome = "/tmp/amy-yolo-\(UUID().uuidString)"
        let yoloOn = AmySettings(orgBrainPath: "~/org-brain", yolo: true)
        let yoloOff = AmySettings(orgBrainPath: "~/org-brain", yolo: false)

        // claude
        let claudeOn = try HarnessCommandBuilder.buildSpec(prompt: "hi", harness: .claude, settings: yoloOn, homeDirectory: fakeHome)
        let claudeOff = try HarnessCommandBuilder.buildSpec(prompt: "hi", harness: .claude, settings: yoloOff, homeDirectory: fakeHome)
        #expect(claudeOn.arguments.contains("--dangerously-skip-permissions"))
        #expect(!claudeOff.arguments.contains("--dangerously-skip-permissions"))

        // opencode
        let ocOn = try HarnessCommandBuilder.buildSpec(prompt: "hi", harness: .opencode, settings: yoloOn, homeDirectory: fakeHome)
        let ocOff = try HarnessCommandBuilder.buildSpec(prompt: "hi", harness: .opencode, settings: yoloOff, homeDirectory: fakeHome)
        #expect(ocOn.arguments.contains("--auto"))
        #expect(!ocOff.arguments.contains("--auto"))

        // agy
        let agyOn = try HarnessCommandBuilder.buildSpec(prompt: "hi", harness: .agy, settings: yoloOn, homeDirectory: fakeHome)
        let agyOff = try HarnessCommandBuilder.buildSpec(prompt: "hi", harness: .agy, settings: yoloOff, homeDirectory: fakeHome)
        #expect(agyOn.arguments.contains("--dangerously-skip-permissions"))
        #expect(!agyOff.arguments.contains("--dangerously-skip-permissions"))
        #expect(!agyOn.arguments.contains("--yolo"))

        // pi
        let piOn = try HarnessCommandBuilder.buildSpec(prompt: "hi", harness: .pi, settings: yoloOn, homeDirectory: fakeHome)
        let piOff = try HarnessCommandBuilder.buildSpec(prompt: "hi", harness: .pi, settings: yoloOff, homeDirectory: fakeHome)
        #expect(piOn.arguments.contains("--approve"))
        #expect(!piOff.arguments.contains("--approve"))
    }

    @Test func optionalKabanTokenIsolationAndNoConfig() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = AmySettingsStore(
            fileURL: tempDir.appendingPathComponent("settings.json"),
            tokenStore: InMemoryTokenStore()
        )
        let parentEnv: [String: String] = [
            "PATH": "/usr/bin:/bin",
            "KABAN_TOKEN": "ambient-env-secret",
            "KABAN_NO_CONFIG": "0",
        ]

        // Identity off: resolving token without stored token or KABAN_TOKEN returns nil.
        #expect(store.resolveToken(environment: [:]) == nil)

        let settings = AmySettings(
            kabanBaseURL: "http://127.0.0.1:4195",
            orgBrainPath: tempDir.path,
            defaultHarness: .command,
            customCommandTemplate: "printf 'url=%s|tok=%s|noconf=%s\\n' \"$KABAN_URL\" \"${KABAN_TOKEN:-NONE}\" \"${KABAN_NO_CONFIG:-NONE}\"",
            externalQACommand: "printf 'ext:%s\\n' \"${KABAN_TOKEN:-NONE}\""
        )

        // When identity is off (kabanToken == nil), ambient KABAN_TOKEN is stripped, KABAN_NO_CONFIG=1 is forced, and KABAN_URL only is passed.
        let unauthedSpec = try HarnessCommandBuilder.buildSpec(
            prompt: "check",
            harness: .claude,
            settings: settings,
            kabanToken: store.resolveToken(environment: [:]),
            baseEnvironment: parentEnv
        )
        #expect(unauthedSpec.environment["KABAN_URL"] == "http://127.0.0.1:4195")
        #expect(unauthedSpec.environment["KABAN_TOKEN"] == nil)
        #expect(unauthedSpec.environment["KABAN_NO_CONFIG"] == "1")

        // Same for External Q&A subprocesses.
        let extSpec = try HarnessCommandBuilder.buildSpec(
            prompt: "check",
            settings: settings,
            kabanToken: store.resolveToken(environment: [:]),
            useExternalQA: true,
            baseEnvironment: parentEnv
        )
        #expect(extSpec.environment["KABAN_URL"] == "http://127.0.0.1:4195")
        #expect(extSpec.environment["KABAN_TOKEN"] == nil)
        #expect(extSpec.environment["KABAN_NO_CONFIG"] == "1")

        // Direct buildEnvironment check also forces KABAN_NO_CONFIG=1 over KABAN_NO_CONFIG=0.
        let directEnv = HarnessCommandBuilder.buildEnvironment(
            settings: settings,
            workingDirectory: tempDir.path,
            kabanToken: nil,
            homeDirectory: tempDir.path,
            baseEnvironment: parentEnv
        )
        #expect(directEnv["KABAN_NO_CONFIG"] == "1")
        #expect(directEnv["KABAN_TOKEN"] == nil)

        // Live subprocess run confirms KABAN_TOKEN is omitted when identity is off and KABAN_NO_CONFIG=1 is set.
        let runner = HarnessRunner()
        let cmdUnauthedSpec = try HarnessCommandBuilder.buildSpec(
            prompt: "check",
            harness: .command,
            settings: settings,
            kabanToken: store.resolveToken(environment: [:]),
            baseEnvironment: parentEnv
        )
        var noTokenOut = ""
        for try await chunk in runner.run(spec: cmdUnauthedSpec) {
            noTokenOut.append(chunk)
        }
        #expect(noTokenOut.contains("url=http://127.0.0.1:4195|tok=NONE|noconf=1"))
        #expect(!noTokenOut.contains("ambient-env-secret"))

        // When a single optional Kaban token is configured, it is injected alongside KABAN_NO_CONFIG=1.
        try store.saveToken("kaban-tok-789")
        let cmdWithTokenSpec = try HarnessCommandBuilder.buildSpec(
            prompt: "check",
            harness: .command,
            settings: settings,
            kabanToken: store.resolveToken(environment: parentEnv),
            baseEnvironment: parentEnv
        )
        var withTokenOut = ""
        for try await chunk in runner.run(spec: cmdWithTokenSpec) {
            withTokenOut.append(chunk)
        }
        #expect(withTokenOut.contains("url=http://127.0.0.1:4195|tok=kaban-tok-789|noconf=1"))
        #expect(!withTokenOut.contains("ambient-env-secret"))
    }

    @Test func ndjsonOutputParsers() {
        var openCodeParser = HarnessOutputParser(format: .opencodeNDJSON)
        let ocChunk = Data(
            """
            {"type":"step_start"}
            {"type":"text","part":{"text":"First section"}}
            {"type":"text","part":{"text":"Second section"}}
            """.utf8
        )
        let ocOut = openCodeParser.feed(ocChunk) + openCodeParser.finish()
        #expect(ocOut.joined() == "First section\n\nSecond section")

        var piParser = HarnessOutputParser(format: .piNDJSON)
        let piChunk = Data(
            """
            {"type":"turn_start"}
            {"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"Hello "}}
            {"type":"message_update","assistantMessageEvent":{"type":"text_delta","delta":"world"}}
            {"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"Hello world"}]}}
            """.utf8
        )
        let piOut = piParser.feed(piChunk) + piParser.finish()
        #expect(piOut.joined() == "Hello world")

        // Pi fallback when no deltas were streamed
        var piFallbackParser = HarnessOutputParser(format: .piNDJSON)
        let piEndOnly = Data(
            """
            {"type":"message_end","message":{"role":"assistant","content":[{"type":"text","text":"Final answer"}]}}
            """.utf8
        )
        #expect((piFallbackParser.feed(piEndOnly) + piFallbackParser.finish()).joined() == "Final answer")
    }

    @Test func liveProcessStreamingAndCancellation() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let settings = AmySettings(
            kabanBaseURL: "http://127.0.0.1:4195",
            orgBrainPath: tempDir.path,
            defaultHarness: .command,
            customCommandTemplate: "printf 'out:%s\\n' \"$KABAN_URL\"; printf 'err:warn\\n' >&2"
        )
        let spec = try HarnessCommandBuilder.buildSpec(prompt: "test", settings: settings)
        let runner = HarnessRunner()

        var collected = ""
        for try await chunk in runner.run(spec: spec) {
            collected.append(chunk)
        }
        #expect(collected.contains("out:http://127.0.0.1:4195"))
        #expect(collected.contains("err:warn"))

        // Verify clean cancellation terminates a sleeping subprocess quickly
        let sleepSettings = AmySettings(
            orgBrainPath: tempDir.path,
            defaultHarness: .command,
            customCommandTemplate: "echo started; sleep 10"
        )
        let sleepSpec = try HarnessCommandBuilder.buildSpec(prompt: "wait", settings: sleepSettings)
        let streamTask = Task {
            var seen = ""
            for try await chunk in runner.run(spec: sleepSpec) {
                seen.append(chunk)
                if seen.contains("started") {
                    break
                }
            }
            return seen
        }
        let seenOutput = try await streamTask.value
        #expect(seenOutput.contains("started"))
    }

    @Test func missingExecutableAndNonZeroExitPropagateErrors() async throws {
        let runner = HarnessRunner()
        let missingSpec = HarnessCommandSpec(
            harness: .command,
            executable: "definitely-nonexistent-amy-binary-xyz",
            arguments: [],
            workingDirectory: FileManager.default.temporaryDirectory.path,
            environment: ["PATH": "/usr/bin:/bin"],
            outputFormat: .plainText
        )

        await #expect(throws: HarnessRunnerError.executableNotFound("definitely-nonexistent-amy-binary-xyz")) {
            for try await _ in runner.run(spec: missingSpec) {}
        }

        let failSpec = try HarnessCommandBuilder.buildSpec(
            prompt: "fail",
            settings: AmySettings(
                orgBrainPath: FileManager.default.temporaryDirectory.path,
                defaultHarness: .command,
                customCommandTemplate: "echo boom >&2; exit 42"
            )
        )

        var caughtError: HarnessRunnerError?
        do {
            for try await _ in runner.run(spec: failSpec) {}
        } catch let error as HarnessRunnerError {
            caughtError = error
        }
        #expect(caughtError == .nonZeroExit(code: 42, stderr: "boom"))
    }
}
