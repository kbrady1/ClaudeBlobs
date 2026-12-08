import Testing
import Foundation
@testable import ClaudeBlobsLib

/// Main actor: `AgentStore` applies orchestrate snapshots on the main run loop,
/// so tests that call `reload()` must run there too or they race the sink.
@MainActor
@Suite("Orchestrate Needs you")
struct OrchestrateNeedsYouTests {
    // MARK: - Fixtures

    private var now: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

    /// A Superset workspace with one run laid out the way the skill writes it:
    /// `<workspace>/orchestrate/PLN-1/state.json` beside `needsAction.json`.
    private struct Run {
        let root: URL
        let workspace: URL
        let runDir: URL
        let registryURL: URL

        var statePath: String { runDir.appendingPathComponent("state.json").path }

        func writeCards(_ cards: [(id: String, kind: String, status: String)], createdAt: Date = Date()) throws {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let entries = cards.map { card -> [String: Any] in
                [
                    "id": card.id,
                    "unit": "ENG-1",
                    "kind": card.kind,
                    "headline": "ENG-1: \(card.kind) card",
                    "status": card.status,
                    "createdAt": formatter.string(from: createdAt),
                ]
            }
            let data = try JSONSerialization.data(withJSONObject: ["entries": entries, "nextId": cards.count + 1])
            try data.write(to: runDir.appendingPathComponent("needsAction.json"))
        }
    }

    private func makeRun(unitSessionIds: [String: String] = [:]) throws -> Run {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("orch-needsyou-\(UUID().uuidString)")
            .standardizedFileURL
        let workspace = root.appendingPathComponent("sessions/living-foxglove")
        let runDir = workspace.appendingPathComponent("orchestrate/PLN-1")
        try FileManager.default.createDirectory(at: runDir, withIntermediateDirectories: true)

        let stateURL = runDir.appendingPathComponent("state.json")
        try JSONSerialization.data(withJSONObject: ["project": ["id": "PLN-1", "title": "Project"], "units": []])
            .write(to: stateURL)

        let registryURL = root.appendingPathComponent("registry.json")
        let registry: [String: Any] = [
            "orchestrators": [
                stateURL.path: ["statePath": stateURL.path, "pid": 4242, "unitSessionIds": unitSessionIds],
            ],
        ]
        try JSONSerialization.data(withJSONObject: registry).write(to: registryURL)
        return Run(root: root, workspace: workspace, runDir: runDir, registryURL: registryURL)
    }

    private func load(_ run: Run, alive: Bool = true) -> OrchestrateSnapshot {
        OrchestrateRegistry.load(registryURL: run.registryURL, isProcessAlive: { _ in alive })
    }

    // MARK: - Registry

    @Test func workspacePathComesFromTheRunLayout() {
        #expect(OrchestrateRegistry.workspacePath(forStatePath: "/ws/a/orchestrate/PLN-1/state.json") == "/ws/a")
        // The `.artifacts` fallback has no workspace, so no session owns it.
        #expect(OrchestrateRegistry.workspacePath(forStatePath: "/src/.artifacts/PLN-1/state.json") == nil)
    }

    /// Only open cards the developer owes count. A card of kind
    /// `orchestrator` waits on the orchestrator, as on the dashboard.
    @Test func countsOnlyOpenCardsTheDeveloperOwes() throws {
        let run = try makeRun()
        defer { try? FileManager.default.removeItem(at: run.root) }
        try run.writeCards([
            ("act-0001", "verify", "open"),
            ("act-0002", "orchestrator", "open"),
            ("act-0003", "checkin", "resolved"),
            ("act-0004", "waiting", "open"),
        ])

        let cards = load(run).needsYou(forCwd: run.workspace.path)
        #expect(cards.map(\.id) == ["act-0001", "act-0004"])
    }

    /// A run with no units in flight can still have cards waiting.
    @Test func runWithoutUnitsStillReportsCards() throws {
        let run = try makeRun(unitSessionIds: [:])
        defer { try? FileManager.default.removeItem(at: run.root) }
        try run.writeCards([("act-0001", "verify", "open")])
        #expect(load(run).needsYou(forCwd: run.workspace.path).count == 1)
    }

    @Test func matchesSubdirectoriesButNotSiblings() throws {
        let run = try makeRun()
        defer { try? FileManager.default.removeItem(at: run.root) }
        try run.writeCards([("act-0001", "verify", "open")])
        let snapshot = load(run)

        #expect(snapshot.needsYou(forCwd: run.runDir.path).count == 1)
        #expect(snapshot.needsYou(forCwd: run.workspace.path + "-other").isEmpty)
        #expect(snapshot.needsYou(forCwd: nil).isEmpty)
    }

