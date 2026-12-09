import Testing
import Foundation
@testable import ClaudeBlobsLib

@Suite("WorkingHours")
struct WorkingHoursTests {
    // Use a fixed calendar/time zone so the expectations hold everywhere.
    var quiet: WorkingHours {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Denver")!
        return WorkingHours(calendar: cal)
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int = 0) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Denver")!
        return cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    @Test func insideOneWorkday() {
        // Wed 2026-08-19 10:00 → 12:30
        #expect(quiet.activeSeconds(from: date(2026, 8, 19, 10), to: date(2026, 8, 19, 12, 30)) == 2.5 * 3600)
    }

    @Test func eveningAndNightAreQuiet() {
        // Wed 16:00 → Thu 10:00 = 1h (16–17) + 1h (9–10)
        #expect(quiet.activeSeconds(from: date(2026, 8, 19, 16), to: date(2026, 8, 20, 10)) == 2 * 3600)
    }

    @Test func weekendIsQuiet() {
        // Fri 2026-08-21 16:00 → Mon 2026-08-24 09:30 = 1h + 0.5h
        #expect(quiet.activeSeconds(from: date(2026, 8, 21, 16), to: date(2026, 8, 24, 9, 30)) == 1.5 * 3600)
        // Entirely inside Saturday
        #expect(quiet.activeSeconds(from: date(2026, 8, 22, 10), to: date(2026, 8, 22, 15)) == 0)
    }

    @Test func beforeOpenAndReversedRanges() {
        #expect(quiet.activeSeconds(from: date(2026, 8, 19, 6), to: date(2026, 8, 19, 8)) == 0)
        #expect(quiet.activeSeconds(from: date(2026, 8, 19, 12), to: date(2026, 8, 19, 10)) == 0)
    }
}

