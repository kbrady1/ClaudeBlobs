import Foundation

enum AgentProvider: String, Codable, CaseIterable, Sendable {
    case claudeCode = "claude-code"
    case openCode = "opencode"

    var statusDirectory: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        switch self {
        case .claudeCode:
            return home.appendingPathComponent(".claude/agent-status")
        case .openCode:
            return home.appendingPathComponent(".opencode/agent-status")
        }
    }
}

enum AgentStaleness: Sendable, Equatable {
    case active
    case stale   // X-eyes
    case hung    // X-eyes + desaturated

    /// Idle threshold in seconds (gray/desaturated). Configurable via UserDefaults.
    static var idleThreshold: Int64 {
        let val = UserDefaults.standard.integer(forKey: "idleThresholdSeconds")
        return val > 0 ? Int64(val) : 3600  // default 1 hr
    }

    /// X-eyes threshold: half the idle threshold, minimum 300s (5 min).
    static var staleThreshold: Int64 {
        max(300, idleThreshold / 2)
    }

    init(updatedAt: Int64) {
        let ageSeconds = (Int64(Date().timeIntervalSince1970 * 1000) - updatedAt) / 1000
        if ageSeconds > Self.idleThreshold { self = .hung }
        else if ageSeconds > Self.staleThreshold { self = .stale }
        else { self = .active }
    }
}

struct AskQuestion: Codable, Equatable, Sendable {
    struct Option: Codable, Equatable, Sendable {
        let label: String
        let description: String?
    }
    let question: String
    let header: String?
    let options: [Option]
    let multiSelect: Bool?

    init(question: String, header: String? = nil, options: [Option], multiSelect: Bool? = nil) {
        self.question = question
        self.header = header
        self.options = options
        self.multiSelect = multiSelect
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        question = try container.decodeIfPresent(String.self, forKey: .question) ?? ""
        header = try container.decodeIfPresent(String.self, forKey: .header)
        options = try container.decodeIfPresent([Option].self, forKey: .options) ?? []
        multiSelect = try container.decodeIfPresent(Bool.self, forKey: .multiSelect)
    }

    var freeTextOptionIndex: Int? {
        options.firstIndex { $0.label.lowercased().hasPrefix("type something") || $0.label.lowercased() == "other" }
    }
}

/// The state a session had when compaction started, saved by
/// hook-pre-compact.sh so hook-post-compact.sh can restore it.
struct PreCompactState: Codable, Equatable, Sendable {
    var status: AgentStatus?
    var waitReason: String?
    var statusChangedAt: Int64?

    init(status: AgentStatus?, waitReason: String? = nil, statusChangedAt: Int64? = nil) {
        self.status = status
        self.waitReason = waitReason
        self.statusChangedAt = statusChangedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        status = try? container.decodeIfPresent(AgentStatus.self, forKey: .status)
        waitReason = try container.decodeIfPresent(String.self, forKey: .waitReason)
        statusChangedAt = try container.decodeIfPresent(Int64.self, forKey: .statusChangedAt)
    }
}

struct Agent: Codable, Identifiable, Equatable, Sendable {
    var provider: AgentProvider
    let sessionId: String
    let pid: Int
    var cwd: String?
    var agentType: String?
    var sessionTitle: String?
    var status: AgentStatus
    var lastMessage: String?
    var lastToolUse: String?
    var tty: String?
    var cmuxWorkspace: String?
    var cmuxSurface: String?
    var cmuxSocketPath: String?
    var supersetWorkspace: String?
    var supersetTerminal: String?
    var parentSessionId: String?
    var waitReason: String?
    var rawLastMessage: String?
    var toolFailure: String?
    /// Whether a Monitor task is currently active for this session. Set/cleared
    /// directly by the hooks (on Monitor / TaskStop) so it survives `lastToolUse`
    /// being overwritten by later tool calls in the same turn.
    var monitorActive: Bool = false
    /// Hard deadline (epoch ms) for a non-persistent Monitor call, computed from
    /// its `timeout_ms` at call time. A non-persistent Monitor self-terminates at
    /// this point whether or not the agent ever calls TaskStop, so `monitorActive`
    /// alone can't be trusted past it. Nil for persistent Monitors (no timeout)
    /// or when no Monitor is active.
    var monitorExpiresAt: Int64?
    /// When this session's self-paced `/loop` wake-up is due (epoch ms), or nil
    /// when no loop is running. Set durably by the hooks on `ScheduleWakeup`,
    /// since `lastToolUse` is overwritten by the rest of the turn.
    var scheduledWakeupAt: Int64?
    var taskCompletedAt: Int64?
    var firstPrompt: String?
    var pendingQuestions: [AskQuestion]?
    /// Set while `status` is `.compacting`. Nil when no compaction is running.
    var preCompact: PreCompactState?
    var createdAt: Int64?
    var updatedAt: Int64
    var statusChangedAt: Int64?
    /// Open "Needs you" cards of the `/orchestrate` run this session
    /// orchestrates. Joined in by `AgentStore` from the run registry, never
    /// read from or written to the status file.
    var orchestrateNeedsYouCards: [OrchestrateNeedsYouCard] = []

