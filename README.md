# Amy for Mac

Native macOS Chief of Staff client (`Amy.app`) for the `databeets` ecosystem. Amy sits in your menu bar and opens a lightweight Studio window for short-lived daily/weekly rituals, dictation-friendly capture, ad hoc Q&A, and one-click promotion of decisions to Kaban cards — while keeping **Kaban** as the single system of record and never auto-sending outbound messages.

## Features

- **Menu Bar Companion (`MenuBarExtra`)**:
  - Uses the person-only monochrome template silhouette (`menubar-18.png` / `menubar-36@2x.png`, adapting automatically to Light and Dark menu bars).
  - Live Kaban `/overview` pulse pills (**Needs Input**, **Ready Gates**, **Stuck**, **Overdue**) refreshed via SSE (`/api/v1/events/stream`) and periodic polling.
  - Instant dictation-friendly Quick Capture (`Fn Fn`), toggling between **Ask Amy** (starts a fresh Studio Q&A session) and **Capture to Kaban** (creates a card directly on `amy`, `personal`, `projects`, `reviews`, `writing`, `incidents`, or `factory`, with optional due date).
  - One-click **Morning Plan**, **Evening Wrap**, **Weekly Review**, and **Project Check-in** ritual launchers.
- **Short-Lived Studio Sessions (`MainStudioView`)**:
  - Each ritual or Q&A runs as a bounded, short-lived session persisted as JSON with Markdown export (`Export .md`), never an unbounded mega-thread.
  - Streams live stdout/stderr from your chosen CLI harness: `claude`, `opencode`, `agy`, `pi`, or a custom command template.
  - Every assistant turn shows clear **"Draft-only · Never auto-sends"** / `DRAFT — DO NOT AUTO-SEND` badges and one-click actions:
    - **Promote to Kaban**: pre-fills a review sheet (`PromoteCardSheet`) with extracted title, board, and `start_date`/`due_date`, creating the card via Kaban's HTTP API upon approval.
    - **Save to Daily Note**: appends cleanly to `<orgBrainPath>/daily/YYYY-MM-DD.md`.
    - **Copy Draft**: copies to the system clipboard.
- **Zero Third-Party Dependencies**: Built purely with Swift 6 (`swift-tools-version: 6.0`, macOS 15+), SwiftUI, AppKit, Foundation, Security (Keychain), and Synchronization.

## Architecture

```text
Package.swift (Swift 6 / macOS 15+)
├── Sources/AmyCore/       # Testable library target
│   ├── AmySettings.swift  # Settings persistence, tilde expansion, Keychain + optional KABAN_TOKEN, shared config.toml [agents]
│   ├── KabanClient.swift  # Async URLSession REST client + OverviewSSEParser
│   ├── RitualCatalog.swift# Built-in rituals + SKILL.md auto-discovery & fallback prompts
│   ├── SessionStore.swift # Short-lived JSON sessions, Markdown export, daily notes
│   ├── HarnessRunner.swift# CLI command builders (claude/opencode/agy/pi/command/external-qa) + Process streaming
│   └── DraftExtractor.swift# Card promotion & draft-only reply extraction
├── Sources/AmyApp/        # Native SwiftUI macOS client
│   ├── AmyApp.swift
│   ├── AmyAppModel.swift
│   ├── AmyResources.swift
│   ├── MenuBarPopoverView.swift
│   ├── MainStudioView.swift
│   ├── PromoteCardSheet.swift
│   └── SettingsView.swift
└── Tests/AmyCoreTests/    # Unit tests (Swift Testing)
```

## Quick Start

Requires macOS 15+ and Swift 6 command-line tools (`xcode-select --install` or Xcode). No Xcode GUI project is needed.

### Test

```sh
./scripts/test.sh
# or directly:
swift test
```

### Build `.app` Bundle

```sh
./scripts/build.sh
# Outputs build/Amy.app (bundle ID: xyz.databeets.amy.mac)
```

### Install to `~/Applications`

```sh
./scripts/install.sh
open ~/Applications/Amy.app
```

## Configuration & Home vs. Work Isolation

Open **Settings…** (`⌘,`) to configure:

- **Connection**: Kaban server URL (default `http://127.0.0.1:4180`), poll interval (`30s`), default capture board (`amy`), and one optional Kaban bearer token stored in macOS Keychain (`databeets.kaban` / `owner`, with legacy `xyz.databeets.amy.mac` / `kaban-token` fallback; or `KABAN_TOKEN` env fallback). Leave the token empty when Kaban identity is off; spawned CLI harnesses receive `KABAN_URL`, `KABAN_NO_CONFIG=1`, and `KABAN_TOKEN` only when configured.
- **Workspace**: Org Brain folder (default `~/org-brain`) and Skills folder (default `~/org-brain/skills`). Settings are persisted to `~/.config/databeets/amy.json` (respecting `XDG_CONFIG_HOME`, with `~/Library/Application Support/Amy/settings.json` fallback) and fall back to shared `~/.config/databeets/config.toml` defaults (`url`, `org_brain`, `skills`, and `[agents]` `harness` / `model` / `yolo`, respecting `DATABEETS_CONFIG`) before `amy.json` is saved. Amy automatically searches `<skillsPath>`, shared `skills` entries from `config.toml`, `~/.config/databeets/skills`, `<orgBrainPath>/.agents/skills`, `~/.claude/skills`, and `~/.agents/skills` for `<skill>/SKILL.md` or `<skill>.md`.
- **Harness & Isolation**: Default harness (`claude`, `opencode`, `agy`, `pi`, or `command`), optional model override, **Run without asking (yolo)** toggle (enabled by default, passing `--dangerously-skip-permissions` for `claude` / `agy`, `--auto` for `opencode`, and `--approve` for `pi`), and optional **External Q&A command** (`externalQACommand`).
  - `externalQACommand` is blank by default so open-source setups remain completely free of employer or proprietary endpoints.
  - Set `externalQACommand` in Settings (e.g. an internal knowledge base CLI, without touching this repository) to enable the **External Q&A** toggle in the menu bar and Studio composer.

## License

[MIT](LICENSE) — Copyright (c) 2026 Dmitry Kachaev.
