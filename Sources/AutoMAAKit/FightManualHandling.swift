import Foundation

extension FightResult {
    func matchesPhase(of result: FightResult) -> Bool {
        var phase = self
        // A task summary can acquire CLI drops after its phase checkpoint was saved.
        phase.totalDrops = result.totalDrops
        return phase == result
    }
}

extension ExecutionState {
    public func canHandleRegularWithoutRetry(_ key: String, expected: FightResult) -> Bool {
        guard expected.status == .unconfirmed, expected.kind != .annihilation,
              !FightStagePolicy.isAnnihilation(expected.stage ?? ""),
              fightResults?[key]?.matchesPhase(of: expected) == true else { return false }
        if let progress = fightProgress?[key] {
            return progress.regular?.matchesPhase(of: expected) == true && !progress.isRegularManuallyHandled
        }
        return expected.kind == .regular || FightStagePolicy.regularStage(from: expected.stage ?? "", times: 1) != nil
    }

    public mutating func handleRegularWithoutRetry(_ step: WorkflowStep, expected: FightResult, at date: Date) throws {
        guard step.task == .fight, canHandleRegularWithoutRetry(step.key, expected: expected) else {
            throw FightManualHandlingError.staleResult
        }
        var progress = fightProgress?[step.key] ?? FightProgress(regularStage: expected.stage ?? "")
        if progress.regular == nil { progress.regular = expected }
        progress.regularManuallyHandledAt = date
        progress.regularSkipIsRoundScoped = true
        if fightProgress == nil { fightProgress = [:] }
        fightProgress?[step.key] = progress
        record(progress.handledRegularResult!, for: step.key, at: date)
    }
}

extension ExecutionStateStore {
    public func handleRegularWithoutRetry(_ item: FightRecoveryItem, clients: [ClientConfiguration],
                                          at date: Date = Date()) throws -> ExecutionState {
        try handleRegularWithoutRetry(item.step, expected: item.result, clients: clients, at: date, review: item)
    }

    public func handleRegularWithoutRetry(_ step: WorkflowStep, expected: FightResult,
                                          clients: [ClientConfiguration], at date: Date = Date()) throws -> ExecutionState {
        try handleRegularWithoutRetry(step, expected: expected, clients: clients, at: date, review: nil)
    }

    private func handleRegularWithoutRetry(_ step: WorkflowStep, expected: FightResult, clients: [ClientConfiguration],
                                           at date: Date, review: FightRecoveryItem?) throws -> ExecutionState {
        try directories.prepare()
        let lock = try ProcessLock(url: directories.lock)
        return try withExtendedLifetime(lock) {
            let persisted = try loadForExecution()
            var state = persisted.forGameDays(of: clients, at: date)
            if let review {
                guard review.canHandleRegularWithoutRetry, let client = clients.first(where: { $0.id == step.clientID }),
                      review.matches(state, client: client, at: date) else { throw FightManualHandlingError.staleResult }
            }
            try state.handleRegularWithoutRetry(step, expected: expected, at: date)
            try HistoryStore(directories: directories).preserveInterruptedFights(from: persisted, beforeReplacingWith: state,
                sensitiveValues: clients.flatMap { $0.accounts.map(\.accountSelector) })
            try save(state)
            return state
        }
    }
}

public enum FightManualHandlingError: LocalizedError {
    case staleResult
    public var errorDescription: String? { "作战记录已变化，请刷新后重新检查" }
}
