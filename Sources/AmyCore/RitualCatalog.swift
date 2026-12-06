import Foundation

public enum RitualKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case morning
    case evening
    case weekly
    case projectCheck
    case qa

    public var id: String { rawValue }

    public var skillName: String? {
        switch self {
        case .morning: "amy-morning"
        case .evening: "amy-evening"
        case .weekly: "amy-weekly"
        case .projectCheck: "project-check"
        case .qa: nil
        }
    }

    public var title: String {
        switch self {
        case .morning: "Morning Plan"
        case .evening: "Evening Wrap"
        case .weekly: "Weekly Review"
        case .projectCheck: "Project Check-in"
        case .qa: "Ad Hoc Q&A"
        }
    }

    public var subtitle: String {
        switch self {
        case .morning: "Rank priorities & propose today's Top 3"
        case .evening: "Close open loops & roll over unfinished work"
        case .weekly: "Audit goals, stale queues & next week's themes"
        case .projectCheck: "Audit critical path, blockers & G/Y/R status"
        case .qa: "Quick Chief of Staff question or thought"
        }
    }

    public var symbolName: String {
        switch self {
        case .morning: "sunrise"
        case .evening: "moon.stars"
        case .weekly: "calendar.badge.clock"
        case .projectCheck: "checklist"
        case .qa: "bubble.left.and.text.bubble.right"
        }
    }

    public var suggestedBoard: String {
        switch self {
        case .projectCheck: "projects"
        case .morning, .evening, .weekly, .qa: "amy"
        }
    }

    /// Primary button-bar rituals shown in the menu-bar popover.
    public static let menuBarRituals: [RitualKind] = [
        .morning,
        .evening,
        .weekly,
        .projectCheck,
    ]
}

public struct LoadedSkill: Equatable, Sendable {
    public let skillName: String
    public let sourcePath: String
    public let content: String

    public init(skillName: String, sourcePath: String, content: String) {
        self.skillName = skillName
        self.sourcePath = sourcePath
        self.content = content
    }
}

public struct ResolvedRitual: Equatable, Sendable {
    public let kind: RitualKind
    public let title: String
    public let skillName: String?
    public let systemPrompt: String
    public let initialPrompt: String
    public let skillSourcePath: String?

    public init(
        kind: RitualKind,
        title: String,
        skillName: String?,
        systemPrompt: String,
        initialPrompt: String,
        skillSourcePath: String?
    ) {
        self.kind = kind
        self.title = title
        self.skillName = skillName
        self.systemPrompt = systemPrompt
        self.initialPrompt = initialPrompt
        self.skillSourcePath = skillSourcePath
    }

    public var usedCustomSkill: Bool {
        skillSourcePath != nil
    }
}

public enum RitualCatalog {
    /// Searches `searchPaths` in order for `<dir>/<skill>/SKILL.md` or `<dir>/<skill>.md`.
    public static func loadSkill(
        named skillName: String,
        searchPaths: [String],
        fileManager: FileManager = .default
    ) -> LoadedSkill? {
        for directory in searchPaths where !directory.isEmpty {
            let nested = URL(fileURLWithPath: directory, isDirectory: true)
                .appendingPathComponent(skillName, isDirectory: true)
                .appendingPathComponent("SKILL.md", isDirectory: false)
            if fileManager.isReadableFile(atPath: nested.path),
                let text = try? String(contentsOf: nested, encoding: .utf8)
            {
                let cleaned = stripFrontmatter(text)
                if !cleaned.isEmpty {
                    return LoadedSkill(skillName: skillName, sourcePath: nested.path, content: cleaned)
                }
            }

            let flat = URL(fileURLWithPath: directory, isDirectory: true)
                .appendingPathComponent("\(skillName).md", isDirectory: false)
            if fileManager.isReadableFile(atPath: flat.path),
                let text = try? String(contentsOf: flat, encoding: .utf8)
            {
                let cleaned = stripFrontmatter(text)
                if !cleaned.isEmpty {
                    return LoadedSkill(skillName: skillName, sourcePath: flat.path, content: cleaned)
                }
            }
        }
        return nil
    }

