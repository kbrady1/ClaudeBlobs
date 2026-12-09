import Testing
import Foundation
@testable import ClaudeBlobsLib

@Suite("AgentStore")
struct AgentStoreTests {
    let tmpDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("hud-store-test-\(UUID().uuidString)")

    init() throws {
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    @Test func loadsAgentsFromDirectory() throws {
        let agent = Agent.fixture(sessionId: "s1", status: .waiting)
        let data = try JSONEncoder().encode(agent)
        try data.write(to: tmpDir.appendingPathComponent("s1.json"))

        let store = AgentStore(statusDirectory: tmpDir, enableWatcher: false, isProcessAlive: { _ in true })
        store.reload()

        #expect(store.agents.count == 1)
        #expect(store.agents.first?.sessionId == "s1")
        #expect(store.agents.first?.provider == .claudeCode)
    }

    @Test func hudTagFilterHidesNonMatchingSessions() throws {
        for (id, pid) in [("tagged", 101), ("other", 102), ("untagged", 103)] {
            let agent = Agent.fixture(sessionId: id, pid: pid, status: .waiting)
            try JSONEncoder().encode(agent).write(to: tmpDir.appendingPathComponent("\(id).json"))
        }
        let store = AgentStore(statusDirectory: tmpDir, enableWatcher: false, isProcessAlive: { _ in true })
        store.reload()
        store.sessionTagIds = ["tagged": ["research"], "other": ["side-task"]]
        #expect(store.sortedTopLevelAgents.count == 3)

        store.hudTagFilter = TagFilter(tagIds: ["research"])
        #expect(store.sortedTopLevelAgents.map(\.sessionId) == ["tagged"])
        #expect(store.collapsedAgents.map(\.sessionId) == ["tagged"])

        store.hudTagFilter = TagFilter(tagIds: ["research"], untagged: true)
        #expect(Set(store.sortedTopLevelAgents.map(\.sessionId)) == ["tagged", "untagged"])
        #expect(Set(store.collapsedAgents.map(\.sessionId)) == ["tagged", "untagged"])
    }

    @Test func loadsAgentsFromMultipleProviders() throws {
        let root = tmpDir.appendingPathComponent("providers")
        let claudeDir = root.appendingPathComponent("claude")
        let openDir = root.appendingPathComponent("opencode")
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: openDir, withIntermediateDirectories: true)

        let claudeAgent = Agent.fixture(provider: .claudeCode, sessionId: "c1", pid: 111, status: .waiting)
        let openAgent = Agent.fixture(provider: .openCode, sessionId: "o1", pid: 222, status: .working)
        try JSONEncoder().encode(claudeAgent).write(to: claudeDir.appendingPathComponent("c1.json"))
        try JSONEncoder().encode(openAgent).write(to: openDir.appendingPathComponent("o1.json"))

        let store = AgentStore(
            statusSources: [
                AgentStatusSource(provider: .claudeCode, directoryURL: claudeDir),
                AgentStatusSource(provider: .openCode, directoryURL: openDir),
            ],
            enableWatcher: false,
            isProcessAlive: { _ in true }
        )
        store.reload()

        #expect(store.agents.count == 2)
        #expect(Set(store.agents.map(\.provider)) == Set([.claudeCode, .openCode]))
    }

    @Test func keepsSamePidAcrossProviders() throws {
        let root = tmpDir.appendingPathComponent("same-pid")
        let claudeDir = root.appendingPathComponent("claude")
        let openDir = root.appendingPathComponent("opencode")
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: openDir, withIntermediateDirectories: true)

        let claudeAgent = Agent.fixture(provider: .claudeCode, sessionId: "c1", pid: 999, status: .waiting)
        let openAgent = Agent.fixture(provider: .openCode, sessionId: "o1", pid: 999, status: .working)
        try JSONEncoder().encode(claudeAgent).write(to: claudeDir.appendingPathComponent("c1.json"))
        try JSONEncoder().encode(openAgent).write(to: openDir.appendingPathComponent("o1.json"))

