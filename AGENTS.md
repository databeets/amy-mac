# AGENTS.md

Instructions for AI coding agents working in `databeets/amy-mac`.

- **Public repository on `github.com/databeets`.** Commit and push only when the owner asks.
- **Zero personal or employer data.** Never commit personal names/handles beyond the MIT copyright owner, employer references, private hostnames, secrets, tokens, or hardcoded `/Users/...` paths. Use `~/` expansion or environment/App Support resolution at runtime.
- **Zero third-party Swift dependencies.** Use Apple Foundation, Security, Synchronization, AppKit, and SwiftUI only.
- **Home vs. Work isolation.** Keep `externalQACommand` empty by default; never bake company-specific Q&A endpoints or private skills into this repository.
- **Draft-only safety contract.** Amy never auto-sends emails, Slack messages, or calendar invites; draft replies must always remain explicitly tagged draft-only.
- **Build & test from CLI.** Verify every change with `swift test` and `./scripts/build.sh` (`scripts/test.sh`).