@Suite("ConductorStore")
struct ConductorStoreTests {
    private func tmpURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("conductor-\(UUID().uuidString)/conductor.json")
    }

    private func card(_ id: String, status: AgentStatus = .permission, waitReason: String? = nil, message: String? = nil, enteredAt: Date = Date()) -> BoardCard {
        let agent = Agent.fixture(sessionId: id, pid: 1, status: status, lastMessage: message, waitReason: waitReason)
        let column = BoardModel.column(for: agent, effectiveStatus: status, isSnoozed: false, isClockBearing: false)
        return BoardCard(agent: agent, column: column, effectiveStatus: status, enteredAt: enteredAt, children: [], isClockBearing: false, snoozeUntil: nil)
    }

    /// A done, clock-bearing session — resolves to `.monitoring`, same as an armed Monitor
    /// that finished its turn quietly.
    private func monitorCard(_ id: String, message: String? = nil, enteredAt: Date = Date()) -> BoardCard {
        let agent = Agent.fixture(sessionId: id, pid: 1, status: .waiting, lastMessage: message, waitReason: "done")
        let column = BoardModel.column(for: agent, effectiveStatus: .waiting, isSnoozed: false, isClockBearing: true)
        precondition(column == .monitoring)
        return BoardCard(agent: agent, column: column, effectiveStatus: .waiting, enteredAt: enteredAt, children: [], isClockBearing: true, snoozeUntil: nil)
    }

    private func waitUntil(timeout: TimeInterval = 20, _ condition: @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await MainActor.run(body: condition) { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    @Test func parseResponseVariants() {
        let parsed = ConductorStore.parseResponse(#"Sure: {"score": 82, "reason": "Blocks a long run", "action": {"kind": "approve"}} done"#)
        #expect(parsed?.score == 82)
        #expect(parsed?.reason == "Blocks a long run")
        #expect(parsed?.action == ConductorAction(kind: .approve, text: nil))

        let reply = ConductorStore.parseResponse(#"{"score": "40", "reason": "x", "action": {"kind": "reply", "text": "Yes, go ahead."}}"#)
        #expect(reply?.action == ConductorAction(kind: .reply, text: "Yes, go ahead."))

        // reply without text degrades to open; score clamps.
        let bad = ConductorStore.parseResponse(#"{"score": 140, "action": {"kind": "reply"}}"#)
        #expect(bad?.score == 100)
        #expect(bad?.action.kind == .open)

        #expect(ConductorStore.parseResponse("no json here") == nil)

        let choose = ConductorStore.parseResponse(#"{"score": 70, "reason": "pick 1", "action": {"kind": "choose", "option": 1}}"#)
        #expect(choose?.action == ConductorAction(kind: .choose, option: 1))
        let badChoose = ConductorStore.parseResponse(#"{"score": 70, "action": {"kind": "choose"}}"#)
        #expect(badChoose?.action.kind == .open)
    }

    @Test func parsesInFlightFlag() {
        #expect(ConductorStore.parseResponse(#"{"score": 20, "inFlight": true, "reason": "CI still running", "action": {"kind": "open"}}"#)?.inFlight == true)
        #expect(ConductorStore.parseResponse(#"{"score": 20, "inFlight": "true", "action": {"kind": "open"}}"#)?.inFlight == true)
        // Absent or false means the developer is needed.
        #expect(ConductorStore.parseResponse(#"{"score": 20, "action": {"kind": "open"}}"#)?.inFlight == false)
        #expect(ConductorStore.parseResponse(#"{"score": 20, "inFlight": false, "action": {"kind": "open"}}"#)?.inFlight == false)
    }

    @Test func promptAsksForTheInFlightFlag() {
        let prompt = ConductorStore.buildPrompt(card: card("s", status: .waiting, waitReason: "done"), tags: [], instructions: "x", waitSeconds: 0, repo: nil)
        #expect(prompt.contains(#""inFlight""#))
        #expect(prompt.contains("a pull request waiting on CI"))
    }

    private func reviewCard(_ id: String, message: String, firstPrompt: String = "/review-pr https://github.com/o/r/pull/1", waitReason: String = "done") -> BoardCard {
        let agent = Agent.fixture(
            sessionId: id, pid: 1, status: .waiting, lastMessage: message, waitReason: waitReason,
            rawLastMessage: message, firstPrompt: firstPrompt
        )
        let column = BoardModel.column(for: agent, effectiveStatus: .waiting, isSnoozed: false, isClockBearing: false)
        return BoardCard(agent: agent, column: column, effectiveStatus: .waiting, enteredAt: Date(), children: [], isClockBearing: false, snoozeUntil: nil)
    }

    @Test func approvedReviewReportIsRecognized() {
        #expect(ConductorStore.reportsReviewedPullRequestApproved(reviewCard("a", message: "PR #11888 approved by @jake.")))
        #expect(ConductorStore.reportsReviewedPullRequestApproved(reviewCard(
            "b", message: "PR #11888 is fully approved and every check is green — ready to merge.",
            firstPrompt: "/start-code-review https://github.com/o/r/pull/1"
        )))
        // The developer's own pull request: merging may be theirs to do.
        #expect(!ConductorStore.reportsReviewedPullRequestApproved(reviewCard(
            "c", message: "PR #11888 approved by @jake.", firstPrompt: "/finish-task"
        )))
        // A question for the developer wins.
        #expect(!ConductorStore.reportsReviewedPullRequestApproved(reviewCard(
            "d", message: "PR #11888 approved by @jake. Stop watching?", waitReason: "question"
        )))
        #expect(!ConductorStore.reportsReviewedPullRequestApproved(reviewCard(
            "e", message: "Re-reviewed new commits on PR #11888 — no new issues."
        )))
    }

    @Test func approvedReviewIsHiddenWithoutAModelCall() async throws {
        let lock = NSLock()
        var recorded: [String] = []
        var calls: [String] { lock.lock(); defer { lock.unlock() }; return recorded }
        let store = ConductorStore(fileURL: tmpURL(), settleSeconds: 0) { prompt in
            lock.lock(); recorded.append(prompt); lock.unlock()
            return #"{"score": 90, "inFlight": false, "reason": "r", "action": {"kind": "open"}}"#
        }
        let approved = reviewCard("approved", message: "PR #11888 approved by @jake.")
        let needsMe = card("needs-me", status: .waiting, waitReason: "done", message: "Which name do you prefer?")
        await MainActor.run { store.refresh(cards: [approved, needsMe], tagsFor: { _ in [] }) }
        try await waitUntil { store.assessments.count == 1 }
        await MainActor.run {
            #expect(store.queue.map(\.agent.sessionId) == ["needs-me"])
            #expect(store.inFlightSessionIds == [approved.id])
        }
        #expect(calls.count == 1)
        #expect(!calls.contains { $0.contains("approved by @jake") })
    }

    @Test func inFlightSessionsLeaveTheQueueUnlessShown() async throws {
        let store = ConductorStore(fileURL: tmpURL(), settleSeconds: 0) { prompt in
            let running = prompt.contains("Pushed the PR")
            return #"{"score": 40, "inFlight": \#(running), "reason": "r", "action": {"kind": "open"}}"#
        }
        let running = card("running", status: .waiting, waitReason: "done", message: "Pushed the PR; waiting on CI.")
        let needsMe = card("needs-me", status: .waiting, waitReason: "done", message: "Which name do you prefer?")
        await MainActor.run { store.refresh(cards: [running, needsMe], tagsFor: { _ in [] }) }
        try await waitUntil { store.assessments.count == 2 }
        await MainActor.run {
            #expect(store.queue.map(\.agent.sessionId) == ["needs-me"])
            #expect(store.inFlight.map(\.agent.sessionId) == ["running"])
            #expect(store.inFlightSessionIds == [running.id])
            #expect(store.ranks.count == 2)
            // Showing them puts them back, behind everything that needs the developer.
            store.showInFlight = true
            #expect(store.queue.map(\.agent.sessionId) == ["needs-me", "running"])
            #expect(store.queue.last?.isInFlight == true)
        }
    }

    @Test func permissionRequestsAreNeverInFlight() async throws {
        let store = ConductorStore(fileURL: tmpURL(), settleSeconds: 0) { _ in
            #"{"score": 40, "inFlight": true, "reason": "r", "action": {"kind": "open"}}"#
        }
        let asking = card("asking", status: .permission)
        await MainActor.run { store.refresh(cards: [asking], tagsFor: { _ in [] }) }
        try await waitUntil { store.assessments["asking"] != nil }
        await MainActor.run {
            #expect(store.queue.map(\.agent.sessionId) == ["asking"])
            #expect(store.inFlight.isEmpty)
        }
    }

    @Test func promptEnumeratesPendingQuestions() {
        let agent = Agent.fixture(sessionId: "q", pid: 1, status: .permission, lastToolUse: "AskUserQuestion: {...}", pendingQuestions: [
            AskQuestion(question: "Stop it now?", header: "Stop leaked sandbox", options: [
                .init(label: "Yes, stop it now (recommended)", description: "POST /stop"),
                .init(label: "No, I'll handle it", description: nil),
                .init(label: "Type something.", description: nil),
            ]),
        ])
        let card = BoardCard(agent: agent, column: .needsAttention, effectiveStatus: .permission, enteredAt: Date(), children: [], isClockBearing: false, snoozeUntil: nil)
        let prompt = ConductorStore.buildPrompt(card: card, tags: [], instructions: "x", waitSeconds: 0, repo: nil)
        #expect(prompt.contains("question 1 [Stop leaked sandbox]: Stop it now?"))
        #expect(prompt.contains("option 1: Yes, stop it now (recommended) — POST /stop"))
        #expect(prompt.contains("option 3: Type something."))
        #expect(agent.pendingQuestions?.first?.freeTextOptionIndex == 2)
    }

    @Test func rankCombinesScoreWaitAndSkip() {
        #expect(ConductorStore.rank(score: 80, waitSeconds: 0, isSkipped: false) == 80)
        #expect(ConductorStore.rank(score: nil, waitSeconds: 1200, isSkipped: false) == 52)
        #expect(ConductorStore.rank(score: 80, waitSeconds: 99_999, isSkipped: false) == 95)
        #expect(ConductorStore.rank(score: 80, waitSeconds: 0, isSkipped: true) == 20)
    }

    @Test func scoresOncePerFingerprintAndReordersLocally() async throws {
        let lock = NSLock()
        var recorded: [String] = []
        var calls: [String] { lock.lock(); defer { lock.unlock() }; return recorded }
        let store = ConductorStore(fileURL: tmpURL(), settleSeconds: 0) { prompt in
            lock.lock(); recorded.append(prompt); lock.unlock()
            let score = prompt.contains("asking permission") ? 90 : 30
            return #"{"score": \#(score), "reason": "r", "action": {"kind": "open"}}"#
        }
        let a = card("session-a", status: .permission)
        let b = card("session-b", status: .waiting, waitReason: "done")
        await MainActor.run { store.refresh(cards: [b, a], tagsFor: { _ in [] }) }
        try await waitUntil { store.assessments.count == 2 }
        await MainActor.run {
            #expect(calls.count == 2)
            #expect(store.queue.map(\.id) == [a.id, b.id])
        }

        // Same inputs → no new calls, same order.
        await MainActor.run { store.refresh(cards: [a, b], tagsFor: { _ in [] }) }
        try await Task.sleep(nanoseconds: 200_000_000)
        await MainActor.run { #expect(calls.count == 2) }

        // A changed message re-scores only that session.
        let b2 = card("session-b", status: .waiting, waitReason: "question", message: "Which option?")
        await MainActor.run { store.refresh(cards: [a, b2], tagsFor: { _ in [] }) }
        try await waitUntil { store.assessments["session-b"]?.fingerprint == store.fingerprint(for: b2, tags: []) }
        await MainActor.run { #expect(calls.count == 3) }

        // Skip sends it to the back without AI work; the skip lifts when it changes.
        await MainActor.run {
            store.skip(sessionId: "session-a")
            #expect(store.queue.first?.id == b2.id)
            #expect(store.queue.last?.isSkipped == true)
        }
        let a2 = card("session-a", status: .permission, message: "new ask")
        await MainActor.run { store.refresh(cards: [a2, b2], tagsFor: { _ in [] }) }
        try await waitUntil { store.skipped.isEmpty }
        await MainActor.run { #expect(calls.count == 4) }
    }

    @Test func unsettledSessionsWaitBeforeAdmission() async throws {
        var calls = 0
        // The settle window is far longer than the test runs: ConductorStore
        // also schedules a real-clock retry for when "fresh" settles, and with
        // a short window a slow CI runner hits it before the first assertion.
        let store = ConductorStore(fileURL: tmpURL(), settleSeconds: 600) { _ in
            calls += 1
            return #"{"score": 50, "reason": "r", "action": {"kind": "open"}}"#
        }
        let now = Date()
        let fresh = card("fresh", status: .permission, enteredAt: now.addingTimeInterval(-3))
        let settled = card("settled", status: .permission, enteredAt: now.addingTimeInterval(-900))
        await MainActor.run { store.refresh(cards: [fresh, settled], tagsFor: { _ in [] }, now: now) }
        try await waitUntil { store.assessments["settled"] != nil }
        await MainActor.run {
            #expect(store.queue.map(\.id) == [settled.id])
            #expect(calls == 1)
            // Once it has sat long enough it is admitted and scored.
            store.refresh(cards: [fresh, settled], tagsFor: { _ in [] }, now: now.addingTimeInterval(600))
        }
        try await waitUntil { store.assessments["fresh"] != nil }
        await MainActor.run {
            #expect(store.queue.count == 2)
            #expect(calls == 2)
        }
    }

    @Test func monitoringCardsAreHiddenUntilQuietLongEnough() async throws {
        var calls = 0
        let store = ConductorStore(fileURL: tmpURL(), settleSeconds: 0) { _ in
            calls += 1
            return #"{"score": 40, "inFlight": false, "reason": "needs a decision", "action": {"kind": "open"}}"#
        }
        let now = Date()
        // Only quiet for 5 minutes — below the 20-minute check delay.
        let quiet = monitorCard("m", enteredAt: now.addingTimeInterval(-5 * 60))
        await MainActor.run { store.refresh(cards: [quiet], tagsFor: { _ in [] }, now: now) }
        try await Task.sleep(nanoseconds: 200_000_000)
        await MainActor.run {
            #expect(calls == 0)
            #expect(store.assessments.isEmpty)
            #expect(store.queue.isEmpty)
            // Hidden the same way genuinely in-flight work is, so it doesn't clutter the queue unscored.
            #expect(store.inFlight.map(\.id) == [quiet.id])
        }
    }

    @Test func monitoringCardIsAssessedOnceAfterTheQuietWindowThenLeftAlone() async throws {
        var calls = 0
        let store = ConductorStore(fileURL: tmpURL(), settleSeconds: 0) { _ in
            calls += 1
            return #"{"score": 70, "inFlight": false, "reason": "actually needs you", "action": {"kind": "open"}}"#
        }
        let now = Date()
        let quiet = monitorCard("m", message: "Need your call before continuing.", enteredAt: now.addingTimeInterval(-21 * 60))
        await MainActor.run { store.refresh(cards: [quiet], tagsFor: { _ in [] }, now: now) }
        try await waitUntil { store.assessments["m"] != nil }
        await MainActor.run {
            #expect(calls == 1)
            // The AI judged this one as not in flight, so it surfaces in the visible queue.
            #expect(store.queue.map(\.id) == [quiet.id])
            #expect(store.inFlight.isEmpty)
        }

        // Same fingerprint (no new turn) → the existing dedup keeps it from being re-scored,
        // even though it is still well past the quiet threshold.
        await MainActor.run { store.refresh(cards: [quiet], tagsFor: { _ in [] }, now: now.addingTimeInterval(60)) }
        try await Task.sleep(nanoseconds: 200_000_000)
        await MainActor.run { #expect(calls == 1) }
    }

    @Test func monitoringCardJudgedStillInFlightStaysHiddenAfterAssessment() async throws {
        let store = ConductorStore(fileURL: tmpURL(), settleSeconds: 0) { _ in
            #"{"score": 20, "inFlight": true, "reason": "still watching the deploy", "action": {"kind": "open"}}"#
        }
        let now = Date()
        let quiet = monitorCard("m", enteredAt: now.addingTimeInterval(-21 * 60))
        await MainActor.run { store.refresh(cards: [quiet], tagsFor: { _ in [] }, now: now) }
        try await waitUntil { store.assessments["m"] != nil }
        await MainActor.run {
            #expect(store.queue.isEmpty)
            #expect(store.inFlight.map(\.id) == [quiet.id])
        }
    }

    @Test func instructionsChangeInvalidatesFingerprint() {
        let store = ConductorStore(fileURL: tmpURL()) { _ in "{}" }
        let c = card("s")
        let before = store.fingerprint(for: c, tags: [])
        store.instructions = "Only permissions matter."
        #expect(store.fingerprint(for: c, tags: []) != before)
    }

    @Test func persistsAssessmentsAndInstructions() async throws {
        let url = tmpURL()
        do {
            let store = ConductorStore(fileURL: url, settleSeconds: 0) { _ in #"{"score": 55, "reason": "kept", "action": {"kind": "none"}}"# }
            store.instructions = "Custom rules"
            await MainActor.run { store.refresh(cards: [card("s")], tagsFor: { _ in [] }) }
            try await waitUntil { store.assessments["s"] != nil }
        }
        let reloaded = ConductorStore(fileURL: url) { _ in "{}" }
        #expect(reloaded.instructions == "Custom rules")
        #expect(reloaded.assessments["s"]?.score == 55)
    }

    @Test func promptMentionsInstructionsTagsAndState() {
        let c = card("s", status: .permission)
        let prompt = ConductorStore.buildPrompt(card: c, tags: [AgentTag.presets[0]], instructions: "Permissions first.", waitSeconds: 600, repo: RepoInfo(name: "o/r", branch: "main"))
        #expect(prompt.contains("Permissions first."))
        #expect(prompt.contains("tag: Core task"))
        #expect(prompt.contains("asking permission to run a tool"))
        #expect(prompt.contains("o/r · main"))
        #expect(prompt.contains("10m"))
    }

    @Test func aiDisabledNeverCallsRunnerAndSortsByWait() async throws {
        var calls = 0
        let store = ConductorStore(fileURL: tmpURL(), settleSeconds: 0) { _ in calls += 1; return "{}" }
        store.aiEnabled = false
        // 10 days back always spans several workdays, so the wait boost caps at 15 even outside working hours.
        let old = card("old", status: .permission, enteredAt: Date().addingTimeInterval(-10 * 86400))
        let fresh = card("fresh", status: .permission)
        await MainActor.run { store.refresh(cards: [fresh, old], tagsFor: { _ in [] }) }
        try await Task.sleep(nanoseconds: 200_000_000)
        await MainActor.run {
            #expect(calls == 0)
            #expect(store.queue.map(\.agent.sessionId) == ["old", "fresh"])
            #expect(store.queue.allSatisfy { $0.assessment == nil && !$0.isAssessing })
        }
    }

    @Test func refreshForgetsDepartedSessions() async throws {
        let store = ConductorStore(fileURL: tmpURL(), settleSeconds: 0) { _ in #"{"score": 60, "reason": "r", "action": {"kind": "open"}}"# }
        let a = card("a"), b = card("b")
        await MainActor.run { store.refresh(cards: [a, b], tagsFor: { _ in [] }) }
        try await waitUntil { store.assessments.count == 2 }
        await MainActor.run {
            store.skip(sessionId: "b")
            store.refresh(cards: [a], tagsFor: { _ in [] })
            #expect(store.assessments["b"] == nil)
            #expect(store.skipped["b"] == nil)
            #expect(store.queue.map(\.agent.sessionId) == ["a"])
        }
    }

    @Test func runnerFailureIsRecordedAndQueueStillBuilds() async throws {
        let store = ConductorStore(fileURL: tmpURL(), settleSeconds: 0) { _ in throw TagInferenceError.failed("boom") }
        await MainActor.run { store.refresh(cards: [card("s")], tagsFor: { _ in [] }) }
        try await waitUntil { store.errors["s"] != nil }
        await MainActor.run {
            #expect(store.assessments["s"] == nil)
            #expect(store.assessing.isEmpty)
            #expect(store.queue.count == 1)
            #expect(store.queue.first?.error?.contains("boom") == true)
            #expect(store.queue.first?.rank == ConductorStore.rank(score: nil, waitSeconds: store.queue.first!.waitSeconds, isSkipped: false))
        }
    }

    @Test func persistsSkippedAndAiEnabled() {
        let url = tmpURL()
        do {
            let store = ConductorStore(fileURL: url, settleSeconds: 0) { _ in "{}" }
            store.aiEnabled = false
            store.showInFlight = true
            store.refresh(cards: [card("s")], tagsFor: { _ in [] })
            store.skip(sessionId: "s")
            #expect(store.skipped["s"] != nil)
        }
        let reloaded = ConductorStore(fileURL: url) { _ in "{}" }
        #expect(reloaded.aiEnabled == false)
        #expect(reloaded.skipped["s"] != nil)
        #expect(reloaded.showInFlight == true)
    }

    @Test func answerStepsNavigateWithArrows() {
        typealias S = SessionMessenger.AnswerStep
        #expect(SessionMessenger.answerSteps(selections: [.option(3)]) == [S.select(3)])
        #expect(SessionMessenger.answerSteps(selections: [.option(1), .option(2), .option(1)])
                == [S.select(1), .select(2), .select(1), .submit])
        // Typed text goes through that question's "Type something" slot, then the review Enter.
        #expect(SessionMessenger.answerSteps(selections: [.option(2), .typed(optionIndex: 3, text: "hi")])
                == [S.select(2), .typeInto(3, "hi"), .submit])
        #expect(SessionMessenger.answerSteps(selections: []).isEmpty)
        // A general reply leaves the flow: no review Enter afterwards.
        #expect(SessionMessenger.answerSteps(selections: [.chat(optionIndex: 5, text: "later")])
                == [S.select(5), .text("later")])
    }

    @Test func highlightedRowParsing() {
        let screen = """
        Some output
        ❯ 1. Option one
             The default.
          2. Option two
        Enter to select · Tab/Arrow keys to navigate
        """
        #expect(SessionMessenger.highlightedRow(inScreen: screen) == 1)
        #expect(SessionMessenger.highlightedRow(inScreen: "  ❯ 3. Type something.\n  4. Chat about this") == 3)
        #expect(SessionMessenger.highlightedRow(inScreen: "❯\n  ⏵⏵ auto mode on") == nil)
        #expect(SessionMessenger.highlightedRow(inScreen: "plain prompt") == nil)
    }

    @Test func shellQuoting() {
        #expect(SessionMessenger.shellQuote("it's ok") == "'it'\\''s ok'")
    }
}

@Suite("SessionMessenger")
struct SessionMessengerTests {
    @Test func channelPrecedence() {
        let both = Agent.fixture(cmuxWorkspace: "ws", cmuxSurface: "surf", supersetWorkspace: "sws", supersetTerminal: "t1")
        #expect(SessionMessenger.channel(for: both) == .superset)
        // Superset without a terminal id cannot be addressed; cmux wins.
        let noTerminal = Agent.fixture(cmuxWorkspace: "ws", cmuxSurface: "surf", supersetWorkspace: "sws")
        #expect(SessionMessenger.channel(for: noTerminal) == .cmux)
        let supersetOnly = Agent.fixture(supersetWorkspace: "sws")
        #expect(SessionMessenger.channel(for: supersetOnly) == nil)
        #expect(!SessionMessenger.canMessage(supersetOnly))
        #expect(SessionMessenger.channel(for: Agent.fixture()) == nil)
    }

    @Test func sendWithoutChannelFails() async {
        let result = await SessionMessenger.send(text: "hi", to: Agent.fixture())
        guard case .failure(let error) = result else { Issue.record("expected failure"); return }
        #expect((error as? MessengerError) == nil || error.localizedDescription.contains("no superset or cmux"))
    }

    @Test func answerWithNothingToSendFails() async {
        let result = await SessionMessenger.answer(selections: [], to: Agent.fixture())
        guard case .failure(let error) = result else { Issue.record("expected failure"); return }
        #expect(error.localizedDescription == "Nothing to send")
    }
}

@Suite("MarkdownMessageView")
struct MarkdownBlocksTests {
    @Test func splitsBlocks() {
        let text = """
        These confirm it exactly:

        - Reservation 1: **Processed** ✓
        - Reservation 2: done
        1. first
        > quoted line
        > continues
        ```
        let x = 1
        ```
        ## Heading
        Tail paragraph
        spans two lines.
        """
        let blocks = MarkdownMessageView.blocks(from: text)
        #expect(blocks == [
            .paragraph("These confirm it exactly:"),
            .bullet("Reservation 1: **Processed** ✓"),
            .bullet("Reservation 2: done"),
            .numbered("1", "first"),
            .quote("quoted line continues"),
            .code("let x = 1"),
            .heading("Heading"),
            .paragraph("Tail paragraph spans two lines."),
        ])
    }
}

