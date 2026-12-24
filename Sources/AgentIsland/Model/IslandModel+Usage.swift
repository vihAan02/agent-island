import Foundation

/// The meters under the notch: the plan's limits, and the context of the open card's agent.
extension IslandModel {
    /// Figures older than this are fetched again, for as long as a card is open.
    static let limitsInterval: TimeInterval = 120

    /// Unfolds a meter to say more, or folds it up again. One is open at a time.
    func toggleMeter(_ meter: Meter, now: Date = Date()) {
        openMeter = openMeter == meter ? nil : meter
        for meter in Meter.allCases {
            let isOpen = meter == openMeter
            meterOpenness[meter.rawValue].retarget(to: isOpen ? 1 : 0, at: now, tuning: isOpen ? .cardOpen : .cardClose)
        }
        onChange()
    }

    /// Keeps the newest figures for each agent's plan.
    func note(_ new: UsageLimits?, for kind: AgentKind) {
        guard let new, new.readAt > limits[kind]?.readAt ?? .distantPast else { return }
        limits[kind] = new
        onChange()
    }

    /// Looks up the Claude plan's limits while a Claude card is open. Codex writes its own
    /// down after every answer, so those come in with everything else it does.
    func refreshLimits(for session: AgentSession, now: Date) {
        guard session.kind == .claude, now.timeIntervalSince(limitsCheckedAt) >= Self.limitsInterval else { return }
        limitsCheckedAt = now
        let pid = session.pid
        Task {
            // What is on disk shows at once, and is often recent enough.
            note(await Task.detached(priority: .utility) { ClaudeLimits.read() }.value, for: .claude)
            if let readAt = limits[.claude]?.readAt, now.timeIntervalSince(readAt) < Self.limitsInterval { return }
            note(await Task.detached(priority: .utility) { ClaudeLimits.refresh(pid: pid) }.value, for: .claude)
        }
    }
}