    @Test func deadDaemonReportsNoCards() throws {
        let run = try makeRun()
        defer { try? FileManager.default.removeItem(at: run.root) }
        try run.writeCards([("act-0001", "verify", "open")])
        #expect(load(run, alive: false).needsYouByWorkspace.isEmpty)
    }

    // MARK: - Face

    private let card = OrchestrateNeedsYouCard(id: "act-0001", unit: "ENG-1", headline: "ENG-1: pick one")

    @Test func workingOrchestratorTurnsOrange() {
        let agent = Agent.fixture(status: .working).applyingOrchestrateNeedsYou([card])
        #expect(agent.status == .waiting)
        #expect(!agent.isDone)
        #expect(agent.lastMessage == "Needs you (1): ENG-1: pick one")
    }

    @Test func doneOrchestratorTurnsOrange() {
        let agent = Agent.fixture(status: .waiting, waitReason: "done").applyingOrchestrateNeedsYou([card])
        #expect(agent.status == .waiting)
        #expect(!agent.isDone)
    }

    /// Permission and the orchestrator's own question keep their face and
    /// message, but still carry the cards.
    @Test func permissionAndOwnQuestionKeepTheirFaceButCarryTheCards() {
        let permission = Agent.fixture(status: .permission).applyingOrchestrateNeedsYou([card])
        #expect(permission.status == .permission)
        #expect(permission.hasOrchestrateNeedsYou)

        let question = Agent.fixture(status: .waiting, lastMessage: "Which base?", waitReason: "question")
            .applyingOrchestrateNeedsYou([card])
        #expect(question.waitReason == "question")
        #expect(question.lastMessage == "Which base?")
        #expect(question.hasOrchestrateNeedsYou)
    }

    /// The hook can classify a status report such as "opening its new PR now"
    /// as a question. The Conductor may then judge the session in flight, but
    /// open cards still keep it out of the in-flight list.
    @Test func cardsKeepAQuestionOrchestratorOutOfFlight() {
        let agent = Agent.fixture(
            status: .waiting, lastMessage: "ENG-1 is opening its PR now", waitReason: "question"
        )
        let board = { (agent: Agent) in
            BoardCard(agent: agent, column: .needsAttention, effectiveStatus: .waiting, enteredAt: Date(),
                      children: [], isClockBearing: false, snoozeUntil: nil)
        }
        #expect(ConductorStore.canBeInFlight(board(agent)))
        let withCards = agent.applyingOrchestrateNeedsYou([card])
        #expect(!ConductorStore.canBeInFlight(board(withCards)))
        #expect(ConductorStore.externalWaitLines(board(withCards)).contains { $0.contains("Needs you (1): ENG-1: pick one") })
    }

    @Test func noCardsLeavesTheAgentAlone() {
        let agent = Agent.fixture(status: .working)
        #expect(agent.applyingOrchestrateNeedsYou([]) == agent)
    }

    // MARK: - AgentStore

    @Test func storeShowsTheOrchestratorOrangeUntilCardsClose() throws {
        let run = try makeRun()
        defer { try? FileManager.default.removeItem(at: run.root) }
        let statusDir = run.root.appendingPathComponent("status")
        try FileManager.default.createDirectory(at: statusDir, withIntermediateDirectories: true)
        try run.writeCards([("act-0001", "verify", "open")])

        let orchestrator = Agent.fixture(
            sessionId: "orchestrator", cwd: run.workspace.path, status: .waiting, waitReason: "done", updatedAt: now
        )
        let bystander = Agent.fixture(
            sessionId: "bystander", pid: 88888, cwd: "/elsewhere", status: .working, updatedAt: now
        )
        for agent in [orchestrator, bystander] {
            try JSONEncoder().encode(agent).write(to: statusDir.appendingPathComponent("\(agent.sessionId).json"))
        }

        let store = AgentStore(statusDirectory: statusDir, enableWatcher: false, isProcessAlive: { _ in true })
        let orchestrateStore = OrchestrateStore(
            registryURL: run.registryURL, enableWatcher: false, isProcessAlive: { _ in true }
        )
        store.orchestrateStore = orchestrateStore
        store.reload()

        let shown = store.agents.first { $0.sessionId == "orchestrator" }
        #expect(shown?.status == .waiting)
        #expect(shown?.isDone == false)
        #expect(store.agents.first { $0.sessionId == "bystander" }?.status == .working)

        // The developer answers the card: the orchestrator goes back to done.
        try run.writeCards([("act-0001", "verify", "resolved")])
        orchestrateStore.reload()
        store.reload()
        #expect(store.agents.first { $0.sessionId == "orchestrator" }?.isDone == true)
    }