    var id: String { "\(provider.rawValue):\(sessionId)" }

    init(
        provider: AgentProvider = .claudeCode,
        sessionId: String,
        pid: Int,
        cwd: String?,
        agentType: String? = nil,
        sessionTitle: String? = nil,
        status: AgentStatus,
        lastMessage: String? = nil,
        lastToolUse: String? = nil,
        tty: String? = nil,
        cmuxWorkspace: String? = nil,
        cmuxSurface: String? = nil,
        cmuxSocketPath: String? = nil,
        supersetWorkspace: String? = nil,
        supersetTerminal: String? = nil,
        parentSessionId: String? = nil,
        waitReason: String? = nil,
        toolFailure: String? = nil,
        monitorActive: Bool = false,
        monitorExpiresAt: Int64? = nil,
        scheduledWakeupAt: Int64? = nil,
        taskCompletedAt: Int64? = nil,
        firstPrompt: String? = nil,
        pendingQuestions: [AskQuestion]? = nil,
        createdAt: Int64? = nil,
        updatedAt: Int64,
        statusChangedAt: Int64? = nil
    ) {
        self.provider = provider
        self.sessionId = sessionId
        self.pid = pid
        self.cwd = cwd
        self.agentType = agentType
        self.sessionTitle = sessionTitle
        self.status = status
        self.lastMessage = lastMessage
        self.lastToolUse = lastToolUse
        self.tty = tty
        self.cmuxWorkspace = cmuxWorkspace
        self.cmuxSurface = cmuxSurface
        self.cmuxSocketPath = cmuxSocketPath
        self.supersetWorkspace = supersetWorkspace
        self.supersetTerminal = supersetTerminal
        self.parentSessionId = parentSessionId
        self.waitReason = waitReason
        self.toolFailure = toolFailure
        self.monitorActive = monitorActive
        self.monitorExpiresAt = monitorExpiresAt
        self.scheduledWakeupAt = scheduledWakeupAt
        self.taskCompletedAt = taskCompletedAt
        self.firstPrompt = firstPrompt
        self.pendingQuestions = pendingQuestions
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.statusChangedAt = statusChangedAt
    }

