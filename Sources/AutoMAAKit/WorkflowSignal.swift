import Foundation

/// Only structured, non-identifying information leaves the workflow through these signals.
public struct RunDigest: Equatable, Sendable {
    public enum Outcome: Sendable { case completed, partial, failed, stopped }
    public enum Attention: Sendable {
        case update, login, maintenance, account, screenCapture, timeout, client
    }
    public struct Account: Equatable, Sendable {
        var resolved = 0
        var total = 0
        var failed = false
        var unconfirmed = false
        var attention: Attention?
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
