import Foundation
import Combine
import SwiftUI

struct AgentStatusSource: Equatable {
    let provider: AgentProvider
    let directoryURL: URL
}

final class AgentStore: ObservableObject {
    @Published var agents: [Agent] = []
    @Published var snoozedSessionIds: Set<String> = [] {
        didSet { saveSnoozes() }
    }
    /// Wake time for timed snoozes. Absent for untimed snoozes and unsnoozed agents.
    @Published var snoozeUntil: [String: Date] = [:] {
        didSet { saveSnoozes() }
    }
    /// Snoozes that a status change does not end. Only a manual wake ends them.
    @Published var indefiniteSnoozeIds: Set<String> = [] {
        didSet { saveSnoozes() }
    }
    @Published var snoozedAt: [String: Date] = [:] {
        didSet { saveSnoozes() }
    }
    /// Where snoozes persist across launches. Nil turns persistence off.
    private let snoozeFileURL: URL?
    /// Last bytes written to `snoozeFileURL`, so an unchanged state is not rewritten.
    private var lastSavedSnoozeData: Data?
    /// Suppresses saves while `loadSnoozes()` sets the snooze properties one by one.
    private var isRestoringSnoozes = false
    private var snoozeTimers: [String: DispatchWorkItem] = [:]
    /// Session IDs that have an active cron/loop schedule. Persisted across launches.
    @Published var cronSessionIds: Set<String> = {
        Set(UserDefaults.standard.stringArray(forKey: "cronSessionIds") ?? [])
    }() {
        didSet { UserDefaults.standard.set(Array(cronSessionIds), forKey: "cronSessionIds") }
    }
    /// Parent session ID → child session IDs (sub-agents linked by PID ancestry)
    @Published var childSessionIds: [String: [String]] = [:]
    /// Cached host app icons per PID (resolved once per agent).
    @Published var hostAppIcons: [Int: NSImage] = [:]
    /// Superset workspace ID -> workspace name, refreshed periodically via the `superset` CLI.
    @Published var supersetWorkspaceNames: [String: String] = [:]
    private var workspaceNameRefreshTimer: Timer?

    /// Tracks the last-seen status per session so we can unsnooze on change.
    private var lastSeenStatus: [String: AgentStatus] = [:]
    /// Tracks the last-seen statusChangedAt per session so a new turn into the
    /// same alerting status (e.g. another `permission` ask) still unsnoozes.
    private var lastSeenStatusChangedAt: [String: Int64] = [:]
    private var lastSeenEffectiveStatus: [String: AgentStatus] = [:]
    private var peekTimer: DispatchWorkItem?
    /// Reloads when the earliest stuck compaction expires, because no status
    /// file write may arrive to trigger a reload.
    private var compactionTimeoutTimer: DispatchWorkItem?

    var ntfyScheduler: NtfyScheduler?
    var soundPlayer: SoundPlayer?

    /// Reads which sessions an `/orchestrate` run is driving. Set by the app at
    /// launch; nil in tests that do not exercise orchestration.
    /// Assigned after `init`, so the first `reload()` runs without it. Re-joining
    /// here is what claims the workers that first pass could not see a unit for.
    var orchestrateStore: OrchestrateStore? {
        didSet {
            // "Needs you" cards rewrite the published agents, so they need the
            // status files read again. Otherwise joining the units is enough.
            if orchestrateStore?.snapshot.needsYouByWorkspace ?? [:] != appliedNeedsYou {
                reload()
            } else {
                applyOrchestrateSnapshot(to: agents)
            }
            // `dropFirst`: the lines above already applied the current snapshot.
            // Its delayed copy raced a `reload()` that ran in between.
            orchestrateSubscription = orchestrateStore?.$snapshot
                .dropFirst()
                .receive(on: RunLoop.main)
                .sink { [weak self] snapshot in
                    guard let self else { return }
                    // "Needs you" cards rewrite the published agents, so a
                    // change in them needs the raw status files read again.
                    if snapshot.needsYouByWorkspace != self.appliedNeedsYou {
                        self.reload()
                    } else {
                        self.applyOrchestrateSnapshot(to: self.agents)
                    }
                }
        }
    }
    private var orchestrateSubscription: AnyCancellable?
    /// The "Needs you" cards the last `reload()` applied to `agents`.
    private var appliedNeedsYou: [String: [OrchestrateNeedsYouCard]] = [:]

    private let statusSources: [AgentStatusSource]
    private var watchers: [StatusFileWatcher] = []
    private let fileManager = FileManager.default
    private let isProcessAlive: (Int) -> Bool
    private let isHeadlessInvocation: (Int) -> Bool

    /// All session IDs that are children of another agent.
    private var subAgentIds: Set<String> {
        Set(childSessionIds.values.flatMap { $0 })
    }

    var collapsedAgents: [Agent] {
        let subs = subAgentIds
        var result = agents.filter {
            guard !snoozedSessionIds.contains($0.id), !subs.contains($0.id) else { return false }
            guard matchesHUDTagFilter($0), !isHiddenAsIdle($0) else { return false }
            // The loop, monitor, working, and orchestrated-worker rules never
            // hide an orchestrator. The Conductor still can, because it reads
            // whether the orchestrator's last message needs the developer.
            if isOrchestratorTagged($0) { return !isConductorDemoted($0) }
            let effective = effectiveStatus(of: $0)
            return (!hideWorkingAgents || effective.visibleWhenCollapsed)
                && !cronIsQuiet($0)
                // An orchestrated worker reports to its orchestrator, not to
                // the developer, so it stays out of the compact row entirely
                // until it needs a human.
                && !isOrchestrated($0)
                // The compact row has no room to explain itself, so a session the
                // Conductor already judged not-actionable is dropped outright here
                // rather than dimmed — the expanded view still shows it, dimmed.
                && !isConductorDemoted($0)
        }
        if usesConductorOrder {
            result.sort { conductorPrecedes($0, $1) }
        } else if sortByPriority {
            result.sort { priorityPrecedes($0, $1) }
        }
        return result
    }