@Suite("ConductorExternalWait")
struct ConductorExternalWaitTests {
    private func card(
        status: AgentStatus = .waiting,
        waitReason: String? = "done",
        monitorActive: Bool = false,
        unit: OrchestrateUnit? = nil,
        pendingQuestions: [AskQuestion]? = nil,
        toolFailure: String? = nil,
        column: BoardColumn = .idle
    ) -> BoardCard {
        let agent = Agent.fixture(
            sessionId: "s", pid: 1, status: status,
            waitReason: waitReason,
            toolFailure: toolFailure,
            monitorActive: monitorActive,
            pendingQuestions: pendingQuestions,
            updatedAt: Int64(Date().timeIntervalSince1970 * 1000)
        )
        return BoardCard(
            agent: agent, column: column, effectiveStatus: status, enteredAt: Date(),
            children: [], isClockBearing: monitorActive, snoozeUntil: nil,
            orchestrateUnit: unit
        )
    }

    private func unit(
        stage: OrchestrateStage = .implement,
        gate: String? = nil,
        paused: Bool = false
    ) -> OrchestrateUnit {
        OrchestrateUnit(
            ticket: "ENG-1", project: "PLN-1", projectTitle: "P", title: "T",
            stage: stage, paused: paused, gate: gate,
            prUrl: nil, terminalId: "term-a"
        )
    }