    /// Reproduces a run where the orchestrator's last turn ended as a
    /// "question" and the Conductor judged it in flight before a card opened.
    @Test func cardsShowAnInFlightOrchestratorInTheCollapsedRow() throws {
        let run = try makeRun()
        defer { try? FileManager.default.removeItem(at: run.root) }
        let statusDir = run.root.appendingPathComponent("status")
        try FileManager.default.createDirectory(at: statusDir, withIntermediateDirectories: true)
        let orchestrator = Agent.fixture(
            sessionId: "orchestrator", cwd: run.workspace.path, status: .waiting,
            lastMessage: "ENG-1 is opening its PR now", waitReason: "question", monitorActive: true, updatedAt: now
        )
        try JSONEncoder().encode(orchestrator).write(to: statusDir.appendingPathComponent("orchestrator.json"))

        let store = AgentStore(statusDirectory: statusDir, enableWatcher: false, isProcessAlive: { _ in true })
        let orchestrateStore = OrchestrateStore(
            registryURL: run.registryURL, enableWatcher: false, isProcessAlive: { _ in true }
        )
        store.orchestrateStore = orchestrateStore
        store.hideWorkingAgents = true
        store.conductorHUDEnabled = true
        store.reload()
        store.conductorInFlightIds = [orchestrator.id]
        #expect(store.collapsedAgents.isEmpty)

        try run.writeCards([("act-0001", "waiting", "open")])
        orchestrateStore.reload()
        store.reload()
        #expect(store.collapsedAgents.map(\.sessionId) == ["orchestrator"])
        #expect(store.conductorDemotedIds.isEmpty)

        try run.writeCards([("act-0001", "waiting", "resolved")])
        orchestrateStore.reload()
        store.reload()
        #expect(store.collapsedAgents.isEmpty)
    }

    // MARK: - Snooze

    /// Sets up a snoozed orchestrator, then opens one card at `cardAt`.
    private func snoozedOrchestrator(
        duration: SnoozeDuration, cardAt: (Date) -> Date
    ) throws -> (AgentStore, Run) {
        let run = try makeRun()
        let statusDir = run.root.appendingPathComponent("status")
        try FileManager.default.createDirectory(at: statusDir, withIntermediateDirectories: true)
        let orchestrator = Agent.fixture(
            sessionId: "orchestrator", cwd: run.workspace.path, status: .waiting, waitReason: "done", updatedAt: now
        )
        try JSONEncoder().encode(orchestrator).write(to: statusDir.appendingPathComponent("orchestrator.json"))

        let store = AgentStore(statusDirectory: statusDir, enableWatcher: false, isProcessAlive: { _ in true })
        let orchestrateStore = OrchestrateStore(
            registryURL: run.registryURL, enableWatcher: false, isProcessAlive: { _ in true }
        )
        store.orchestrateStore = orchestrateStore
        store.reload()
        store.snooze(orchestrator, for: duration)
        let snoozedAt = store.snoozedAt[orchestrator.id] ?? Date()

        try run.writeCards([("act-0001", "checkin", "open")], createdAt: cardAt(snoozedAt))
        orchestrateStore.reload()
        store.reload()
        return (store, run)
    }

    @Test func cardAfterSnoozeWakesTheOrchestrator() throws {
        let (store, run) = try snoozedOrchestrator(duration: .untilNextMessage) { $0.addingTimeInterval(60) }
        defer { try? FileManager.default.removeItem(at: run.root) }
        #expect(store.snoozedSessionIds.isEmpty)
    }

    /// The developer snoozed with the card already open, so it stays snoozed.
    @Test func cardBeforeSnoozeKeepsTheSnooze() throws {
        let (store, run) = try snoozedOrchestrator(duration: .untilNextMessage) { $0.addingTimeInterval(-60) }
        defer { try? FileManager.default.removeItem(at: run.root) }
        #expect(store.snoozedSessionIds.count == 1)
    }

    @Test func indefiniteSnoozeIgnoresNewCards() throws {
        let (store, run) = try snoozedOrchestrator(duration: .indefinite) { $0.addingTimeInterval(60) }
        defer { try? FileManager.default.removeItem(at: run.root) }
        #expect(store.snoozedSessionIds.count == 1)
    }
}