    /// Sessions the expanded HUD should render as not-actionable-yet (dimmed).
    var conductorDemotedIds: Set<String> {
        guard conductorHUDEnabled else { return [] }
        return Set(agents.filter { isConductorDemoted($0) }.map(\.id))
    }

    /// The Conductor only orders the HUD once it has ranked something.
    private var usesConductorOrder: Bool { conductorHUDEnabled && !conductorRanks.isEmpty }

    /// True when the Conductor says work is still running in this session and
    /// the HUD is following the Conductor. Such a session is not actionable
    /// yet, so the HUD sorts it to the end and dims it rather than hiding it.
    /// Open "Needs you" cards win over an in-flight verdict, including one
    /// the Conductor made before the cards opened.
    func isConductorDemoted(_ agent: Agent) -> Bool {
        conductorHUDEnabled && conductorInFlightIds.contains(agent.id) && !agent.hasOrchestrateNeedsYou
    }

    /// Session IDs (`Agent.sessionId`) tagged as an orchestrator, mirrored from
    /// `TagStore`. Confirmed and inferred tags both count.
    @Published var orchestratorTaggedSessionIds: Set<String> = []

    /// Whether the session carries the orchestrator tag. The loop, monitor,
    /// wakeup, working, and orchestrated-worker rules never hide such a session.
    /// Only a manual snooze or a Conductor in-flight verdict hides it.
    func isOrchestratorTagged(_ agent: Agent) -> Bool {
        orchestratorTaggedSessionIds.contains(agent.sessionId)
    }

    /// Tag ids per session (`Agent.sessionId`), mirrored from `TagStore`.
    /// Confirmed and inferred tags both count.
    @Published var sessionTagIds: [String: Set<String>] = [:]

    /// The HUD tag filter, mirrored from `TagStore.hudFilter`. It hides
    /// non-matching sessions from the collapsed and expanded HUD.
    @Published var hudTagFilter = TagFilter()

    /// Whether the HUD tag filter lets this session through.
    func matchesHUDTagFilter(_ agent: Agent) -> Bool {
        hudTagFilter.matches(sessionTagIds: sessionTagIds[agent.sessionId] ?? [])
    }

    /// Whether an automatic rule pushes this session to the end of the
    /// expanded list. A manual snooze is not an automatic rule.
    private func isAutoDemoted(_ agent: Agent) -> Bool {
        if isOrchestratorTagged(agent) { return isConductorDemoted(agent) }
        return cronIsQuiet(agent) || isConductorDemoted(agent) || isOrchestrated(agent)
    }

    /// Existing HUD order: effective status priority, newest first within a tier.
    private func priorityPrecedes(_ a: Agent, _ b: Agent) -> Bool {
        let p0 = sortKey(for: a)
        let p1 = sortKey(for: b)
        if p0 != p1 { return p0 < p1 }
        // Within same priority: sort by when the agent entered this status
        return (a.statusChangedAt ?? a.updatedAt) > (b.statusChangedAt ?? b.updatedAt)
    }

    /// Conductor order: ranked sessions first, highest rank first. The
    /// Conductor ranks only sessions waiting on the developer, so everything
    /// else keeps the priority order behind them.
    private func conductorPrecedes(_ a: Agent, _ b: Agent) -> Bool {
        let demotedA = isConductorDemoted(a)
        let demotedB = isConductorDemoted(b)
        if demotedA != demotedB { return !demotedA }
        let rankA = conductorRanks[a.id]
        let rankB = conductorRanks[b.id]
        switch (rankA, rankB) {
        case let (.some(x), .some(y)):
            if x != y { return x > y }
            return priorityPrecedes(a, b)
        case (.some, .none): return true
        case (.none, .some): return false
        case (.none, .none): return priorityPrecedes(a, b)
        }
    }

    /// Top-level agents for expanded view (excludes sub-agents).
    var topLevelAgents: [Agent] {
        let subs = subAgentIds
        return agents.filter { !subs.contains($0.id) }
    }

    /// Top-level agents that pass the HUD tag filter and are not hidden as
    /// idle, sorted with snoozed and quiet cron sessions at the end.
    var sortedTopLevelAgents: [Agent] {
        let snoozed = snoozedSessionIds
        let prioritySort = sortByPriority
        let conductorSort = usesConductorOrder
        return topLevelAgents.filter { matchesHUDTagFilter($0) && !isHiddenAsIdle($0) }.sorted { a, b in
            let aDemoted = snoozed.contains(a.id) || isAutoDemoted(a)
            let bDemoted = snoozed.contains(b.id) || isAutoDemoted(b)
            if aDemoted != bDemoted { return !aDemoted }
            if conductorSort { return conductorPrecedes(a, b) }
            if prioritySort { return priorityPrecedes(a, b) }
            return false
        }
    }

    /// Returns the effective status for sorting/filtering (considers child sub-agents).
    private func effectiveStatus(of agent: Agent) -> AgentStatus {
        Agent.effectiveStatus(of: agent, children: children(of: agent.id))
    }

    /// Sort key: effective priority, with done agents demoted within the waiting tier.
    /// Waiting (not done) = 1, Waiting (done) = 1.5 (between waiting and starting).
    private func sortKey(for agent: Agent) -> Double {
        let base = Double(effectiveStatus(of: agent).sortPriority)
        if effectiveStatus(of: agent) == .waiting && agent.isDone { return base + 0.5 }
        return base
    }

    /// Returns child Agent objects for a given parent session ID.
    func children(of id: String) -> [Agent] {
        guard let ids = childSessionIds[id] else { return [] }
        return ids.compactMap { childId in agents.first { $0.id == childId } }
    }

    /// Whether the agent has an active cron/loop schedule.
    func isCronSession(_ agent: Agent) -> Bool {
        cronSessionIds.contains(agent.id)
    }

