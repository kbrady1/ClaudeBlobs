import Testing
import Foundation
@testable import ClaudeBlobsLib

@Suite("Hide idle agents")
struct IdleHidingTests {
    let tmpDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("hud-idle-test-\(UUID().uuidString)")

    init() throws {
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    }

    private var nowMs: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
    /// A time `fraction` of the "Idle After" threshold ago.
    private func idleFor(_ fraction: Double) -> Int64 {
        nowMs - Int64(Double(AgentStaleness.idleThreshold * 1000) * fraction)
    }

    private func makeStore(_ agents: [Agent], hideIdle: Bool = true) throws -> AgentStore {
        for agent in agents {
            try JSONEncoder().encode(agent).write(to: tmpDir.appendingPathComponent("\(agent.sessionId).json"))
        }
        let store = AgentStore(statusDirectory: tmpDir, enableWatcher: false, isProcessAlive: { _ in true })
        store.hideIdleAgents = hideIdle
        store.reload()
        return store
    }

    @Test func hidesAgentsPastTheIdleThreshold() throws {
        let store = try makeStore([
            Agent.fixture(sessionId: "fresh", pid: 100, status: .waiting, waitReason: "done", updatedAt: idleFor(0.1)),
            Agent.fixture(sessionId: "xeyes", pid: 101, status: .waiting, waitReason: "done", updatedAt: idleFor(0.75)),
            Agent.fixture(sessionId: "idle", pid: 102, status: .waiting, waitReason: "done", updatedAt: idleFor(1.1)),
            Agent.fixture(sessionId: "stuck", pid: 103, status: .working, updatedAt: idleFor(3)),
        ])

        #expect(Set(store.sortedTopLevelAgents.map(\.sessionId)) == ["fresh", "xeyes"])
        #expect(Set(store.collapsedAgents.map(\.sessionId)) == ["fresh", "xeyes"])
        // Hidden from the HUD only; the store still tracks them.
        #expect(store.agents.count == 4)
    }

    @Test func showsEverythingWhenTurnedOff() throws {
        let store = try makeStore([
            Agent.fixture(sessionId: "idle", pid: 100, status: .waiting, waitReason: "done", updatedAt: idleFor(3)),
        ], hideIdle: false)

        #expect(store.sortedTopLevelAgents.map(\.sessionId) == ["idle"])
        #expect(store.collapsedAgents.map(\.sessionId) == ["idle"])
    }

    @Test func offByDefault() {
        let store = AgentStore(statusDirectory: tmpDir, enableWatcher: false, isProcessAlive: { _ in true })
        #expect(store.hideIdleAgents == false)
    }

    @Test func keepsAgentsAskingForPermission() throws {
        let store = try makeStore([
            Agent.fixture(sessionId: "perm", pid: 100, status: .permission, updatedAt: idleFor(3)),
        ])

        #expect(store.sortedTopLevelAgents.map(\.sessionId) == ["perm"])
        #expect(store.collapsedAgents.map(\.sessionId) == ["perm"])
    }

    @Test func keepsParentWhoseSubAgentIsActive() throws {
        let store = try makeStore([
            Agent.fixture(sessionId: "parent", pid: 200, status: .delegating, updatedAt: idleFor(2)),
            Agent.fixture(sessionId: "child", pid: 201, status: .working, parentSessionId: "parent", updatedAt: idleFor(0.01)),
        ])

        #expect(store.sortedTopLevelAgents.map(\.sessionId) == ["parent"])
    }

    @Test func reappearsAfterNewActivity() throws {
        var agent = Agent.fixture(sessionId: "s", pid: 100, status: .waiting, waitReason: "done", updatedAt: idleFor(2))
        let store = try makeStore([agent])
        #expect(store.sortedTopLevelAgents.isEmpty)

        agent.updatedAt = nowMs
        try JSONEncoder().encode(agent).write(to: tmpDir.appendingPathComponent("s.json"))
        store.reload()
        #expect(store.sortedTopLevelAgents.map(\.sessionId) == ["s"])
    }
}
