import AutoMAAKit
import Foundation

enum PlanTaskStatus: Equatable, Sendable {
    case none, running, success, partial, skipped, failure, cancelled, attention
}

struct PlanTaskStatusSnapshot: Sendable {
    struct ActiveRun: Sendable {
        let planID: UUID?
        let runID: UUID?
        let phase: RunnerPhase
        var isCancelling = false
    }

    struct Account: Identifiable, Sendable {
        let step: WorkflowStep
        let status: PlanTaskStatus
        let fightResult: FightResult?
        let settledPhases: [FightResult]
        let expired: Bool
        var id: String { step.key }
    }

    let roundEntries: [LogEntry]
    let isPreparingRound: Bool
    let taskOrder: [TaskKind]
    private let accountsByTask: [TaskKind: [Account]]

    init(plan: AutomationPlan, clients: [ClientConfiguration], state: ExecutionState, entries: [LogEntry],
         weeklyAnnihilation: WeeklyAnnihilationState = .init(), activeRun: ActiveRun? = nil,
         now: Date = Date(), calendar: Calendar = .current) {
        var state = state.forGameDays(of: clients, at: now, calendar: calendar)
        state.prepareWeeklyAnnihilation(plan: plan, clients: clients, weekly: weeklyAnnihilation, at: now)
        var seenTasks: Set<TaskKind> = []
        taskOrder = plan.stepOrder.filter { seenTasks.insert($0).inserted }
        let enabled = taskOrder.filter(plan.isEnabled)
        var seenAccounts: Set<ActivityAccountID> = []
        let accounts = clients.filter(\.enabled).flatMap { client in
            client.accounts.filter(plan.includes).filter {
                seenAccounts.insert(.init(client: client.id, account: $0.id)).inserted
            }.map { (client.id, $0.id, client.kind) }
        }
        let steps = Set(enabled.flatMap { task in
            accounts.map { WorkflowStep(planID: plan.id, clientID: $0.0, accountID: $0.1, task: task) }
        })
        let round = state.currentRound(for: plan.id)
        let activeRunID = activeRun?.planID == plan.id ? activeRun?.runID : nil
        let planLog = entries.filter { $0.planID == plan.id }
        let current = activeRunID.map { id in planLog.filter { $0.runID == id } }
        let activeRoundID = current?.last(where: { $0.roundID != nil })?.roundID
        let preparing = activeRun?.planID == plan.id && (current?.isEmpty != false || activeRoundID != round?.id)
        isPreparingRound = preparing
        let clientKinds = Dictionary(clients.map { ($0.id, $0.kind) }, uniquingKeysWith: { first, _ in first })
        let today = planLog.filter { entry in
            guard entry.roundID == round?.id else { return false }
            if let kind = entry.clientID.flatMap({ clientKinds[$0] }) {
                return GameDay.contains(entry.timestamp, for: kind, at: now)
            }
            return clientKinds.values.contains { GameDay.contains(entry.timestamp, for: $0, at: now) }
        }
        if preparing || (activeRunID != nil && round == nil) {
            roundEntries = current ?? []
        } else if let activeRunID {
            let todaysIDs = Set(today.map(\.id))
            roundEntries = planLog.filter { $0.runID == activeRunID || todaysIDs.contains($0.id) }
        } else {
            roundEntries = today
        }
        // The shared weekly checkpoint can include another plan's run. Only this round's
        // executed phases establish an annihilation count for the selected plan.
        var settledAnnihilation: [WorkflowStep: FightResult] = [:]
        for entry in roundEntries where entry.task == .fight && !entry.isCarriedForwardFight {
            guard let step = Self.step(entry) else { continue }
            let phases = entry.executedFightPhases ?? [entry.fightResult].compactMap { $0 }
            if let result = phases.last(where: { $0.status == .completed && $0.times > 0 && Self.isAnnihilation($0) }) {
                settledAnnihilation[step] = result
            }
        }
        var latest: [WorkflowStep: LogEntry] = [:]
        for entry in today {
            if let step = Self.step(entry), steps.contains(step) { latest[step] = entry }
        }
        var interruptions: [WorkflowStep: PlanTaskStatus] = [:]
        let runs = Dictionary(grouping: today.filter { $0.runID != nil }, by: { $0.runID! })
        for run in runs.values {
            guard let end = run.last, end.phase == .cancelled || end.phase == .failed,
                  let last = run.last(where: { Self.step($0).map(steps.contains) == true }),
                  let step = Self.step(last), Self.isInFlight(last), latest[step]?.id == last.id else { continue }
            interruptions[step] = end.phase == .cancelled ? .cancelled : .failure
        }
        var running: WorkflowStep?
        if let activeRun, let current {
            if activeRun.isCancelling,
               let last = current.last(where: { Self.step($0).map(steps.contains) == true }),
               let step = Self.step(last), Self.isInFlight(last) {
                interruptions[step] = .cancelled
            } else if activeRun.phase == .runningTask, let last = current.last,
                      let step = Self.step(last), steps.contains(step), Self.isInFlight(last),
                      !state.isResolved(step.key) {
                running = step
            }
        }
        accountsByTask = Dictionary(uniqueKeysWithValues: enabled.map { task in
            let targets = accounts.map { clientID, accountID, kind in
                let step = WorkflowStep(planID: plan.id, clientID: clientID, accountID: accountID, task: task)
                if let round, !GameDay.contains(round.startedAt, for: kind, at: now) {
                    let status: PlanTaskStatus = !preparing && running == step ? .running : .none
                    return Account(step: step, status: status, fightResult: nil, settledPhases: [], expired: true)
                }
                let entry = latest[step]
                let status: PlanTaskStatus
                if preparing {
                    status = .none
                } else if running == step {
                    status = .running
                } else if let activeRunID, let entry, entry.runID == activeRunID, Self.isFightFallback(entry) {
                    status = interruptions[step] ?? .none
                } else {
                    status = Self.outcome(step, state: state, latest: entry, interruption: interruptions[step])
                }
                let result = state.fightResults?[step.key]
                let progress = state.fightProgress?[step.key]
                let regular = (progress?.regular ?? result).flatMap {
                    $0.status == .completed && $0.times > 0 && !Self.isAnnihilation($0) ? $0 : nil
                }
                let settled = [settledAnnihilation[step], regular].compactMap { $0 }
                return Account(step: step, status: status, fightResult: result, settledPhases: settled, expired: false)
            }
            return (task, targets)
        })
    }