    /// Whether a cron session is in a quiet state (waiting+done, no errors) and should be auto-hidden.
    func cronIsQuiet(_ agent: Agent) -> Bool {
        if dismissedClockIds.contains(agent.id) { return false }
        // An orchestrator with open "Needs you" cards is never quiet.
        if agent.hasOrchestrateNeedsYou { return false }
        let isCron = cronSessionIds.contains(agent.id)
        let isWakeup = agent.isScheduledWakeup
        let isMonitor = agent.isMonitorActive
        guard isCron || isWakeup || isMonitor else { return false }
        let effective = effectiveStatus(of: agent)
        // Quiet = waiting+done with no tool failure, or compacting/starting/delegating
        if effective == .permission { return false }
        if effective == .working { return false }
        if effective == .waiting && !agent.isDone { return false }
        if agent.toolFailure != nil { return false }
        return true
    }

    func snooze(_ agent: Agent, for duration: SnoozeDuration = .untilNextMessage) {
        snoozeTimers[agent.id]?.cancel()
        snoozeTimers.removeValue(forKey: agent.id)
        snoozedSessionIds.insert(agent.id)
        snoozedAt[agent.id] = Date()
        ntfyScheduler?.cancelPending(for: agent.id)
        if duration == .indefinite {
            indefiniteSnoozeIds.insert(agent.id)
        } else {
            indefiniteSnoozeIds.remove(agent.id)
        }

        guard let wakeDate = duration.wakeDate() else {
            snoozeUntil.removeValue(forKey: agent.id)
            return
        }
        snoozeUntil[agent.id] = wakeDate
        scheduleSnoozeWake(id: agent.id, at: wakeDate)
    }

