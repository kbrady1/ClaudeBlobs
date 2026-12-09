import Foundation

extension Agent {
    /// How long a worker may go without writing its status file before the
    /// board surfaces it as stalled. Set `orchestrateSilenceMinutes` in
    /// UserDefaults to a positive number of minutes to enable the timeout.
    /// The default is no timeout: silence never surfaces a worker.
    static var orchestrateSilenceThreshold: TimeInterval {
        let minutes = UserDefaults.standard.integer(forKey: "orchestrateSilenceMinutes")
        return minutes > 0 ? TimeInterval(minutes) * 60 : .infinity
    }

    /// Seconds since this session last wrote its status file.
    func silenceSeconds(now: Date = Date()) -> TimeInterval {
        now.timeIntervalSince1970 - TimeInterval(updatedAt) / 1000
    }

    /// Whether an orchestrated worker needs the developer despite its
    /// orchestrator. The orchestrator drives the worker whatever the worker
    /// says, so only silence past the threshold hands it back.
    func orchestrateNeedsHuman(now: Date = Date(), silenceThreshold: TimeInterval = Agent.orchestrateSilenceThreshold) -> Bool {
        silenceSeconds(now: now) > silenceThreshold
    }
}
