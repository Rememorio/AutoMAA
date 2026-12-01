import Foundation

public enum WorkflowRunRequest: Equatable, Sendable {
    case newRound
    case resume(roundID: UUID)
    case restart(roundID: UUID)
}

public struct ExecutionRound: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let startedAt: Date
    public let number: Int

    public init(id: UUID = UUID(), startedAt: Date, number: Int = 1) {
        self.id = id
        self.startedAt = startedAt
        self.number = number
    }
}

extension ExecutionState {
    public func currentRound(for planID: UUID) -> ExecutionRound? {
        rounds?[planID.uuidString]
    }

    /// A new round has its own regular fight budget. Weekly progress and explicit game-day skips have longer scopes.
    @discardableResult
    public mutating func startRound(for planID: UUID, at date: Date, calendar: Calendar = .current) -> ExecutionRound {
        let previous = currentRound(for: planID)
        let number = previous.map { calendar.isDate($0.startedAt, inSameDayAs: date) ? $0.number + 1 : 1 } ?? 1
        let round = ExecutionRound(startedAt: date, number: number)
        let prefix = "\(planID.uuidString)/"
        let fightKeys = Set(fightResults?.keys.map { $0 } ?? []).union(fightProgress?.keys.map { $0 } ?? [])
        completedSteps = completedSteps.filter { !$0.hasPrefix(prefix) }
        for key in fightKeys where key.hasPrefix(prefix) {
            let old = fightProgress?[key]
            let saved = fightResults?[key]
            let weekly = old?.annihilation.flatMap { $0.status == .unconfirmed ? $0 : nil } ?? saved.flatMap {
                $0.status == .unconfirmed && ($0.kind == .annihilation || FightStagePolicy.isAnnihilation($0.stage ?? "")) ? $0 : nil
            }
            if var old, old.isRegularManuallyHandled, old.regularSkipIsRoundScoped != true {
                old.annihilation = weekly
                fightProgress?[key] = old
                fightResults?[key] = weekly ?? old.handledRegularResult
            } else if let weekly {
                var progress = FightProgress(regularStage: "")
                progress.annihilation = weekly
                if fightProgress == nil { fightProgress = [:] }
                fightProgress?[key] = progress
                if fightResults == nil { fightResults = [:] }
                fightResults?[key] = weekly
            } else {
                fightProgress?.removeValue(forKey: key)
                fightResults?.removeValue(forKey: key)
            }
        }
        if rounds == nil { rounds = [:] }
        rounds?[planID.uuidString] = round
        updatedAt = date
        return round
    }
}
