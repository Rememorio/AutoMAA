import Foundation

/// Only structured, non-identifying information leaves the workflow through these signals.
public struct RunDigest: Equatable, Sendable {
    public enum Outcome: Sendable { case completed, partial, failed, stopped }
    public enum Attention: String, Codable, Sendable {
        case update, login, maintenance, account, screenCapture, timeout, connection, client
    }
    public struct Account: Codable, Equatable, Sendable {
        var number: Int
        var client: ClientKind
        var resolved = 0
        var total = 0
        var completed: [TaskKind] = []
        var failures: [TaskKind] = []
        var unconfirmed = false
        var attention: Attention?
        var battles: [Battle] = []
        var drops: [FightDrops.Highlight] = []
        var sanity: SanityReading?
    }

    struct Battle: Codable, Equatable, Sendable {
        let stage: String
        let count: Int
        let lowerBound: Bool
        let reason: FightStopReason?

        init(_ result: FightResult, sensitiveValues: [String]) {
            count = result.times
            lowerBound = (result.unrecognizedSettlements ?? 0) > 0
            reason = result.reason
            stage = result.kind == .annihilation ? "剿灭" : Self.stageCode(result.stage, count: count, sensitiveValues: sensitiveValues)
        }

        static func stageCode(_ stage: String?, count: Int, sensitiveValues: [String]) -> String {
            guard let code = FightStagePolicy.regularStage(from: stage ?? "", times: count),
                  code.utf8.count <= 24, code.wholeMatch(of: /[A-Z0-9]{1,6}(?:-[A-Z0-9]{1,6}){1,4}/) != nil,
                  SensitiveDataRedactor.redact(code, sensitiveValues: sensitiveValues) == code else { return "作战" }
            return code
        }
    }

    public let runID: UUID
    public let planID: UUID
    public let outcome: Outcome
    public let steps: WorkflowRunSummary?
    public let accounts: [Account]
    public let needsAttention: Bool
    public let blocker: WorkflowStartBlocker?
    public let finishedAt: Date

    init(runID: UUID, planID: UUID, report: WorkflowReport, finishedAt: Date) {
        self.runID = runID
        self.planID = planID
        self.finishedAt = finishedAt
        steps = report.runSummary
        accounts = report.accounts
        blocker = report.blocker
        needsAttention = !report.attentionMessages.isEmpty || report.unconfirmedSteps > 0 || blocker != nil
        if report.fatalError != nil { outcome = .failed }
        else if report.cancelled { outcome = .stopped }
        else if !report.isSuccess { outcome = .partial }
        else { outcome = .completed }
    }
}

public enum WorkflowSignal: Sendable {
    case started(runID: UUID, at: Date, accountCount: Int)
    case recruitment(account: Int, highestRarity: Int?, count: Int)
    case finished(RunDigest)
}