        let store = AgentStore(
            statusSources: [
                AgentStatusSource(provider: .claudeCode, directoryURL: claudeDir),
                AgentStatusSource(provider: .openCode, directoryURL: openDir),
            ],
            enableWatcher: false,
            isProcessAlive: { _ in true }
        )
        store.reload()

        #expect(store.agents.map(\.sessionId).sorted() == ["c1", "o1"])
    }

    @Test func filtersCollapsedAgents() throws {
        let waiting = Agent.fixture(sessionId: "w", pid: 100, status: .waiting)
        let working = Agent.fixture(sessionId: "k", pid: 101, status: .working)
        let perm = Agent.fixture(sessionId: "p", pid: 102, status: .permission)

        for agent in [waiting, working, perm] {
            let data = try JSONEncoder().encode(agent)
            try data.write(to: tmpDir.appendingPathComponent("\(agent.sessionId).json"))
        }

        let store = AgentStore(statusDirectory: tmpDir, enableWatcher: false, isProcessAlive: { _ in true })
        store.hideWorkingAgents = false
        store.reload()

        #expect(store.collapsedAgents.count == 3) // all agents visible by default
        #expect(store.agents.count == 3)

        store.hideWorkingAgents = true
        #expect(store.collapsedAgents.count == 2) // waiting + permission only
    }

    @Test func handlesCorruptedFiles() throws {
        try "not json".write(
            to: tmpDir.appendingPathComponent("bad.json"),
            atomically: true, encoding: .utf8
        )

        let store = AgentStore(statusDirectory: tmpDir, enableWatcher: false, isProcessAlive: { _ in true })
        store.reload()

        #expect(store.agents.isEmpty)
    }

    @Test func sortsByCreatedAt() throws {
        let oldest = Agent.fixture(sessionId: "a", pid: 200, status: .working, createdAt: 1000, updatedAt: 3000)
        let middle = Agent.fixture(sessionId: "b", pid: 201, status: .permission, createdAt: 2000, updatedAt: 2000)
        let newest = Agent.fixture(sessionId: "c", pid: 202, status: .waiting, createdAt: 3000, updatedAt: 1000)

        for agent in [newest, oldest, middle] {
            let data = try JSONEncoder().encode(agent)
            try data.write(to: tmpDir.appendingPathComponent("\(agent.sessionId).json"))
        }

        let store = AgentStore(statusDirectory: tmpDir, enableWatcher: false, isProcessAlive: { _ in true })
        store.reload()

        #expect(store.agents[0].sessionId == "a")
        #expect(store.agents[1].sessionId == "b")
        #expect(store.agents[2].sessionId == "c")
    }

    @Test func sortByPriorityReordersCollapsedAgents() throws {
        // Create agents: oldest=working(blue), middle=waiting(orange), newest=permission(red)
        let oldest = Agent.fixture(sessionId: "a", pid: 300, status: .working, createdAt: 1000, updatedAt: 1000)
        let middle = Agent.fixture(sessionId: "b", pid: 301, status: .waiting, createdAt: 2000, updatedAt: 2000)
        let newest = Agent.fixture(sessionId: "c", pid: 302, status: .permission, createdAt: 3000, updatedAt: 3000)

        for agent in [oldest, middle, newest] {
            let data = try JSONEncoder().encode(agent)
            try data.write(to: tmpDir.appendingPathComponent("\(agent.sessionId).json"))
        }

        let store = AgentStore(statusDirectory: tmpDir, enableWatcher: false, isProcessAlive: { _ in true })
        store.hideWorkingAgents = false
        store.sortByPriority = false
        store.reload()

        // Default: sorted by age (oldest first)
        #expect(store.collapsedAgents.map(\.sessionId) == ["a", "b", "c"])

        // Priority sort: red(permission), orange(waiting), blue(working)
        store.sortByPriority = true
        #expect(store.collapsedAgents.map(\.sessionId) == ["c", "b", "a"])
    }

    @Test func sortByPriorityStableWithinSameStatus() throws {
        let older = Agent.fixture(sessionId: "x", pid: 400, status: .waiting, createdAt: 1000, updatedAt: 1000)
        let newer = Agent.fixture(sessionId: "y", pid: 401, status: .waiting, createdAt: 2000, updatedAt: 2000)

        for agent in [older, newer] {
            let data = try JSONEncoder().encode(agent)
            try data.write(to: tmpDir.appendingPathComponent("\(agent.sessionId).json"))
        }

        let store = AgentStore(statusDirectory: tmpDir, enableWatcher: false, isProcessAlive: { _ in true })
        store.sortByPriority = true
        store.reload()

        // Same status: newer (more recently updated) agent first (leftmost)
        #expect(store.collapsedAgents.map(\.sessionId) == ["y", "x"])
    }

    @Test func conductorOrderRanksTheHUDAndDemotesInFlight() throws {
        let working = Agent.fixture(sessionId: "a", pid: 300, status: .working, createdAt: 1000, updatedAt: 1000)
        let low = Agent.fixture(sessionId: "b", pid: 301, status: .waiting, createdAt: 2000, updatedAt: 2000)
        let high = Agent.fixture(sessionId: "c", pid: 302, status: .permission, createdAt: 3000, updatedAt: 3000)
        let running = Agent.fixture(sessionId: "d", pid: 303, status: .waiting, createdAt: 4000, updatedAt: 4000)

        for agent in [working, low, high, running] {
            let data = try JSONEncoder().encode(agent)
            try data.write(to: tmpDir.appendingPathComponent("\(agent.sessionId).json"))
        }

        let store = AgentStore(statusDirectory: tmpDir, enableWatcher: false, isProcessAlive: { _ in true })
        store.hideWorkingAgents = false
        store.sortByPriority = false
        store.conductorHUDEnabled = false
        store.reload()
        store.conductorRanks = [high.id: 90, low.id: 20, running.id: 80]
        store.conductorInFlightIds = [running.id]

        // Off by default: the Conductor's numbers change nothing.
        #expect(store.collapsedAgents.map(\.sessionId) == ["a", "b", "c", "d"])

        store.conductorHUDEnabled = true
        // Ranked first, highest rank first; the unranked working session
        // trails. The in-flight session is dropped entirely from the compact
        // row (no room to explain a dim) but still shows, demoted, in the
        // expanded view.
        #expect(store.collapsedAgents.map(\.sessionId) == ["c", "b", "a"])
        #expect(store.sortedTopLevelAgents.map(\.sessionId) == ["c", "b", "a", "d"])
        #expect(store.conductorDemotedIds == [running.id])
        store.conductorHUDEnabled = false
        #expect(store.conductorDemotedIds.isEmpty)
    }

    @Test func orchestratorTagExemptsSessionFromAutomaticHidingButNotSnoozeOrConductor() throws {
        let monitor = Agent.fixture(
            sessionId: "orch-monitor", pid: 710, status: .waiting,
            waitReason: "done", monitorActive: true
        )
        let working = Agent.fixture(sessionId: "orch-working", pid: 711, status: .working)
        let inFlight = Agent.fixture(sessionId: "orch-inflight", pid: 712, status: .waiting)
        for agent in [monitor, working, inFlight] {
            try JSONEncoder().encode(agent).write(to: tmpDir.appendingPathComponent("\(agent.sessionId).json"))
        }

        let store = AgentStore(statusDirectory: tmpDir, enableWatcher: false, isProcessAlive: { _ in true })
        store.hideWorkingAgents = true
        store.conductorHUDEnabled = true
        store.reload()
        store.conductorInFlightIds = [inFlight.id]

        // Untagged: every automatic rule hides its session.
        #expect(store.collapsedAgents.isEmpty)

        store.orchestratorTaggedSessionIds = [monitor.sessionId, working.sessionId, inFlight.sessionId]
        // The Conductor still hides an orchestrator it judged in flight.
        #expect(Set(store.collapsedAgents.map(\.sessionId)) == ["orch-monitor", "orch-working"])
        #expect(store.conductorDemotedIds == [inFlight.id])
        #expect(store.sortedTopLevelAgents.last?.sessionId == "orch-inflight")

        store.conductorInFlightIds = []
        #expect(Set(store.collapsedAgents.map(\.sessionId)) == ["orch-monitor", "orch-working", "orch-inflight"])

        // A manual snooze still hides an orchestrator.
        store.snooze(store.agents.first { $0.sessionId == "orch-monitor" }!)
        #expect(!store.collapsedAgents.map(\.sessionId).contains("orch-monitor"))
    }

    @Test func timedOrchestrateOptOutRecordsRelinkTimeAndClearsOnResume() throws {
        let worker = Agent.fixture(sessionId: "worker", pid: 720, status: .waiting)
        let store = AgentStore(statusDirectory: tmpDir, enableWatcher: false, isProcessAlive: { _ in true })

        store.stopOrchestrating(worker, for: .oneHour)
        #expect(store.orchestrateOptedOutIds == [worker.id])
        #expect(store.orchestrateOptOutUntil[worker.id] != nil)

        store.stopOrchestrating(worker, for: .indefinite)
        #expect(store.orchestrateOptedOutIds == [worker.id])
        #expect(store.orchestrateOptOutUntil[worker.id] == nil)

        store.resumeOrchestrating(worker)
        #expect(store.orchestrateOptedOutIds.isEmpty)
    }

    @Test func manualSnoozesPersistAcrossRestarts() throws {
        let timed = Agent.fixture(sessionId: "snz-timed", pid: 730, status: .waiting, statusChangedAt: 1000)
        let forever = Agent.fixture(sessionId: "snz-forever", pid: 731, status: .waiting, statusChangedAt: 1000)
        let nextMessage = Agent.fixture(sessionId: "snz-next", pid: 732, status: .waiting, statusChangedAt: 1000)
        let moved = Agent.fixture(sessionId: "snz-moved", pid: 733, status: .waiting, statusChangedAt: 1000)
        for agent in [timed, forever, nextMessage, moved] {
            try JSONEncoder().encode(agent).write(to: tmpDir.appendingPathComponent("\(agent.sessionId).json"))
        }
        let snoozeFile = tmpDir.appendingPathComponent("state/snoozes.json")

        let first = AgentStore(statusDirectory: tmpDir, enableWatcher: false, snoozeFileURL: snoozeFile, isProcessAlive: { _ in true })
        first.snooze(timed, for: .oneHour)
        first.snooze(forever, for: .indefinite)
        first.snooze(nextMessage, for: .untilNextMessage)
        first.snooze(moved, for: .untilNextMessage)

        // While the app is not running, one session moves on to a new turn.
        var movedOn = moved
        movedOn.status = .working
        movedOn.statusChangedAt = 2000
        try JSONEncoder().encode(movedOn).write(to: tmpDir.appendingPathComponent("\(moved.sessionId).json"))

        let second = AgentStore(statusDirectory: tmpDir, enableWatcher: false, snoozeFileURL: snoozeFile, isProcessAlive: { _ in true })
        #expect(second.snoozedSessionIds == [timed.id, forever.id, nextMessage.id])
        #expect(second.indefiniteSnoozeIds == [forever.id])
        #expect(second.snoozeUntil[timed.id] == first.snoozeUntil[timed.id])
        #expect(second.snoozedAt[forever.id] != nil)

        second.unsnooze(timed)
        let third = AgentStore(statusDirectory: tmpDir, enableWatcher: false, snoozeFileURL: snoozeFile, isProcessAlive: { _ in true })
        #expect(third.snoozedSessionIds == [forever.id, nextMessage.id])
    }

    @Test func expiredCompactionShowsPreCompactionState() throws {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let startedAt = nowMs - Agent.compactionTimeoutMs - 1000
        var stuck = Agent.fixture(
            sessionId: "cmp-stuck", pid: 740, status: .compacting,
            updatedAt: startedAt, statusChangedAt: startedAt
        )
        stuck.preCompact = PreCompactState(status: .waiting, waitReason: "done", statusChangedAt: 1000)
        var running = Agent.fixture(
            sessionId: "cmp-running", pid: 741, status: .compacting,
            updatedAt: nowMs, statusChangedAt: nowMs
        )
        running.preCompact = PreCompactState(status: .waiting, waitReason: "done", statusChangedAt: 1000)
        for agent in [stuck, running] {
            try JSONEncoder().encode(agent).write(to: tmpDir.appendingPathComponent("\(agent.sessionId).json"))
        }

        let store = AgentStore(statusDirectory: tmpDir, enableWatcher: false, isProcessAlive: { _ in true })
        let loadedStuck = store.agents.first { $0.sessionId == "cmp-stuck" }
        #expect(loadedStuck?.status == .waiting)
        #expect(loadedStuck?.waitReason == "done")
        #expect(loadedStuck?.statusChangedAt == 1000)
        #expect(store.agents.first { $0.sessionId == "cmp-running" }?.status == .compacting)
    }

    @Test func backgroundCompactionKeepsSnooze() throws {
        let idle = Agent.fixture(sessionId: "cmp-snz", pid: 742, status: .waiting, waitReason: "done", statusChangedAt: 1000)
        let file = tmpDir.appendingPathComponent("\(idle.sessionId).json")
        try JSONEncoder().encode(idle).write(to: file)
        let store = AgentStore(statusDirectory: tmpDir, enableWatcher: false, isProcessAlive: { _ in true })
        store.snooze(idle, for: .untilNextMessage)

        var compacting = idle
        compacting.status = .compacting
        compacting.statusChangedAt = 2000
        compacting.preCompact = PreCompactState(status: .waiting, waitReason: "done", statusChangedAt: 1000)
        try JSONEncoder().encode(compacting).write(to: file)
        store.reload()
        #expect(store.snoozedSessionIds.contains(idle.id))

        try JSONEncoder().encode(idle).write(to: file)
        store.reload()
        #expect(store.snoozedSessionIds.contains(idle.id))
    }

    @Test func buildsChildRelationshipsFromParentSessionId() throws {
        let parent = Agent.fixture(sessionId: "parent", pid: 200, status: .working, updatedAt: 1000)
        let child = Agent.fixture(sessionId: "child", pid: 201, status: .working, parentSessionId: "parent", updatedAt: 1000)

        for agent in [parent, child] {
            let data = try JSONEncoder().encode(agent)
            try data.write(to: tmpDir.appendingPathComponent("\(agent.sessionId).json"))
        }

        let store = AgentStore(statusDirectory: tmpDir, enableWatcher: false, isProcessAlive: { _ in true })
        store.reload()

        #expect(store.childSessionIds[parent.id] == [child.id])
        #expect(store.topLevelAgents.count == 1)
        #expect(store.topLevelAgents.first?.sessionId == "parent")
    }

    @Test func hidesHeadlessClaudeInvocations() throws {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let interactive = Agent.fixture(sessionId: "interactive", pid: 1001, status: .working, updatedAt: nowMs)
        let headless = Agent.fixture(sessionId: "headless", pid: 2002, status: .working, updatedAt: nowMs)
        let subagent = Agent.fixture(sessionId: "sub", pid: 0, status: .working, parentSessionId: "interactive", updatedAt: nowMs)
        for agent in [interactive, headless, subagent] {
            let data = try JSONEncoder().encode(agent)
            try data.write(to: tmpDir.appendingPathComponent("\(agent.sessionId).json"))
        }

        let store = AgentStore(
            statusDirectory: tmpDir,
            enableWatcher: false,
            isProcessAlive: { _ in true },
            isHeadlessInvocation: { pid in pid == 2002 }
        )
        store.reload()

        let ids = Set(store.agents.map(\.sessionId))
        #expect(ids == ["interactive", "sub"])
    }

    @Test func sweepsStaleSubagentAfterParentTransitions() throws {
        // Reported bug: a finished subagent (SubagentStop missed) stays blue
        // because its pid-0 file is stuck at `working`. The parent has resumed
        // its own turn — here into `permission`, not `waiting` — after the
        // child last updated, so the orphaned child must be pruned.
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let parent = Agent.fixture(
            sessionId: "parent", pid: 500, status: .permission,
            updatedAt: nowMs, statusChangedAt: nowMs
        )
        let staleChild = Agent.fixture(
            sessionId: "child", pid: 0, status: .working,
            parentSessionId: "parent", updatedAt: nowMs - 20_000
        )
        for agent in [parent, staleChild] {
            let data = try JSONEncoder().encode(agent)
            try data.write(to: tmpDir.appendingPathComponent("\(agent.sessionId).json"))
        }

        let store = AgentStore(statusDirectory: tmpDir, enableWatcher: false, isProcessAlive: { _ in true })
        store.reload()

        let ids = Set(store.agents.map(\.sessionId))
        #expect(ids == ["parent"])
        #expect(store.childSessionIds[parent.id] == nil)
    }

    @Test func keepsActiveSubagentNewerThanParentTransition() throws {
        // Guard the protection invariant: an actively-working child whose
        // updatedAt is newer than the parent's last transition is NOT orphaned,
        // even when the parent briefly sits in `permission`.
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let parent = Agent.fixture(
            sessionId: "parent", pid: 600, status: .permission,
            updatedAt: nowMs - 5_000, statusChangedAt: nowMs - 5_000
        )
        let activeChild = Agent.fixture(
            sessionId: "child", pid: 0, status: .working,
            parentSessionId: "parent", updatedAt: nowMs
        )
        for agent in [parent, activeChild] {
            let data = try JSONEncoder().encode(agent)
            try data.write(to: tmpDir.appendingPathComponent("\(agent.sessionId).json"))
        }

        let store = AgentStore(statusDirectory: tmpDir, enableWatcher: false, isProcessAlive: { _ in true })
        store.reload()

        #expect(store.childSessionIds[parent.id] == [activeChild.id])
    }

    @Test func monitorActiveFlagGoesQuietWhenDoneAndSurvivesLaterToolUse() throws {
        let sessionId = "monitor-\(UUID().uuidString)"
        var agent = Agent.fixture(
            sessionId: sessionId, pid: 700, status: .waiting,
            lastToolUse: "Monitor: {\"command\":\"tail -f log\",\"persistent\":true}",
            waitReason: "done",
            monitorActive: true
        )
        try JSONEncoder().encode(agent).write(to: tmpDir.appendingPathComponent("\(sessionId).json"))

        let store = AgentStore(statusDirectory: tmpDir, enableWatcher: false, isProcessAlive: { _ in true })
        store.reload()

        let loaded = try #require(store.agents.first)
        #expect(loaded.monitorActive)
        #expect(store.cronIsQuiet(loaded) == true)
        #expect(store.collapsedAgents.isEmpty) // quiet monitor session is auto-hidden

        // A later tool call overwrites lastToolUse, but monitorActive is a
        // durable flag set directly by the hook, so it survives independently
        // of lastToolUse until TaskStop clears it.
        agent.lastToolUse = "Edit: file.swift"
        try JSONEncoder().encode(agent).write(to: tmpDir.appendingPathComponent("\(sessionId).json"))
        store.reload()
        #expect(store.agents.first?.monitorActive == true)

        agent.lastToolUse = "TaskStop: {\"task_id\":\"abc\"}"
        agent.monitorActive = false
        try JSONEncoder().encode(agent).write(to: tmpDir.appendingPathComponent("\(sessionId).json"))
        store.reload()
        #expect(store.agents.first?.monitorActive == false)
    }

    @Test func expiredNonPersistentMonitorIsNotTreatedAsActive() throws {
        // A non-persistent Monitor self-terminates at its timeout with no
        // obligation on the agent to call TaskStop. If the app trusted the raw
        // monitorActive flag forever, a session like this would stay demoted
        // and clock-badged indefinitely even though the watch is long over.
        let sessionId = "monitor-expired-\(UUID().uuidString)"
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let agent = Agent.fixture(
            sessionId: sessionId, pid: 701, status: .waiting,
            lastMessage: "Deploy finished — success",
            waitReason: "done",
            monitorActive: true,
            monitorExpiresAt: nowMs - 60000
        )
        try JSONEncoder().encode(agent).write(to: tmpDir.appendingPathComponent("\(sessionId).json"))

        let store = AgentStore(statusDirectory: tmpDir, enableWatcher: false, isProcessAlive: { _ in true })
        store.reload()

        let loaded = try #require(store.agents.first)
        #expect(loaded.monitorActive) // raw flag is still (stale) true
        #expect(loaded.isMonitorActive == false) // but the expiry says otherwise
        #expect(store.cronIsQuiet(loaded) == false) // so it's not demoted as a quiet background task
        #expect(!store.collapsedAgents.isEmpty) // and shows up normally
    }

    @Test func indefiniteSnoozeHasNoWakeDate() throws {
        let agent = Agent.fixture(sessionId: "snooze-indef", status: .waiting)
        let data = try JSONEncoder().encode(agent)
        try data.write(to: tmpDir.appendingPathComponent("snooze-indef.json"))

        let store = AgentStore(statusDirectory: tmpDir, enableWatcher: false, isProcessAlive: { _ in true })
        store.reload()
        let loaded = try #require(store.agents.first)

        store.snooze(loaded, for: .indefinite)
        #expect(store.snoozedSessionIds.contains(loaded.id))
        #expect(store.snoozeUntil[loaded.id] == nil)
    }

    @Test func untilNextMessageSnoozeEndsOnStatusChange() throws {
        let url = tmpDir.appendingPathComponent("snooze-next.json")
        try JSONEncoder().encode(Agent.fixture(sessionId: "snooze-next", status: .waiting)).write(to: url)

        let store = AgentStore(statusDirectory: tmpDir, enableWatcher: false, isProcessAlive: { _ in true })
        store.reload()
        let loaded = try #require(store.agents.first)
        store.snooze(loaded, for: .untilNextMessage)

        try JSONEncoder().encode(Agent.fixture(sessionId: "snooze-next", status: .working)).write(to: url)
        store.reload()
        #expect(!store.snoozedSessionIds.contains(loaded.id))
    }

    @Test func indefiniteSnoozeSurvivesStatusChangeUntilManualWake() throws {
        let url = tmpDir.appendingPathComponent("snooze-forever.json")
        try JSONEncoder().encode(Agent.fixture(sessionId: "snooze-forever", status: .waiting)).write(to: url)

        let store = AgentStore(statusDirectory: tmpDir, enableWatcher: false, isProcessAlive: { _ in true })
        store.reload()
        let loaded = try #require(store.agents.first)
        store.snooze(loaded, for: .indefinite)

        try JSONEncoder().encode(Agent.fixture(sessionId: "snooze-forever", status: .permission)).write(to: url)
        store.reload()
        #expect(store.snoozedSessionIds.contains(loaded.id))
        #expect(store.indefiniteSnoozeIds.contains(loaded.id))

        store.unsnooze(loaded)
        #expect(!store.snoozedSessionIds.contains(loaded.id))
        #expect(!store.indefiniteSnoozeIds.contains(loaded.id))
    }

    @Test func timedSnoozeRecordsWakeDate() throws {
        let agent = Agent.fixture(sessionId: "snooze-timed", status: .waiting)
        let data = try JSONEncoder().encode(agent)
        try data.write(to: tmpDir.appendingPathComponent("snooze-timed.json"))

        let store = AgentStore(statusDirectory: tmpDir, enableWatcher: false, isProcessAlive: { _ in true })
        store.reload()
        let loaded = try #require(store.agents.first)

        store.snooze(loaded, for: .thirtyMinutes)
        #expect(store.snoozedSessionIds.contains(loaded.id))
        let wakeDate = try #require(store.snoozeUntil[loaded.id])
        #expect(wakeDate.timeIntervalSinceNow > 29 * 60)
        #expect(wakeDate.timeIntervalSinceNow <= 30 * 60)

        store.unsnooze(loaded)
        #expect(!store.snoozedSessionIds.contains(loaded.id))
        #expect(store.snoozeUntil[loaded.id] == nil)
    }
}