    enum CodingKeys: String, CodingKey {
        case provider
        case sessionId
        case pid
        case cwd
        case agentType
        case sessionTitle
        case status
        case lastMessage
        case lastToolUse
        case tty
        case cmuxWorkspace
        case cmuxSurface
        case cmuxSocketPath
        case supersetWorkspace
        case supersetTerminal
        case parentSessionId
        case waitReason
        case rawLastMessage
        case toolFailure
        case monitorActive
        case monitorExpiresAt
        case scheduledWakeupAt
        case taskCompletedAt
        case firstPrompt
        case pendingQuestions
        case preCompact
        case createdAt
        case updatedAt
        case statusChangedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        provider = try container.decodeIfPresent(AgentProvider.self, forKey: .provider) ?? .claudeCode
        sessionId = try container.decode(String.self, forKey: .sessionId)
        pid = try container.decode(Int.self, forKey: .pid)
        cwd = try container.decodeIfPresent(String.self, forKey: .cwd)
        agentType = try container.decodeIfPresent(String.self, forKey: .agentType)
        sessionTitle = try container.decodeIfPresent(String.self, forKey: .sessionTitle)
        status = try container.decode(AgentStatus.self, forKey: .status)
        lastMessage = try container.decodeIfPresent(String.self, forKey: .lastMessage)
        lastToolUse = try container.decodeIfPresent(String.self, forKey: .lastToolUse)
        tty = try container.decodeIfPresent(String.self, forKey: .tty)
        cmuxWorkspace = try container.decodeIfPresent(String.self, forKey: .cmuxWorkspace)
        cmuxSurface = try container.decodeIfPresent(String.self, forKey: .cmuxSurface)
        cmuxSocketPath = try container.decodeIfPresent(String.self, forKey: .cmuxSocketPath)
        supersetWorkspace = try container.decodeIfPresent(String.self, forKey: .supersetWorkspace)
        supersetTerminal = try container.decodeIfPresent(String.self, forKey: .supersetTerminal)
        parentSessionId = try container.decodeIfPresent(String.self, forKey: .parentSessionId)
        waitReason = try container.decodeIfPresent(String.self, forKey: .waitReason)
        rawLastMessage = try container.decodeIfPresent(String.self, forKey: .rawLastMessage)
        toolFailure = try container.decodeIfPresent(String.self, forKey: .toolFailure)
        monitorActive = try container.decodeIfPresent(Bool.self, forKey: .monitorActive) ?? false
        monitorExpiresAt = try container.decodeIfPresent(Int64.self, forKey: .monitorExpiresAt)
        scheduledWakeupAt = try container.decodeIfPresent(Int64.self, forKey: .scheduledWakeupAt)
        taskCompletedAt = try container.decodeIfPresent(Int64.self, forKey: .taskCompletedAt)
        firstPrompt = try container.decodeIfPresent(String.self, forKey: .firstPrompt)
        pendingQuestions = try? container.decodeIfPresent([AskQuestion].self, forKey: .pendingQuestions)
        preCompact = try? container.decodeIfPresent(PreCompactState.self, forKey: .preCompact)
        createdAt = try container.decodeIfPresent(Int64.self, forKey: .createdAt)
        updatedAt = try container.decode(Int64.self, forKey: .updatedAt)
        statusChangedAt = try container.decodeIfPresent(Int64.self, forKey: .statusChangedAt)
    }

    /// Whether the agent is done (vs asking a follow-up question) when waiting.
    var isDone: Bool { waitReason == "done" }

    /// Whether the last tool use was a coding tool (Edit, Write, Bash, etc.)
    var isCoding: Bool {
        guard let tool = lastToolUse else { return false }
        let codingPrefixes = ["Edit", "Write", "Bash", "NotebookEdit"]
        return codingPrefixes.contains { tool.hasPrefix($0) }
    }

    /// Whether the last tool use was a web tool (WebSearch, WebFetch).
    var isSearching: Bool {
        guard let tool = lastToolUse else { return false }
        let webPrefixes = ["WebSearch", "WebFetch"]
        return webPrefixes.contains { tool.hasPrefix($0) }
    }

    /// Whether the last tool use is reading or searching code (Read, Grep, Glob, LSP, Agent).
    var isExploring: Bool {
        guard let tool = lastToolUse else { return false }
        let explorePrefixes = ["Read", "Grep", "Glob", "LSP", "Agent"]
        return explorePrefixes.contains { tool.hasPrefix($0) }
    }

    /// Whether the last tool use is a Bash command that looks like running tests or verification.
    var isTesting: Bool {
        guard let tool = lastToolUse else { return false }
        guard tool.hasPrefix("Bash: ") || tool.hasPrefix("Bash:") else { return false }
        let cmd = tool.dropFirst(tool.hasPrefix("Bash: ") ? 6 : 5).lowercased()
        let testPatterns = [
            "test", "spec", "verify", "check", "xcodebuild", "pytest", "jest",
            "mocha", "vitest", "cypress", "playwright", "cargo test", "go test",
            "swift test", "make test", "make check", "lint", "tox", "nox"
        ]
        return testPatterns.contains { cmd.contains($0) }
    }

    /// Whether the last tool use was an MCP tool (mcp__server__tool).
    var isMcpTool: Bool {
        guard let tool = lastToolUse else { return false }
        return tool.hasPrefix("mcp__")
    }

    /// Whether the last tool use is a GitHub-related tool (GitHub MCP, git/gh bash commands).
    var isGithubTool: Bool {
        guard let tool = lastToolUse else { return false }
        if tool.hasPrefix("mcp__github__") { return true }
        guard tool.hasPrefix("Bash: ") || tool.hasPrefix("Bash:") else { return false }
        let cmd = tool.dropFirst(tool.hasPrefix("Bash: ") ? 6 : 5).lowercased()
        return cmd.hasPrefix("git ") || cmd.hasPrefix("gh ") || cmd == "git" || cmd == "gh"
    }

