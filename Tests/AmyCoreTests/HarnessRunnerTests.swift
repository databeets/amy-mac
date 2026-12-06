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

        // claude with explicit scoped agent token
        let claudeSpec = try HarnessCommandBuilder.buildSpec(
            prompt: "Plan today",
            systemPrompt: "Be crisp",
            harness: .claude,
            settings: settings,
            agentKabanToken: "agent-scoped-tok",
            homeDirectory: fakeHome
        )
        #expect(claudeSpec.executable == "claude")
        #expect(claudeSpec.arguments == ["-p", "Plan today", "--output-format", "text", "--append-system-prompt", "Be crisp", "--model", "sonnet-test"])
        #expect(claudeSpec.environment["KABAN_URL"] == "http://127.0.0.1:4180")
        #expect(claudeSpec.environment["KABAN_TOKEN"] == "agent-scoped-tok")
        #expect(claudeSpec.environment["KABAN_NO_CONFIG"] == "1")

        // opencode (PWD must be orgBrainPath)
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
        #expect(openCodeSpec.arguments.prefix(5) == ["run", "--standalone", "--archived", "--format", "json"])
        #expect(openCodeSpec.arguments.contains("-m"))
        #expect(openCodeSpec.arguments.last?.contains("Summarize board") == true)

        // agy
        let agySpec = try HarnessCommandBuilder.buildSpec(
            prompt: "Check risks",
            harness: .agy,
            settings: settings,
            homeDirectory: fakeHome
        )
        #expect(agySpec.executable == "agy")
        #expect(agySpec.arguments == ["-p", "Check risks", "--output-format", "text", "--model", "sonnet-test"])

        // pi with leading @ guard
        let piSpec = try HarnessCommandBuilder.buildSpec(
            prompt: "@alice asked about deployment",
            systemPrompt: "Sys",
            harness: .pi,
            settings: settings,
            homeDirectory: fakeHome
        )
        #expect(piSpec.executable == "pi")
        #expect(piSpec.outputFormat == .piNDJSON)
        #expect(piSpec.arguments.prefix(3) == ["--mode", "json", "--no-session"])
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

    @Test func ownerTokenNeverLeakedToSpawnedProcesses() async throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = AmySettingsStore(
            fileURL: tempDir.appendingPathComponent("settings.json"),
            tokenStore: InMemoryTokenStore(initialToken: "owner-keychain-secret"),
            agentTokenStore: InMemoryTokenStore()
        )
        let parentEnv: [String: String] = [
            "PATH": "/usr/bin:/bin",
            "KABAN_TOKEN": "owner-env-secret",
            "KABAN_AGENT_TOKEN": "ambient-agent-secret",
            "KABAN_NO_CONFIG": "0",
        ]

        // Resolving agent token without dedicated config returns nil even when owner token is set.
        #expect(store.resolveToken(environment: parentEnv) == "owner-keychain-secret")
        #expect(store.resolveAgentToken(environment: ["KABAN_TOKEN": "owner-env-secret"]) == nil)

        let settings = AmySettings(
            kabanBaseURL: "http://127.0.0.1:4195",
            orgBrainPath: tempDir.path,
            defaultHarness: .command,
            customCommandTemplate: "printf 'url=%s|tok=%s|noconf=%s\\n' \"$KABAN_URL\" \"${KABAN_TOKEN:-NONE}\" \"${KABAN_NO_CONFIG:-NONE}\"",
            externalQACommand: "printf 'ext:%s\\n' \"${KABAN_TOKEN:-NONE}\""
        )

        // When no agent token is configured, baseEnvironment's KABAN_TOKEN is stripped, KABAN_NO_CONFIG=1 is forced, and KABAN_URL only is passed.
        let unauthedSpec = try HarnessCommandBuilder.buildSpec(
            prompt: "check",
            harness: .claude,
            settings: settings,
            agentKabanToken: store.resolveAgentToken(environment: ["KABAN_TOKEN": "owner-env-secret"]),
            baseEnvironment: parentEnv
        )
        #expect(unauthedSpec.environment["KABAN_URL"] == "http://127.0.0.1:4195")
        #expect(unauthedSpec.environment["KABAN_TOKEN"] == nil)
        #expect(unauthedSpec.environment["KABAN_AGENT_TOKEN"] == nil)
        #expect(unauthedSpec.environment["KABAN_NO_CONFIG"] == "1")

        // Same for External Q&A subprocesses.
        let extSpec = try HarnessCommandBuilder.buildSpec(
            prompt: "check",
            settings: settings,
            agentKabanToken: store.resolveAgentToken(environment: ["KABAN_TOKEN": "owner-env-secret"]),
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
            agentKabanToken: nil,
            homeDirectory: tempDir.path,
            baseEnvironment: parentEnv
        )
        #expect(directEnv["KABAN_NO_CONFIG"] == "1")

        // Live subprocess run confirms owner token is never visible inside spawned process and KABAN_NO_CONFIG=1 is set.
        let runner = HarnessRunner()
        let cmdNoAgentSpec = try HarnessCommandBuilder.buildSpec(
            prompt: "check",
            harness: .command,
            settings: settings,
            agentKabanToken: store.resolveAgentToken(environment: ["KABAN_TOKEN": "owner-env-secret"]),
            baseEnvironment: parentEnv
        )
        var noAgentOut = ""
        for try await chunk in runner.run(spec: cmdNoAgentSpec) {
            noAgentOut.append(chunk)
        }
        #expect(noAgentOut.contains("url=http://127.0.0.1:4195|tok=NONE|noconf=1"))
        #expect(!noAgentOut.contains("owner-keychain-secret"))
        #expect(!noAgentOut.contains("owner-env-secret"))

        // When a dedicated scoped agent token is saved, ONLY that agent token is injected.
        try store.saveAgentToken("scoped-agent-789")
        let cmdWithAgentSpec = try HarnessCommandBuilder.buildSpec(
            prompt: "check",
            harness: .command,
            settings: settings,
            agentKabanToken: store.resolveAgentToken(environment: parentEnv),
            baseEnvironment: parentEnv
        )
        var withAgentOut = ""
        for try await chunk in runner.run(spec: cmdWithAgentSpec) {
            withAgentOut.append(chunk)
        }
        #expect(withAgentOut.contains("url=http://127.0.0.1:4195|tok=scoped-agent-789|noconf=1"))
        #expect(!withAgentOut.contains("owner-keychain-secret"))
        #expect(!withAgentOut.contains("owner-env-secret"))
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