    func accounts(for task: TaskKind) -> [Account] { accountsByTask[task] ?? [] }

    private static func isAnnihilation(_ result: FightResult) -> Bool {
        result.kind == .annihilation || FightStagePolicy.isAnnihilation(result.stage ?? "")
    }

    func status(for task: TaskKind, hasPendingIssue: Bool = false) -> PlanTaskStatus {
        let targets = accounts(for: task)
        guard !targets.isEmpty else { return .none }
        for status in [PlanTaskStatus.running, .failure, .attention, .cancelled]
        where targets.contains(where: { $0.status == status }) { return status }
        if hasPendingIssue { return .attention }
        if targets.allSatisfy({ $0.status == .success }) { return .success }
        if targets.contains(where: { $0.status == .skipped }) { return .skipped }
        if targets.contains(where: { $0.status == .success }) { return .partial }
        return .none
    }

    private static func outcome(_ step: WorkflowStep, state: ExecutionState, latest: LogEntry?,
                                interruption: PlanTaskStatus?) -> PlanTaskStatus {
        if step.task == .fight {
            if let result = state.fightResults?[step.key] {
                switch result.status {
                case .completed: return .success
                case .unconfirmed: return .attention
                case .manuallyHandled: return .skipped
                case .unnecessary: return result.reason == .navigationUnavailable ? .attention : .skipped
                case .failed:
                    if let interruption { return interruption }
                    return latest?.level == .success ? .none : .failure
                }
            }
            if state.fightProgress?[step.key]?.isRegularManuallyHandled == true { return .skipped }
        }
        if state.completedSteps.contains(step.key) { return .success }
        if let result = latest?.fightResult {
            switch result.status {
            case .unconfirmed: return .attention
            case .manuallyHandled: return .skipped
            case .unnecessary: return result.reason == .navigationUnavailable ? .attention : .skipped
            case .failed: return .failure
            case .completed: return .none
            }
        }
        if let interruption { return interruption }
        switch latest?.level {
        case .error: return .failure
        case .warning: return .attention
        default: return .none
        }
    }

    private static func step(_ entry: LogEntry) -> WorkflowStep? {
        guard let plan = entry.planID, let client = entry.clientID,
              let account = entry.accountID, let task = entry.task else { return nil }
        return WorkflowStep(planID: plan, clientID: client, accountID: account, task: task)
    }

    private static func isInFlight(_ entry: LogEntry) -> Bool {
        entry.phase == .runningTask
            && ((entry.fightResult == nil && (entry.level == .info || entry.level == .warning)) || isFightFallback(entry))
    }

    private static func isFightFallback(_ entry: LogEntry) -> Bool {
        entry.level == .warning && entry.fightResult.map { FightStagePolicy.canChangeStage(after: $0) } == true
    }
}