    private func scheduleSnoozeWake(id: String, at wakeDate: Date) {
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.snoozeTimers.removeValue(forKey: id)
            // Only auto-wake if this is still the same snooze (not replaced/cleared since).
            guard self.snoozeUntil[id] == wakeDate else { return }
            self.unsnooze(id: id)
        }
        snoozeTimers[id] = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, wakeDate.timeIntervalSinceNow), execute: workItem)
    }

    func unsnooze(_ agent: Agent) {
        unsnooze(id: agent.id)
    }

    private func unsnooze(id: String) {
        snoozedSessionIds.remove(id)
        snoozedAt.removeValue(forKey: id)
        snoozeUntil.removeValue(forKey: id)
        indefiniteSnoozeIds.remove(id)
        snoozeTimers[id]?.cancel()
        snoozeTimers.removeValue(forKey: id)
    }

    // MARK: - Snooze persistence

    static var defaultSnoozeFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("ClaudeBlobs/snoozes.json")
    }

    private struct SnoozeSnapshot: Codable {
        var snoozedIds: [String]
        var snoozeUntil: [String: Date]
        var indefiniteIds: [String]
        var snoozedAt: [String: Date]
        /// Status and `statusChangedAt` each snoozed session had at save time.
        /// Restoring them lets the first reload end an until-next-message
        /// snooze whose session moved on while the app was not running.
        var lastStatus: [String: AgentStatus]
        var lastStatusChangedAt: [String: Int64]
    }

    private func saveSnoozes() {
        guard let snoozeFileURL, !isRestoringSnoozes else { return }
        let ids = snoozedSessionIds
        let snapshot = SnoozeSnapshot(
            snoozedIds: ids.sorted(),
            snoozeUntil: snoozeUntil,
            indefiniteIds: indefiniteSnoozeIds.sorted(),
            snoozedAt: snoozedAt,
            lastStatus: lastSeenStatus.filter { ids.contains($0.key) },
            lastStatusChangedAt: lastSeenStatusChangedAt.filter { ids.contains($0.key) }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(snapshot), data != lastSavedSnoozeData else { return }
        try? fileManager.createDirectory(
            at: snoozeFileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        do {
            try data.write(to: snoozeFileURL, options: .atomic)
            lastSavedSnoozeData = data
        } catch {
            DebugLog.shared.log("Snooze save failed: \(error.localizedDescription)")
        }
    }

    /// Restores snoozes saved by an earlier launch. A timed snooze whose wake
    /// time has passed is dropped. The first `reload()` drops snoozes for
    /// sessions that no longer exist.
    private func loadSnoozes() {
        guard let snoozeFileURL, let data = try? Data(contentsOf: snoozeFileURL) else { return }
        guard let snapshot = try? JSONDecoder().decode(SnoozeSnapshot.self, from: data) else {
            CorruptFile.quarantine(snoozeFileURL, store: "AgentStore snoozes")
            return
        }
        isRestoringSnoozes = true
        defer {
            isRestoringSnoozes = false
            saveSnoozes()
        }
        let now = Date()
        let expired = Set(snapshot.snoozeUntil.filter { $0.value <= now }.keys)
        let ids = Set(snapshot.snoozedIds).subtracting(expired)
        snoozedSessionIds = ids
        indefiniteSnoozeIds = Set(snapshot.indefiniteIds).intersection(ids)
        snoozedAt = snapshot.snoozedAt.filter { ids.contains($0.key) }
        snoozeUntil = snapshot.snoozeUntil.filter { ids.contains($0.key) }
        for (id, status) in snapshot.lastStatus where ids.contains(id) {
            lastSeenStatus[id] = status
        }
        for (id, changedAt) in snapshot.lastStatusChangedAt where ids.contains(id) {
            lastSeenStatusChangedAt[id] = changedAt
        }
        for (id, wakeDate) in snoozeUntil {
            scheduleSnoozeWake(id: id, at: wakeDate)
        }
    }

    func dismiss(_ agent: Agent) {
        ntfyScheduler?.reset(for: agent.id)
        if let statusDirectory = statusDirectory(for: agent.provider) {
            try? fileManager.removeItem(
                at: statusDirectory.appendingPathComponent("\(agent.sessionId).json")
            )
        }
        reload()
    }

    func dismissAll() {
        let now = Date()
        for agent in agents {
            snoozedSessionIds.insert(agent.id)
            if snoozedAt[agent.id] == nil { snoozedAt[agent.id] = now }
        }
    }

    /// Sessions an `/orchestrate` run is driving, joined from the run's own
    /// shared state by Superset terminal id. Refreshed by `OrchestrateStore`
    /// on every registry change. The registry is the only source: a session's
    /// own output never decides whether an orchestrator is driving it.
    @Published var orchestratedSessionIds: Set<String> = []

    /// The unit driving each orchestrated session, keyed by `Agent.id`. Carries
    /// the ticket and stage the board and the Conductor show.
    @Published var orchestrateUnits: [String: OrchestrateUnit] = [:]

    /// Sessions the developer has taken back from their orchestrator by hand.
    /// Such a session is treated as an ordinary session again until the
    /// developer hands it back.
    @Published var orchestrateOptedOutIds: Set<String> = []
    /// Re-link time for timed opt-outs. Absent for indefinite and
    /// until-next-message opt-outs.
    @Published var orchestrateOptOutUntil: [String: Date] = [:]
    /// Opt-outs that end on the session's next status change.
    private var orchestrateOptOutUntilNextMessageIds: Set<String> = []
    private var orchestrateOptOutTimers: [String: DispatchWorkItem] = [:]

    /// Whether this session is an `/orchestrate` worker the board should park
    /// out of the way. False once the worker needs a human, or once the
    /// developer has opted it out.
    func isOrchestrated(_ agent: Agent) -> Bool {
        BoardModel.isOrchestrated(
            agent,
            orchestratedIds: orchestratedSessionIds,
            optedOutIds: orchestrateOptedOutIds,
            unit: orchestrateUnits[agent.id],
            effectiveStatus: effectiveStatus(of: agent)
        )
    }

    /// Whether the session belongs to a live `/orchestrate` run, even when the
    /// run has handed it back to the developer (paused, silent, or asking
    /// permission). Drives the link badge, not hiding.
    func isOrchestrateLinked(_ agent: Agent) -> Bool {
        orchestrateUnits[agent.id]?.isLinked ?? false
    }

    /// The `/orchestrate` unit driving this session, when one does.
    func orchestrateUnit(for agent: Agent) -> OrchestrateUnit? {
        orchestrateUnits[agent.id]
    }

    /// Joins the current registry snapshot onto the loaded sessions.
    ///
    /// A session is orchestrated when a live run claims its Superset terminal
    /// and the unit is still being driven. A unit that has merged, been dropped
    /// or been paused hands its worker back to the developer, so it falls out
    /// of the set here and the developer's own opt-out is cleared with it.
    private func applyOrchestrateSnapshot(to loaded: [Agent]) {
        var units: [String: OrchestrateUnit] = [:]
        var next: Set<String> = []

        for agent in loaded {
            guard let unit = orchestrateStore?.snapshot.unit(forTerminal: agent.supersetTerminal) else { continue }
            units[agent.id] = unit
            if unit.isDriven { next.insert(agent.id) }
        }

        // A worker handed back is no longer opted out of anything.
        for id in orchestrateOptedOutIds.subtracting(next) {
            clearOrchestrateOptOut(id: id)
        }

        if orchestrateUnits != units { orchestrateUnits = units }
        if orchestratedSessionIds != next {
            let added = next.subtracting(orchestratedSessionIds)
            let removed = orchestratedSessionIds.subtracting(next)
            for id in added {
                DebugLog.shared.log("Orchestrate claimed \(id): \(units[id]?.label ?? "no unit")")
            }
            for id in removed {
                DebugLog.shared.log("Orchestrate released \(id): \(units[id]?.label ?? "no live run")")
            }
            orchestratedSessionIds = next
        }
    }

    /// Takes an orchestrated worker back: it returns to its normal column and
    /// to the HUD. The worker re-links to its orchestrator when `duration`
    /// ends. `.untilNextMessage` ends on the next status change.
    /// `.indefinite` ends only on a manual hand-back.
    func stopOrchestrating(_ agent: Agent, for duration: SnoozeDuration = .indefinite) {
        clearOrchestrateOptOut(id: agent.id)
        orchestrateOptedOutIds.insert(agent.id)
        if duration == .untilNextMessage {
            orchestrateOptOutUntilNextMessageIds.insert(agent.id)
        }
        guard let relinkDate = duration.wakeDate() else { return }
        orchestrateOptOutUntil[agent.id] = relinkDate

        let id = agent.id
        let workItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.orchestrateOptOutTimers.removeValue(forKey: id)
            // Only re-link if this is still the same opt-out.
            guard self.orchestrateOptOutUntil[id] == relinkDate else { return }
            self.clearOrchestrateOptOut(id: id)
        }
        orchestrateOptOutTimers[id] = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, relinkDate.timeIntervalSinceNow), execute: workItem)
    }

    /// Hands a session back to its orchestrator after an opt-out.
    func resumeOrchestrating(_ agent: Agent) {
        clearOrchestrateOptOut(id: agent.id)
    }

    private func clearOrchestrateOptOut(id: String) {
        orchestrateOptedOutIds.remove(id)
        orchestrateOptOutUntil.removeValue(forKey: id)
        orchestrateOptOutUntilNextMessageIds.remove(id)
        orchestrateOptOutTimers[id]?.cancel()
        orchestrateOptOutTimers.removeValue(forKey: id)
    }

    /// Sessions whose clock badge has been hand-dismissed. Treated as no-longer-cron
    /// for visibility/sort purposes and the badge is hidden.
    @Published var dismissedClockIds: Set<String> = []

    /// Dismisses the clock badge for an agent: clears any cron association and
    /// suppresses the badge until the agent re-enters a clock-bearing state.
    func dismissClock(for agent: Agent) {
        cronSessionIds.remove(agent.id)
        dismissedClockIds.insert(agent.id)
    }

    /// User-chosen status overrides per session id. Cleared when the agent
    /// reports a different raw status than what was overridden, or when the
    /// agent disappears.
    @Published var statusOverrides: [String: AgentStatus] = [:]
    /// Raw status seen at the moment the override was applied; used to detect
    /// when the agent's own state has moved on so we can drop the override.
    private var statusOverrideAnchors: [String: AgentStatus] = [:]
    /// Raw status from the most recent reload (pre-override application).
    private var rawStatusByAgentId: [String: AgentStatus] = [:]

    func setStatusOverride(_ status: AgentStatus, for agent: Agent) {
        snoozedSessionIds.remove(agent.id)
        indefiniteSnoozeIds.remove(agent.id)
        statusOverrides[agent.id] = status
        statusOverrideAnchors[agent.id] = rawStatusByAgentId[agent.id] ?? agent.status
    }

    func clearStatusOverride(for agent: Agent) {
        statusOverrides.removeValue(forKey: agent.id)
        statusOverrideAnchors.removeValue(forKey: agent.id)
    }

    // MARK: - Custom Names

    @Published var customNames: [String: String] = {
        (UserDefaults.standard.dictionary(forKey: "customAgentNames") as? [String: String]) ?? [:]
    }()

    func setCustomName(_ name: String, for agent: Agent) {
        customNames[agent.sessionId] = name
        UserDefaults.standard.set(customNames, forKey: "customAgentNames")
    }

    func clearCustomName(for agent: Agent) {
        customNames.removeValue(forKey: agent.sessionId)
        UserDefaults.standard.set(customNames, forKey: "customAgentNames")
    }

    func displayName(for agent: Agent) -> String {
        agent.displayLabel(customName: customNames[agent.sessionId], workspaceNames: supersetWorkspaceNames)
    }

    @Published var hideWorkingAgents: Bool = UserDefaults.standard.bool(forKey: "hideWorkingAgents") {
        didSet { UserDefaults.standard.set(hideWorkingAgents, forKey: "hideWorkingAgents") }
    }

    /// Hides sessions that have passed the "Idle After" time
    /// (`AgentStaleness.idleThreshold`), the gray X-eyed blobs. Off by
    /// default. The menu toggle saves it, not this property, so a test that
    /// turns it on does not leak the setting into other tests running in the
    /// same process.
    @Published var hideIdleAgents: Bool = UserDefaults.standard.bool(forKey: "hideIdleAgents")

    /// Whether "Hide Idle Agents" removes this session from the HUD. Activity
    /// is the newest `updatedAt` of the session and its sub-agents, so a parent
    /// waiting on a busy sub-agent stays visible. A session asking for
    /// permission or with open "Needs you" cards is never hidden. Any new hook
    /// write refreshes `updatedAt`, which brings the session back.
    func isHiddenAsIdle(_ agent: Agent, now: Date = Date()) -> Bool {
        guard hideIdleAgents else { return false }
        if agent.hasOrchestrateNeedsYou { return false }
        if effectiveStatus(of: agent) == .permission { return false }
        let lastActivity = children(of: agent.id).map(\.updatedAt).reduce(agent.updatedAt, max)
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        return nowMs - lastActivity > AgentStaleness.idleThreshold * 1000
    }

    @Published var hideWhileCollapsed: Bool = UserDefaults.standard.bool(forKey: "hideWhileCollapsed") {
        didSet { UserDefaults.standard.set(hideWhileCollapsed, forKey: "hideWhileCollapsed") }
    }

    @Published var appIconVisibility: AppIconVisibility = AppIconVisibility(
        rawValue: UserDefaults.standard.string(forKey: "appIconVisibility") ?? ""
    ) ?? .expanded {
        didSet { UserDefaults.standard.set(appIconVisibility.rawValue, forKey: "appIconVisibility") }
    }

    @Published var screenPlacement: ScreenPlacement = ScreenPlacement(
        rawValue: UserDefaults.standard.string(forKey: "screenPlacement") ?? ""
    ) ?? .primaryOnly {
        didSet { UserDefaults.standard.set(screenPlacement.rawValue, forKey: "screenPlacement") }
    }

    @Published var sortByPriority: Bool = UserDefaults.standard.bool(forKey: "sortByPriority") {
        didSet { UserDefaults.standard.set(sortByPriority, forKey: "sortByPriority") }
    }

    /// When true the HUD borrows the Conductor's order and drops the sessions
    /// the Conductor marked in flight.
    @Published var conductorHUDEnabled: Bool = UserDefaults.standard.bool(forKey: "conductorHUDEnabled") {
        didSet { UserDefaults.standard.set(conductorHUDEnabled, forKey: "conductorHUDEnabled") }
    }

    /// Conductor rank per session id, mirrored from `ConductorStore`.
    @Published var conductorRanks: [String: Double] = [:]
    /// Session ids the Conductor marked in flight, mirrored from `ConductorStore`.
    @Published var conductorInFlightIds: Set<String> = []

    @Published var isPeeking: Bool = false
    @Published var peekingIds: Set<String> = []

    var hasAgents: Bool { !agents.isEmpty }
    var hasActionableAgents: Bool { !collapsedAgents.isEmpty }

    init(
        statusDirectory: URL? = nil,
        statusSources: [AgentStatusSource]? = nil,
        enableWatcher: Bool = true,
        snoozeFileURL: URL? = nil,
        isProcessAlive: @escaping (Int) -> Bool = { pid in kill(Int32(pid), 0) == 0 },
        isHeadlessInvocation: @escaping (Int) -> Bool = { pid in
            ProcessTree.isHeadlessClaudeInvocation(pid: Int32(pid))
        }
    ) {
        if let statusSources {
            self.statusSources = statusSources
        } else if let statusDirectory {
            self.statusSources = [AgentStatusSource(provider: .claudeCode, directoryURL: statusDirectory)]
        } else {
            self.statusSources = AgentProvider.allCases.map {
                AgentStatusSource(provider: $0, directoryURL: $0.statusDirectory)
            }
        }
        self.isProcessAlive = isProcessAlive
        self.isHeadlessInvocation = isHeadlessInvocation
        self.snoozeFileURL = snoozeFileURL
        loadSnoozes()

        if enableWatcher {
            for source in self.statusSources {
                let watcher = StatusFileWatcher(directoryURL: source.directoryURL) { [weak self] in
                    self?.reload()
                }
                watchers.append(watcher)
                watcher.start()
            }
        }

        reload()
        refreshSupersetWorkspaceNames()
        workspaceNameRefreshTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.refreshSupersetWorkspaceNames()
        }
    }

    /// Refreshes `supersetWorkspaceNames` off the main thread; the CLI call
    /// can take a moment, and the board should never stall waiting on it.
    /// No-ops when nothing in the current snapshot needs it, to avoid shelling
    /// out on every timer tick for users who never touch Superset.
    func refreshSupersetWorkspaceNames() {
        guard agents.contains(where: { $0.isSupersetSession }) else { return }
        forceRefreshSupersetWorkspaceNames()
    }

    /// `contextWorkspaceId` is any live Superset workspace; the lookup needs
    /// one when the CLI's own login has expired.
    private func forceRefreshSupersetWorkspaceNames(contextWorkspaceId: String? = nil) {
        let contextWorkspaceId = contextWorkspaceId ?? agents.lazy.compactMap(\.supersetWorkspace).first
        DispatchQueue.global(qos: .utility).async { [weak self] in
            // Keep the last known names when the CLI call fails.
            guard let names = SupersetWorkspaceLookup.fetchNames(contextWorkspaceId: contextWorkspaceId) else { return }
            DispatchQueue.main.async {
                self?.supersetWorkspaceNames = names
            }
        }
    }

    func reload() {
        let decoder = JSONDecoder()
        var loaded: [Agent] = []
        // Map agent.id -> the actual file the agent was loaded from.
        // Necessary because two files can carry the same sessionId (e.g. an
        // orphaned subagent file whose ensure_status_file write reused the
        // parent's sessionId), and reconstructing "<sessionId>.json" would
        // delete the wrong one during dedup.
        var sourceURLByAgentId: [String: URL] = [:]
        var hadReadableSource = false

        for source in statusSources {
            guard let files = try? fileManager.contentsOfDirectory(
                at: source.directoryURL, includingPropertiesForKeys: nil
            ) else {
                continue
            }
            hadReadableSource = true

            for file in files where file.pathExtension == "json" {
                guard let data = try? Data(contentsOf: file),
                      var agent = try? decoder.decode(Agent.self, from: data) else {
                    continue
                }
                agent.provider = source.provider
                sourceURLByAgentId[agent.id] = file
                loaded.append(agent)
            }
        }

        guard hadReadableSource else {
            agents = []
            return
        }

        // Clean up stale PIDs
        loaded = loaded.filter { agent in
            let alive = isProcessAlive(agent.pid)
            if !alive {
                ntfyScheduler?.reset(for: agent.id)
                if let url = sourceURLByAgentId[agent.id] {
                    try? fileManager.removeItem(at: url)
                }
            }
            return alive
        }

        // Hide headless `claude -p` invocations (e.g. Maestro heal steps spawned by another agent).
        // pid 0 sub-agents are exempt — they're tracked via parentSessionId, not argv.
        loaded = loaded.filter { agent in
            agent.pid == 0 || !isHeadlessInvocation(agent.pid)
        }

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)

        // A compaction that never fires PostCompact (failure, cancel) would
        // leave the agent purple forever. Past the timeout, show the state the
        // agent had before compaction started.
        loaded = loaded.map { $0.restoringExpiredCompaction(nowMs: nowMs) }
        scheduleCompactionTimeout(for: loaded, nowMs: nowMs)

        // Sweep stale subagents (pid==0). The SubagentStop hook is not guaranteed
        // to fire (subagent crash, parent compaction, user escape) and pid==0
        // always passes the kill(pid, 0) liveness probe, so without this they
        // accumulate forever. hook-post-tool.sh refreshes updatedAt for live
        // subagents, so an active child won't trip the staleness threshold.
        let stalenessThresholdMs: Int64 = 5 * 60 * 1000  // 5 minutes
        // Tolerate duplicate sessionIds (e.g. a stray status file written under a
        // different name): keep the more recently updated entry. PID-based dedup
        // below will collapse the surviving duplicates.
        let parentBySessionId = Dictionary(
            loaded.filter { $0.pid != 0 }.map { ($0.sessionId, $0) },
            uniquingKeysWith: { $0.updatedAt >= $1.updatedAt ? $0 : $1 }
        )
        loaded = loaded.filter { agent in
            guard agent.pid == 0 else { return true }
            let age = nowMs - agent.updatedAt

            // Orphan: parent session is gone entirely.
            if let parentId = agent.parentSessionId, parentBySessionId[parentId] == nil {
                if let url = sourceURLByAgentId[agent.id] {
                    try? fileManager.removeItem(at: url)
                }
                return false
            }

            // Parent transitioned after the child last updated — SubagentStop
            // missed. Any parent status change (not just `waiting`) means the
            // parent has resumed its own turn, so a still-running child is
            // orphaned. A genuinely-active child has a newer updatedAt
            // (hook-post-tool.sh refreshes it), so it stays protected by the
            // updatedAt < parentChanged ordering.
            if let parentId = agent.parentSessionId,
               let parent = parentBySessionId[parentId],
               let parentChanged = parent.statusChangedAt,
               agent.updatedAt < parentChanged {
                if let url = sourceURLByAgentId[agent.id] {
                    try? fileManager.removeItem(at: url)
                }
                return false
            }

            // Blanket staleness backstop.
            if age > stalenessThresholdMs {
                if let url = sourceURLByAgentId[agent.id] {
                    try? fileManager.removeItem(at: url)
                }
                return false
            }
            return true
        }

        // Deduplicate by PID — resumed sessions create a new session ID
        // for the same process. Keep the most recently updated entry and
        // remove the stale status file. Skip sub-agents (pid 0) since
        // multiple sub-agents legitimately share that sentinel value.
        var bestByPid: [String: Agent] = [:]
        var pidZeroAgents: [Agent] = []
        for agent in loaded {
            if agent.pid == 0 {
                pidZeroAgents.append(agent)
                continue
            }
            let key = "\(agent.provider.rawValue):\(agent.pid)"
            if let existing = bestByPid[key] {
                if agent.updatedAt > existing.updatedAt {
                    if let url = sourceURLByAgentId[existing.id] {
                        try? fileManager.removeItem(at: url)
                    }
                    bestByPid[key] = agent
                } else {
                    if let url = sourceURLByAgentId[agent.id] {
                        try? fileManager.removeItem(at: url)
                    }
                }
            } else {
                bestByPid[key] = agent
            }
        }
        loaded = Array(bestByPid.values) + pidZeroAgents

        // Sort by age: oldest agents first (stable left-to-right order)
        loaded.sort { ($0.createdAt ?? $0.updatedAt) < ($1.createdAt ?? $1.updatedAt) }

        // Build parent-child relationships from parentSessionId
        var newChildren: [String: [String]] = [:]
        for agent in loaded {
            if let parentId = agent.parentSessionId {
                let parentKey = "\(agent.provider.rawValue):\(parentId)"
                newChildren[parentKey, default: []].append(agent.id)
            }
        }

        // Helper to resolve child Agent objects from the freshly-built relationships
        let childrenOf: (String) -> [Agent] = { parentId in
            (newChildren[parentId] ?? []).compactMap { childId in
                loaded.first { $0.id == childId }
            }
        }

        // Detect cron sessions from tool use
        for agent in loaded {
            if agent.isCronCreate {
                cronSessionIds.insert(agent.id)
            } else if agent.isCronDelete {
                cronSessionIds.remove(agent.id)
            }
        }

        applyOrchestrateSnapshot(to: loaded)

        // Unsnooze agents whose status changed and trigger peek.
        // Also unsnooze when a new turn lands in an alerting status
        // (permission/waiting/starting) even if the enum value didn't change —
        // detected via statusChangedAt advancing.
        let alertingStatuses: Set<AgentStatus> = [.permission, .waiting, .starting]
        var changedIds: Set<String> = []
        for agent in loaded {
            // Compaction is transparent: a background compaction takes an idle
            // agent through compacting and back to the same status, and that
            // round trip must not unsnooze, peek, or play a sound.
            if agent.status == .compacting { continue }
            let prevStatus = lastSeenStatus[agent.id]
            let statusChanged = prevStatus != nil && prevStatus != agent.status
            let prevChangedAt = lastSeenStatusChangedAt[agent.id]
            let turnAdvanced: Bool = {
                guard alertingStatuses.contains(agent.status),
                      let current = agent.statusChangedAt,
                      let previous = prevChangedAt else { return false }
                return current > previous
            }()
            // A "Needs you" card opened after the snooze asks for the
            // developer the same way a new message does.
            let cardSinceSnooze: Bool = {
                guard let snoozed = snoozedAt[agent.id], !indefiniteSnoozeIds.contains(agent.id),
                      let snapshot = orchestrateStore?.snapshot else { return false }
                return snapshot.needsYou(forCwd: agent.cwd).contains { ($0.createdAt ?? .distantPast) > snoozed }
            }()
            if statusChanged || turnAdvanced || cardSinceSnooze {
                if snoozedSessionIds.contains(agent.id) && !indefiniteSnoozeIds.contains(agent.id) {
                    unsnooze(agent)
                }
                if orchestrateOptOutUntilNextMessageIds.contains(agent.id) {
                    resumeOrchestrating(agent)
                }
                changedIds.insert(agent.id)
            }
            lastSeenStatus[agent.id] = agent.status
            if let changedAt = agent.statusChangedAt {
                lastSeenStatusChangedAt[agent.id] = changedAt
            }
        }

        // Play sound effects for status changes (suppress while delegating)
        if !changedIds.isEmpty {
            let changedAgents = loaded
                .filter { changedIds.contains($0.id) }
                .filter { Agent.effectiveStatus(of: $0, children: childrenOf($0.id)) != .delegating }
            if !changedAgents.isEmpty {
                soundPlayer?.playForChanges(changedAgents)
            }
        }

        // Pop in briefly when status changes and hideWhileCollapsed is on
        if !changedIds.isEmpty && hideWhileCollapsed {
            triggerPeek(for: changedIds)
        }

        // Schedule or cancel notifications based on agent state
        for agent in loaded {
            let isSnoozed = snoozedSessionIds.contains(agent.id)
            let effective = Agent.effectiveStatus(of: agent, children: childrenOf(agent.id))
            // Suppress notifications while delegating — defer until children complete
            // Suppress notifications for quiet cron/monitor sessions
            let isQuietBackgroundTask = (cronSessionIds.contains(agent.id) || agent.isMonitorActive)
                && cronIsQuiet(agent)
            // Suppress notifications while an orchestrator is answering for the developer
            let notifiable = !isQuietBackgroundTask && !isOrchestrated(agent) && effective != .delegating && (
                agent.status == .permission
                || (agent.status == .waiting && !agent.isDone)
                || (agent.status == .waiting && agent.isDone)
            )
            if notifiable {
                ntfyScheduler?.scheduleIfNeeded(for: agent, isSnoozed: isSnoozed, workspaceNames: supersetWorkspaceNames)
            } else {
                ntfyScheduler?.reset(for: agent.id)
            }
        }

        // Clean up snoozed/notification entries for sessions that no longer exist
        let activeIds = Set(loaded.map(\.id))
        let activeSessionIds = Set(loaded.map(\.sessionId))
        snoozedSessionIds = snoozedSessionIds.intersection(activeIds)
        indefiniteSnoozeIds = indefiniteSnoozeIds.intersection(activeIds)
        for staleId in snoozeUntil.keys where !activeIds.contains(staleId) {
            snoozeTimers[staleId]?.cancel()
            snoozeTimers.removeValue(forKey: staleId)
        }
        snoozeUntil = snoozeUntil.filter { activeIds.contains($0.key) }
        snoozedAt = snoozedAt.filter { activeIds.contains($0.key) }
        cronSessionIds = cronSessionIds.intersection(activeIds)
        dismissedClockIds = dismissedClockIds.intersection(activeIds)
        orchestratedSessionIds = orchestratedSessionIds.intersection(activeIds)
        orchestrateOptedOutIds = orchestrateOptedOutIds.intersection(activeIds)
        orchestrateUnits = orchestrateUnits.filter { activeIds.contains($0.key) }
        lastSeenStatus = lastSeenStatus.filter { activeIds.contains($0.key) }
        lastSeenStatusChangedAt = lastSeenStatusChangedAt.filter { activeIds.contains($0.key) }
        ntfyScheduler?.cleanupGone(activeIds: activeIds)

        // Snapshot raw statuses (pre-override) so setStatusOverride can record
        // an accurate anchor even when the user overrides on top of an override.
        rawStatusByAgentId = Dictionary(uniqueKeysWithValues: loaded.map { ($0.id, $0.status) })

        // Drop status overrides for agents that have moved on, then apply remaining
        // overrides to the loaded snapshot before publishing.
        for (id, anchor) in statusOverrideAnchors {
            guard let current = loaded.first(where: { $0.id == id }) else {
                statusOverrides.removeValue(forKey: id)
                statusOverrideAnchors.removeValue(forKey: id)
                continue
            }
            // Compaction returns the agent to its prior status; keep the override.
            if current.status != anchor && current.status != .compacting {
                statusOverrides.removeValue(forKey: id)
                statusOverrideAnchors.removeValue(forKey: id)
            }
        }
        // An orchestrator whose run has open "Needs you" cards waits on the
        // developer. Applied after the raw-status bookkeeping above, so a card
        // does not count as a status change, and before the manual override,
        // so the developer's own choice still wins.
        appliedNeedsYou = orchestrateStore?.snapshot.needsYouByWorkspace ?? [:]
        if let snapshot = orchestrateStore?.snapshot, !snapshot.needsYouByWorkspace.isEmpty {
            loaded = loaded.map { $0.applyingOrchestrateNeedsYou(snapshot.needsYou(forCwd: $0.cwd)) }
        }
        if !statusOverrides.isEmpty {
            loaded = loaded.map { agent in
                guard let override = statusOverrides[agent.id] else { return agent }
                var copy = agent
                copy.status = override
                return copy
            }
        }

        // Prune custom names for sessions that no longer exist
        let staleNames = customNames.keys.filter { !activeSessionIds.contains($0) }
        if !staleNames.isEmpty {
            for key in staleNames { customNames.removeValue(forKey: key) }
            UserDefaults.standard.set(customNames, forKey: "customAgentNames")
        }

        // Pick up names for newly-seen Superset workspaces right away instead
        // of waiting for the periodic refresh.
        let unknownWorkspace = loaded.lazy.compactMap(\.supersetWorkspace).first {
            self.supersetWorkspaceNames[$0] == nil
        }
        if let unknownWorkspace {
            forceRefreshSupersetWorkspaceNames(contextWorkspaceId: unknownWorkspace)
        }

        // Resolve host app icons for new PIDs
        let activePids = Set(loaded.map(\.pid))
        for agent in loaded where agent.pid != 0 && hostAppIcons[agent.pid] == nil {
            hostAppIcons[agent.pid] = HostAppResolver.resolve(agent: agent)?.icon
        }
        // Clean up icons for PIDs no longer present
        for pid in hostAppIcons.keys where !activePids.contains(pid) {
            hostAppIcons.removeValue(forKey: pid)
        }

        if loaded != agents || newChildren != childSessionIds {
            withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) {
                agents = loaded
                childSessionIds = newChildren
            }

            // Detect effective status changes (e.g. delegating → waiting/done)
            // and play sounds for transitions not caught by raw status changes
            for agent in loaded {
                let kids = childrenOf(agent.id)
                let effective = Agent.effectiveStatus(of: agent, children: kids)
                if effective == .compacting { continue }
                let prev = lastSeenEffectiveStatus[agent.id]
                lastSeenEffectiveStatus[agent.id] = effective

                if let prev, prev != effective, !changedIds.contains(agent.id) {
                    let proxy = Agent.fixture(
                        sessionId: agent.sessionId,
                        pid: agent.pid,
                        cwd: agent.cwd,
                        status: effective,
                        waitReason: agent.waitReason,
                        updatedAt: agent.updatedAt
                    )
                    soundPlayer?.playForChanges([proxy])
                }
            }

            // Clean up stale entries
            lastSeenEffectiveStatus = lastSeenEffectiveStatus.filter {
                activeIds.contains($0.key)
            }
        }
    }

    private func scheduleCompactionTimeout(for agents: [Agent], nowMs: Int64) {
        compactionTimeoutTimer?.cancel()
        compactionTimeoutTimer = nil
        guard let deadline = agents.compactMap(\.compactionDeadline).min() else { return }
        let item = DispatchWorkItem { [weak self] in self?.reload() }
        compactionTimeoutTimer = item
        let delay = TimeInterval(max(0, deadline - nowMs)) / 1000 + 1
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func statusDirectory(for provider: AgentProvider) -> URL? {
        statusSources.first(where: { $0.provider == provider })?.directoryURL
    }

    func triggerPeek(for ids: Set<String>? = nil) {
        peekTimer?.cancel()
        isPeeking = true
        if let ids {
            peekingIds.formUnion(ids)
        }
        let item = DispatchWorkItem { [weak self] in
            self?.isPeeking = false
            self?.peekingIds = []
        }
        peekTimer = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: item)
    }

    deinit {
        for watcher in watchers {
            watcher.stop()
        }
        workspaceNameRefreshTimer?.invalidate()
    }
}