    // MARK: - waitsOnSomethingElse

    @Test func anArmedWatcherWaitsOnSomethingElse() {
        #expect(ConductorStore.waitsOnSomethingElse(card(monitorActive: true)))
    }

    @Test func anOrdinaryIdleSessionDoesNot() {
        #expect(!ConductorStore.waitsOnSomethingElse(card()))
    }

    @Test func anOrchestratedWorkerWaitsOnItsOrchestrator() {
        #expect(ConductorStore.waitsOnSomethingElse(card(unit: unit())))
    }

    /// A merged or dropped unit is nobody's but the developer's again.
    @Test func aFinishedUnitDoesNotWait() {
        #expect(!ConductorStore.waitsOnSomethingElse(card(unit: unit(stage: .done))))
        #expect(!ConductorStore.waitsOnSomethingElse(card(unit: unit(paused: true))))
    }

    /// The unit's `gate` is its policy, not a live request. Most units in a run
    /// carry `gate: "operator"` from creation, so a driven unit still answers to
    /// its orchestrator whatever its gate policy says.
    @Test func anOperatorGatePolicyDoesNotMakeAUnitTheDevelopers() {
        #expect(ConductorStore.waitsOnSomethingElse(
            card(unit: unit(stage: .verify, gate: "operator"))
        ))
        #expect(ConductorStore.waitsOnSomethingElse(
            card(unit: unit(stage: .review, gate: "operator"))
        ))
    }

    /// The one orchestrated case that is the developer's to answer: the
    /// orchestrator parked the unit for a human decision.
    @Test func aPausedUnitIsTheDevelopersToAnswer() {
        #expect(!ConductorStore.waitsOnSomethingElse(
            card(unit: unit(stage: .verify, gate: "operator", paused: true))
        ))
    }

    // MARK: - canBeInFlight still overrides

    @Test func aPendingQuestionIsNeverHidden() {
        let asking = card(
            monitorActive: true,
            pendingQuestions: [AskQuestion(question: "Which?", options: [])]
        )
        #expect(ConductorStore.waitsOnSomethingElse(asking))
        #expect(!ConductorStore.canBeInFlight(asking))
    }

    @Test func aToolFailureIsNeverHidden() {
        let failed = card(monitorActive: true, toolFailure: "boom")
        #expect(!ConductorStore.canBeInFlight(failed))
    }

    @Test func aPermissionRequestIsNeverHidden() {
        let asking = card(status: .permission, waitReason: nil, monitorActive: true, column: .needsAttention)
        #expect(!ConductorStore.canBeInFlight(asking))
    }

    /// An orchestrator's last message predates its "Needs you" cards, so the
    /// model can read it as a quiet status report. The cards still win.
    @Test func anOrchestratorWithNeedsYouCardsIsNeverHidden() {
        let needsYou = card(monitorActive: true).agent
            .applyingOrchestrateNeedsYou([OrchestrateNeedsYouCard(id: "act-1", unit: "ENG-1", headline: "ENG-1: pick one")])
        let withCards = BoardCard(
            agent: needsYou, column: .needsAttention, effectiveStatus: .waiting, enteredAt: Date(),
            children: [], isClockBearing: true, snoozeUntil: nil
        )
        #expect(!ConductorStore.canBeInFlight(withCards))
        #expect(ConductorStore.externalWaitLines(withCards).joined().contains("ENG-1: pick one"))
    }

    // MARK: - Prompt facts

    @Test func promptNamesWhatTheSessionWaitsOn() {
        let lines = ConductorStore.externalWaitLines(card(monitorActive: true, unit: unit()))
        let text = lines.joined(separator: "\n")
        #expect(text.contains("ENG-1"))
        #expect(text.contains("implementing"))
        #expect(text.contains("monitor/watcher is armed"))
    }

    @Test func promptFlagsAPausedUnit() {
        let lines = ConductorStore.externalWaitLines(
            card(unit: unit(stage: .verify, gate: "operator", paused: true))
        )
        #expect(lines.joined().contains("paused this unit for a human decision"))
    }

    /// A gate policy alone must not tell the model a human is needed.
    @Test func promptDoesNotFlagAnUnpausedGatePolicy() {
        let lines = ConductorStore.externalWaitLines(
            card(unit: unit(stage: .verify, gate: "operator"))
        )
        #expect(!lines.joined().contains("human decision"))
    }

    @Test func anOrdinarySessionAddsNoLines() {
        #expect(ConductorStore.externalWaitLines(card()).isEmpty)
    }
}
