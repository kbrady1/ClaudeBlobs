import Foundation

extension Agent {
    /// `waitReason` for an orchestrator whose run has open "Needs you" cards.
    static let orchestrateNeedsYouWaitReason = "orchestrate-needs-you"

    /// Whether this session orchestrates a run with open "Needs you" cards.
    /// Such a session needs the developer, so no automatic rule hides it:
    /// not the Conductor's in-flight verdict, and not the loop or monitor rule.
    var hasOrchestrateNeedsYou: Bool { !orchestrateNeedsYouCards.isEmpty }

    /// One-line summary of the open cards, e.g. `Needs you (2): ENG-1: pick one`.
    var orchestrateNeedsYouSummary: String? {
        guard let first = orchestrateNeedsYouCards.first else { return nil }
        return "Needs you (\(orchestrateNeedsYouCards.count)): \(first.headline)"
    }

    /// Records the run's open "Needs you" cards on an orchestrator, and shows
    /// it as waiting on the developer (the orange face).
    ///
    /// A permission prompt keeps its red face, because it is more urgent. A
    /// question the orchestrator asks itself keeps its own message, because
    /// that message says more than a card count. Both still carry the cards,
    /// so the cards keep them on screen.
    func applyingOrchestrateNeedsYou(_ cards: [OrchestrateNeedsYouCard]) -> Agent {
        guard !cards.isEmpty else { return self }
        var copy = self
        copy.orchestrateNeedsYouCards = cards
        if status == .permission { return copy }
        if status == .waiting && !isDone { return copy }
        copy.status = .waiting
        copy.waitReason = Self.orchestrateNeedsYouWaitReason
        copy.lastMessage = copy.orchestrateNeedsYouSummary
        return copy
    }
}