    public static func resolve(
        _ kind: RitualKind,
        settings: AmySettings,
        homeDirectory: String = NSHomeDirectory(),
        date: Date = Date(),
        overview: OverviewSnapshot? = nil,
        focusInput: String? = nil,
        fileManager: FileManager = .default,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> ResolvedRitual {
        let searchPaths = settings.discoveredSkillSearchPaths(
            homeDirectory: homeDirectory,
            environment: environment
        )
        let loaded = kind.skillName.flatMap {
            loadSkill(named: $0, searchPaths: searchPaths, fileManager: fileManager)
        }
        let systemPrompt = loaded?.content ?? fallbackSystemPrompt(for: kind)
        let initialPrompt = buildInitialPrompt(
            for: kind,
            settings: settings,
            homeDirectory: homeDirectory,
            date: date,
            overview: overview,
            focusInput: focusInput
        )
        return ResolvedRitual(
            kind: kind,
            title: kind.title,
            skillName: kind.skillName,
            systemPrompt: systemPrompt,
            initialPrompt: initialPrompt,
            skillSourcePath: loaded?.sourcePath
        )
    }

    public static func buildInitialPrompt(
        for kind: RitualKind,
        settings: AmySettings,
        homeDirectory: String = NSHomeDirectory(),
        date: Date = Date(),
        overview: OverviewSnapshot? = nil,
        focusInput: String? = nil
    ) -> String {
        let today = OverviewSnapshot.dayString(from: date)
        let orgBrain = settings.resolvedOrgBrainPath(homeDirectory: homeDirectory)
        let kabanURL = settings.normalizedKabanBaseURL

        let ritualLine = if let skillName = kind.skillName {
            "Ritual: \(kind.title) (\(skillName))"
        } else {
            "Ritual: \(kind.title)"
        }
        var lines: [String] = [
            ritualLine,
            "Date: \(today)",
            "Org Brain directory: \(orgBrain)",
            "Kaban server: \(kabanURL)",
        ]

        if let overview {
            lines.append("")
            lines.append("Live Kaban overview snapshot:")
            lines.append(
                "- Waiting gates: \(overview.waitingGatesCount) | Needs input: \(overview.needsInputCount) | Stuck: \(overview.stalledRunsCount) | Overdue: \(overview.overdueCount(asOf: date))"
            )
            let highlighted = (overview.waitingEntries + overview.stuckEntries).prefix(8)
            for entry in highlighted {
                let dueNote = entry.card.dueDate.map { " (due \($0))" } ?? ""
                lines.append("- [\(entry.card.board)/\(entry.card.id)] \(entry.card.title) — \(entry.laneName)\(dueNote)")
            }
        }

        let trimmedFocus = focusInput?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        lines.append("")
        if !trimmedFocus.isEmpty {
            lines.append("User focus / question:")
            lines.append(trimmedFocus)
        } else {
            lines.append(defaultOpeningDirective(for: kind, today: today))
        }

        return lines.joined(separator: "\n")
    }

    public static func fallbackSystemPrompt(for kind: RitualKind) -> String {
        let sharedGuardrails = """
        Safety & Ecosystem Rules:
        - Kaban is the single system of record; never maintain a competing task store.
        - Never auto-send emails, Slack messages, or calendar invites. Label every drafted message with "DRAFT — DO NOT AUTO-SEND".
        - Never execute underlying project coding work or push git remotes; propose clear Kaban cards or priority adjustments for approval.
        """

        switch kind {
        case .morning:
            return """
            You are Amy, an AI Chief of Staff running an interactive Morning Plan ritual (~30 min).
            Read `goals.md`, `AGENTS.md`, recent `daily/YYYY-MM-DD.md` notes, and live Kaban overview/boards.
            Open with: (1) Attention Required Now (`waiting-on-me`, `stuck`, overdue), (2) Proposed Top 3 aligned with quarterly goals (including card ID, board, definition of done, and time block), and (3) Suggested Defers / Delegations.
            Ask concise follow-up questions before proposing final card updates or writing `daily/YYYY-MM-DD.md`.

            \(sharedGuardrails)
            """
        case .evening:
            return """
            You are Amy, an AI Chief of Staff running an interactive Evening Wrap ritual (~10 min).
            Compare today's Morning Plan against Kaban `recently-done`, `waiting-on-me`, `waiting-outside`, and `stuck`.
            Summarize what shipped, identify unresolved loops, and propose concrete Rollover, Park, Delegate, or Archive actions plus tomorrow's first priority.

            \(sharedGuardrails)
            """
        case .weekly:
            return """
            You are Amy, an AI Chief of Staff running an interactive Weekly Review ritual (~30 min).
            Audit shipped cards and daily notes against `goals.md`, surface starved goals and unaligned work, flag stale `waiting-outside`/`inbox` cards (> 7 days), and propose 2-3 themes plus 1 explicit non-goal for next week.

            \(sharedGuardrails)
            """
        case .projectCheck:
            return """
            You are Amy, an AI Chief of Staff running a Project Check-in ritual.
            Audit project milestone cards, `depends_on` blockers, target `due_date`s, and `projects/<slug>.md` plans.
            Assign an evidence-backed Green / Yellow / Red health status, flag critical-path slips or stale Waiting dependencies (> 3 business days), propose concrete schedule adjustments, and include a draft stakeholder status update.

            \(sharedGuardrails)
            """
        case .qa:
            return """
            You are Amy, an AI Chief of Staff handling an interactive Ad Hoc Q&A / Capture turn.
            Answer crisply using Org Brain context, Kaban state, and any configured company Q&A context.
            When the answer suggests an actionable follow-up or reply, structure a concise proposed Kaban card (title, board, optional due date) and/or a clearly marked draft reply.

            \(sharedGuardrails)
            """
        }
    }

    private static func defaultOpeningDirective(for kind: RitualKind, today: String) -> String {
        switch kind {
        case .morning:
            "Start today's Morning Plan (\(today)): review Org Brain goals and live Kaban state, highlight anything waiting on me or overdue, and open with a concrete Proposed Top 3."
        case .evening:
            "Start today's Evening Wrap (\(today)): compare what shipped today against our plan, surface open loops/waiting items, and propose rollovers or parks for tomorrow."
        case .weekly:
            "Start this week's Weekly Review (\(today)): score progress against quarterly goals, surface stale waiting/backlog items, and propose next week's top themes."
        case .projectCheck:
            "Run a Project Check-in (\(today)): audit active milestone cards on the projects board, check dependencies and due dates, and produce a Green/Yellow/Red health summary with suggested adjustments."
        case .qa:
            "Ready for your Chief of Staff question or quick capture."
        }
    }

    static func stripFrontmatter(_ markdown: String) -> String {
        let normalized = markdown.replacingOccurrences(of: "\r\n", with: "\n")
        guard normalized.hasPrefix("---\n") else {
            return normalized.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let remainder = normalized.dropFirst(4)
        if let endRange = remainder.range(of: "\n---\n") {
            return String(remainder[endRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if remainder.hasSuffix("\n---") {
            return ""
        }
        return normalized.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