    /// Formats an MCP tool name for display: "mcp__github__create_pr: {...}" → "github: create_pr"
    static func formatMcpToolName(_ raw: String) -> String {
        // Split off the input portion after ": "
        let toolPart: String
        let inputPart: String?
        if let colonRange = raw.range(of: ": ") {
            toolPart = String(raw[raw.startIndex..<colonRange.lowerBound])
            inputPart = String(raw[colonRange.upperBound...])
        } else {
            toolPart = raw
            inputPart = nil
        }
        // Parse mcp__server__toolName
        let segments = toolPart.split(separator: "_", omittingEmptySubsequences: false)
        // Expected: ["mcp", "", "server", "", "tool"]
        // Filter out empty segments from double underscores
        let parts = segments.filter { !$0.isEmpty }
        guard parts.count >= 3, parts[0] == "mcp" else { return raw }
        let server = parts[1]
        let tool = parts[2...].joined(separator: "_")
        if let input = inputPart {
            return "\(server): \(tool): \(input)"
        }
        return "\(server): \(tool)"
    }

    var directoryLabel: String {
        if let agentType { return agentType }
        guard let cwd else { return "APP" }
        return (cwd as NSString).lastPathComponent
    }

    /// The name to show for this session: a user-set custom name first, then
    /// the Superset workspace's own name (more meaningful than a generated
    /// branch or session-folder slug), then `directoryLabel`.
    func displayLabel(customName: String?, workspaceNames: [String: String]) -> String {
        customName ?? supersetWorkspace.flatMap { workspaceNames[$0] } ?? directoryLabel
    }

    var speechBubbleText: String {
        switch status {
        case .waiting:
            if let wakeup = scheduledWakeupText { return wakeup }
            return cleanMessage
        case .working:
            return cleanToolUse
        case .permission:
            return permissionToolUse
        case .starting:
            return "Starting up..."
        case .compacting:
            return "Compacting context..."
        case .delegating:
            return cleanMessage
        }
    }

    // MARK: - Clean display text

    /// Cleaned message for speech bubble display. Strips markdown and filler preambles.
    /// Falls back to rawLastMessage if lastMessage is too short/vague.
    var cleanMessage: String {
        let msg = lastMessage ?? ""
        if msg.isEmpty { return "" }

        var text = Agent.stripMarkdown(msg)
        text = Agent.stripFillerPreamble(text)

        // If cleaned text is too short, try extracting from rawLastMessage
        if text.count < 15, let rawMsg = rawLastMessage {
            let rawCleaned = Agent.cleanRawMessage(rawMsg, maxLength: 120)
            if rawCleaned.count > text.count {
                return rawCleaned
            }
        }

        return String(text.prefix(120))
    }

    /// Longer cleaned message for push notifications. Uses rawLastMessage for more context.
    var notificationMessage: String {
        guard let raw = rawLastMessage, !raw.isEmpty else { return cleanMessage }
        return Agent.cleanRawMessage(raw, maxLength: 300)
    }

    /// Human-readable tool use for working state (gerund form: "Reading", "Editing").
    var cleanToolUse: String {
        guard let tool = lastToolUse else { return "" }
        return Agent.formatToolForDisplay(tool, imperative: false)
    }

    /// Human-readable tool use for permission state (imperative form: "Read", "Edit").
    var permissionToolUse: String {
        guard let tool = lastToolUse else { return "" }
        return Agent.formatToolForDisplay(tool, imperative: true)
    }

    /// Longer permission tool use for the popover preview (no truncation).
    var permissionToolUseExpanded: String {
        guard let tool = lastToolUse else { return "" }
        return Agent.formatToolForDisplay(tool, imperative: true, maxCommandLength: 200)
    }

    // MARK: - Text cleaning helpers

    static func stripMarkdown(_ text: String) -> String {
        var t = text
        t = t.replacingOccurrences(of: #"^#{1,6}\s+"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "**", with: "")
        t = t.replacingOccurrences(of: "`", with: "")
        t = t.replacingOccurrences(of: #"^- "#, with: "", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespaces)
    }

    static func stripFillerPreamble(_ text: String) -> String {
        let pattern = #"^(?:Good|Great|Perfect|Excellent|Sure|Okay|Now I have[^.]*|Here(?:'s| is)[^.]*|Let me[^.]*)[.,!]?\s*"#
        let result = text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        return result.trimmingCharacters(in: .whitespaces)
    }

    /// Cleans a raw multi-line message into a single-line summary.
    static func cleanRawMessage(_ raw: String, maxLength: Int) -> String {
        var text = raw
        // Strip markdown
        text = text.replacingOccurrences(of: #"[*_`#>]"#, with: "", options: .regularExpression)
        // Collapse paragraph breaks to dashes, newlines to spaces
        text = text.replacingOccurrences(of: #"\n\n+"#, with: " \u{2014} ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\n"#, with: " ", options: .regularExpression)
        // Strip filler preambles
        text = stripFillerPreamble(text)
        // Collapse multiple spaces
        text = text.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        text = text.trimmingCharacters(in: .whitespaces)
        return String(text.prefix(maxLength))
    }

    /// Formats a tool use string for human-readable display.
    /// - Parameter imperative: true for permission state ("Read X"), false for working state ("Reading X")
    static func formatToolForDisplay(_ tool: String, imperative: Bool, maxCommandLength: Int = 60) -> String {
        // Internal tools that show JSON — always use friendly names
        if tool.hasPrefix("TaskUpdate:") || tool.hasPrefix("TaskCreate:") { return "Updating tasks" }
        if tool.hasPrefix("TaskGet:") || tool.hasPrefix("TaskGet") { return "Checking tasks" }
        if tool.hasPrefix("TaskList") { return "Checking tasks" }
        if tool.hasPrefix("ExitPlanMode") { return imperative ? "Approve plan" : "Submitting plan" }
        if tool.hasPrefix("EnterPlanMode") { return "Planning" }
        if tool.hasPrefix("ToolSearch") { return "Looking up tools" }
        if tool.hasPrefix("Skill:") || tool.hasPrefix("Skill ") { return "Loading skill" }
        if tool.hasPrefix("ScheduleWakeup") { return "Scheduling wakeup" }

        // AskUserQuestion — extract the question text
        if tool.hasPrefix("AskUserQuestion:") {
            let json = String(tool.dropFirst("AskUserQuestion:".count)).trimmingCharacters(in: .whitespaces)
            if let questionText = extractAskQuestion(from: json) {
                return imperative ? "Ask: \(questionText)" : "Ask: \(questionText)"
            }
            return imperative ? "Ask: ..." : "Asking question"
        }

        // Bash — strip paths, redirects, pipes
        if tool.hasPrefix("Bash: ") {
            let cmd = cleanBashCommand(String(tool.dropFirst(6)), maxLength: maxCommandLength)
            return imperative ? "Run: \(cmd)" : cmd
        }
        if tool == "Bash" { return "Bash" }

        // File tools
        if tool.hasPrefix("Read: ") {
            let file = String(tool.dropFirst(6))
            return imperative ? "Read \(file)" : "Reading \(file)"
        }
        if tool.hasPrefix("Edit: ") {
            let file = String(tool.dropFirst(6))
            return imperative ? "Edit \(file)" : "Editing \(file)"
        }
        if tool.hasPrefix("Write: ") {
            let file = String(tool.dropFirst(7))
            return imperative ? "Write \(file)" : "Writing \(file)"
        }
        if tool.hasPrefix("NotebookEdit: ") {
            let file = String(tool.dropFirst(14))
            return imperative ? "Edit \(file)" : "Editing \(file)"
        }

        // Search tools
        if tool.hasPrefix("Grep: ") {
            let pattern = String(tool.dropFirst(6)).components(separatedBy: "|").first ?? tool
            return "Search: \(pattern.trimmingCharacters(in: .whitespaces))"
        }
        if tool.hasPrefix("Glob: ") {
            let pattern = String(tool.dropFirst(6))
            return "Search: \(pattern)"
        }

        // Web tools
        if tool.hasPrefix("WebSearch: ") { return "Web: \(tool.dropFirst(11))" }
        if tool.hasPrefix("WebFetch: ") { return "Web: \(tool.dropFirst(10))" }

        // MCP tools
        if tool.hasPrefix("mcp__") { return Agent.formatMcpToolName(tool) }

        // Agent subagents
        if tool.hasPrefix("Agent: ") { return String(tool.prefix(60)) }

        return tool
    }

    /// Cleans a bash command for display: strips paths, cd prefixes, redirects, pipes.
    static func cleanBashCommand(_ cmd: String, maxLength: Int = 60) -> String {
        var c = cmd
        // Strip cd prefix to a directory
        c = c.replacingOccurrences(of: #"^cd\s+\S+\s*&&\s*"#, with: "", options: .regularExpression)
        // Strip absolute home paths: /Users/foo/SourceCode/bar/ → ""
        c = c.replacingOccurrences(of: #"/Users/\w+/SourceCode/[^/]+/"#, with: "", options: .regularExpression)
        // Strip remaining home paths: /Users/foo/ → ~/
        c = c.replacingOccurrences(of: #"/Users/\w+/"#, with: "~/", options: .regularExpression)
        // Strip output redirects (2>&1 and everything after)
        c = c.replacingOccurrences(of: #"\s*2>&1.*$"#, with: "", options: .regularExpression)
        // Strip trailing pipes to tail/head/grep
        c = c.replacingOccurrences(of: #"\s*\|\s*(?:tail|head|grep)\b.*$"#, with: "", options: .regularExpression)
        c = c.trimmingCharacters(in: .whitespaces)
        return String(c.prefix(maxLength))
    }

    /// Extracts the first question text from AskUserQuestion JSON.
    static func extractAskQuestion(from json: String) -> String? {
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let questions = obj["questions"] as? [[String: Any]],
              let first = questions.first,
              let question = first["question"] as? String else {
            return nil
        }
        return String(question.prefix(80))
    }

    var isCmuxSession: Bool {
        cmuxWorkspace != nil && cmuxSurface != nil
    }

    var isSupersetSession: Bool {
        supersetWorkspace != nil
    }

    var staleness: AgentStaleness {
        AgentStaleness(updatedAt: updatedAt)
    }

    /// Whether a Monitor task should still be considered active. A persistent
    /// Monitor (no `monitorExpiresAt`) stays active until TaskStop clears
    /// `monitorActive`. A non-persistent Monitor self-terminates at its timeout
    /// with no obligation on the agent to call TaskStop, so once that deadline
    /// passes the flag alone can't be trusted — treat it as inactive.
    var isMonitorActive: Bool {
        guard monitorActive else { return false }
        guard let expiresAt = monitorExpiresAt else { return true }
        return Int64(Date().timeIntervalSince1970 * 1000) < expiresAt
    }

    /// How long a compaction may run before the store stops trusting the
    /// `.compacting` status. Observed compactions finish in about a minute.
    /// PostCompact does not fire when a compaction fails or is cancelled.
    static let compactionTimeoutMs: Int64 = 10 * 60 * 1000

    /// When a stuck `.compacting` status expires, or nil when the agent is not
    /// compacting or has no saved pre-compaction state.
    var compactionDeadline: Int64? {
        guard status == .compacting, preCompact?.status != nil else { return nil }
        return (statusChangedAt ?? updatedAt) + Self.compactionTimeoutMs
    }

    /// This agent with the pre-compaction state restored once the compaction
    /// timeout passes. Returns the agent unchanged before the deadline.
    func restoringExpiredCompaction(nowMs: Int64) -> Agent {
        guard let deadline = compactionDeadline, nowMs >= deadline,
              let saved = preCompact, let savedStatus = saved.status else { return self }
        var copy = self
        copy.status = savedStatus
        copy.waitReason = saved.waitReason
        copy.statusChangedAt = saved.statusChangedAt ?? statusChangedAt
        copy.preCompact = nil
        return copy
    }

    var isTaskJustCompleted: Bool {
        guard let ts = taskCompletedAt else { return false }
        let ageMs = Int64(Date().timeIntervalSince1970 * 1000) - ts
        return ageMs >= 0 && ageMs < 3000
    }

    /// Whether the agent was interrupted by the user.
    var isInterrupted: Bool { toolFailure == "interrupt" }

    /// Whether the agent hit a tool error (non-interrupt failure).
    var isToolFailure: Bool { toolFailure == "error" }

    /// Whether the agent's last message indicates an API error/outage.
    var isAPIError: Bool {
        guard let msg = lastMessage?.prefix(60).lowercased() else { return false }
        return msg.contains("api error") || msg.contains("api_error")
            || msg.contains("internal server error") || msg.contains("overloaded")
    }

    /// Whether this is a plan approval permission (ExitPlanMode) vs a dangerous tool permission.
    var isPlanApproval: Bool {
        guard let tool = lastToolUse else { return false }
        return tool.hasPrefix("ExitPlanMode")
    }

    /// Whether this is an AskUserQuestion permission (question bubble).
    var isAskingQuestion: Bool {
        guard let tool = lastToolUse else { return false }
        return tool.hasPrefix("AskUserQuestion")
    }

    /// Whether the permission is for a Bash command.
    var isBashPermission: Bool {
        guard let tool = lastToolUse else { return false }
        return tool.hasPrefix("Bash")
    }

    /// Whether the permission is for a file modification tool (Edit, Write, NotebookEdit).
    var isFilePermission: Bool {
        guard let tool = lastToolUse else { return false }
        let prefixes = ["Edit", "Write", "NotebookEdit"]
        return prefixes.contains { tool.hasPrefix($0) }
    }

    /// Whether the permission is for a web tool (WebSearch, WebFetch).
    var isWebPermission: Bool {
        guard let tool = lastToolUse else { return false }
        let prefixes = ["WebSearch", "WebFetch"]
        return prefixes.contains { tool.hasPrefix($0) }
    }

    /// Whether the permission is for an MCP tool.
    var isMcpPermission: Bool {
        guard let tool = lastToolUse else { return false }
        return tool.hasPrefix("mcp__")
    }

    /// Whether the last tool use was CronCreate (starting a loop).
    var isCronCreate: Bool {
        lastToolUse?.hasPrefix("CronCreate") == true
    }

    /// Whether the last tool use was CronDelete (stopping a loop).
    var isCronDelete: Bool {
        lastToolUse?.hasPrefix("CronDelete") == true
    }

    /// Whether a self-paced `/loop` wake-up is pending for this session.
    ///
    /// Reads the durable `scheduledWakeupAt` the hooks set, not `lastToolUse`:
    /// a loop session schedules its next tick and then keeps working, so by the
    /// end of the turn `lastToolUse` names whatever ran last. The `lastToolUse`
    /// check stays as a fallback for a session whose status file predates the
    /// durable flag.
    ///
    /// The flag goes stale once the wake-up is overdue by more than
    /// `scheduledWakeupGrace` — a loop that never came back is a stalled
    /// session the developer should see, not one to keep hiding.
    var isScheduledWakeup: Bool {
        if let due = scheduledWakeupAt {
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            return nowMs < due + Self.scheduledWakeupGrace
        }
        return lastToolUse?.hasPrefix("ScheduleWakeup") == true
    }

    /// How long past its due time a scheduled wake-up still counts as pending.
    /// A tick fires a little late under load; a loop that is an hour overdue is
    /// not late, it is gone.
    static let scheduledWakeupGrace: Int64 = 60 * 60 * 1000

    /// Parsed `reason` and `delaySeconds` from a ScheduleWakeup tool use, if available.
    var scheduledWakeup: (reason: String?, delaySeconds: Int?)? {
        guard let tool = lastToolUse, tool.hasPrefix("ScheduleWakeup") else { return nil }
        guard let colon = tool.firstIndex(of: ":") else { return (nil, nil) }
        let jsonText = String(tool[tool.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        guard let data = jsonText.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (nil, nil)
        }
        let reason = obj["reason"] as? String
        let delay: Int?
        if let d = obj["delaySeconds"] as? Int { delay = d }
        else if let d = obj["delaySeconds"] as? Double { delay = Int(d) }
        else { delay = nil }
        return (reason, delay)
    }

    /// Speech-bubble text for a ScheduleWakeup tool use: "Wake in 4m 30s — reason".
    var scheduledWakeupText: String? {
        guard let parsed = scheduledWakeup else { return nil }
        var parts: [String] = []
        if let secs = parsed.delaySeconds {
            parts.append("Wake in \(Agent.formatDelay(secs))")
        }
        if let reason = parsed.reason, !reason.isEmpty {
            parts.append(reason)
        }
        if parts.isEmpty { return "Scheduled wakeup" }
        return parts.joined(separator: " — ")
    }

    static func formatDelay(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)s" }
        let mins = seconds / 60
        let secs = seconds % 60
        if mins < 60 {
            return secs == 0 ? "\(mins)m" : "\(mins)m \(secs)s"
        }
        let hours = mins / 60
        let remMins = mins % 60
        return remMins == 0 ? "\(hours)h" : "\(hours)h \(remMins)m"
    }

    /// Whether the permission is for a GitHub-related tool.
    var isGithubPermission: Bool {
        guard let tool = lastToolUse else { return false }
        if tool.hasPrefix("mcp__github__") { return true }
        guard tool.hasPrefix("Bash: ") || tool.hasPrefix("Bash:") else { return false }
        let cmd = tool.dropFirst(tool.hasPrefix("Bash: ") ? 6 : 5).lowercased()
        return cmd.hasPrefix("git ") || cmd.hasPrefix("gh ") || cmd == "git" || cmd == "gh"
    }
}

extension Agent {
    /// True when this agent represents a background sub-agent spawned by a
    /// Workflow run. Such children are managed entirely by the workflow engine,
    /// so their parent is blocked waiting on them even mid-turn.
    var isWorkflowSubagent: Bool { agentType == "workflow-subagent" }

    /// Returns the most urgent status among this agent and its children.
    /// Uses `AgentStatus.sortPriority` (lower = more urgent).
    static func effectiveStatus(of agent: Agent, children: [Agent]) -> AgentStatus {
        guard !children.isEmpty else { return agent.status }

        // Check if any child has a more urgent status than the parent
        var best = agent.status
        for child in children {
            if child.status.sortPriority < best.sortPriority {
                best = child.status
            }
        }

        // If a child is more urgent (e.g. permission), surface that
        if best != agent.status { return best }

        let hasActiveChild = children.contains {
            $0.status == .working || $0.status == .starting
        }

        // A running Workflow blocks the parent on its background sub-agents for
        // the whole run, so the parent sits in `waiting` without being "done".
        // Treat an in-progress workflow with active sub-agents as delegating.
        let hasActiveWorkflowChild = children.contains {
            $0.isWorkflowSubagent && ($0.status == .working || $0.status == .starting)
        }
        if agent.status == .waiting && hasActiveWorkflowChild {
            return .delegating
        }

        // Parent is done but children are still active → delegating
        if agent.status == .waiting && agent.isDone && hasActiveChild {
            return .delegating
        }

        return agent.status
    }

    /// Returns the child with the most urgent status, if any.
    static func mostUrgentChild(of agent: Agent, children: [Agent]) -> Agent? {
        guard !children.isEmpty else { return nil }
        return children.min(by: { $0.status.sortPriority < $1.status.sortPriority })
    }

    static func fixture(
        provider: AgentProvider = .claudeCode,
        sessionId: String = "test-session",
        pid: Int = 99999,
        cwd: String? = "/tmp/test",
        agentType: String? = nil,
        sessionTitle: String? = nil,
        status: AgentStatus = .working,
        lastMessage: String? = nil,
        lastToolUse: String? = nil,
        tty: String? = nil,
        cmuxWorkspace: String? = nil,
        cmuxSurface: String? = nil,
        cmuxSocketPath: String? = nil,
        supersetWorkspace: String? = nil,
        supersetTerminal: String? = nil,
        parentSessionId: String? = nil,
        waitReason: String? = nil,
        rawLastMessage: String? = nil,
        toolFailure: String? = nil,
        monitorActive: Bool = false,
        monitorExpiresAt: Int64? = nil,
        scheduledWakeupAt: Int64? = nil,
        taskCompletedAt: Int64? = nil,
        firstPrompt: String? = nil,
        pendingQuestions: [AskQuestion]? = nil,
        createdAt: Int64? = nil,
        updatedAt: Int64 = 1000,
        statusChangedAt: Int64? = nil
    ) -> Agent {
        var agent = Agent(
            provider: provider,
            sessionId: sessionId, pid: pid, cwd: cwd,
            agentType: agentType, sessionTitle: sessionTitle, status: status,
            lastMessage: lastMessage, lastToolUse: lastToolUse,
            tty: tty,
            cmuxWorkspace: cmuxWorkspace, cmuxSurface: cmuxSurface,
            cmuxSocketPath: cmuxSocketPath,
            supersetWorkspace: supersetWorkspace, supersetTerminal: supersetTerminal,
            parentSessionId: parentSessionId,
            waitReason: waitReason,
            toolFailure: toolFailure,
            monitorActive: monitorActive,
            monitorExpiresAt: monitorExpiresAt,
            scheduledWakeupAt: scheduledWakeupAt,
            taskCompletedAt: taskCompletedAt,
            firstPrompt: firstPrompt,
            pendingQuestions: pendingQuestions,
            createdAt: createdAt, updatedAt: updatedAt,
            statusChangedAt: statusChangedAt
        )
        agent.rawLastMessage = rawLastMessage
        return agent
    }
}
