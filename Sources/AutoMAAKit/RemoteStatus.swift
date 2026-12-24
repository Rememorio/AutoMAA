import Foundation

/// An allowlist of public fields, shared by the local CLI and paired devices.
/// Never encode configuration, log entries or a lock identity into the response.
public struct RemoteStatus: Codable, Sendable {
    public struct Plan: Codable, Sendable {
        public let id: UUID
        public let number: Int
        public let accountCount: Int
        public let tasks: [String]
        public let nextRunAt: Date?
        public let ready: Bool
        public let canStart: Bool
        public let resumeRoundID: UUID?
        public let restartRoundID: UUID?
        public let needsReview: Bool
        public let sanity: [Sanity]
    }

    public struct Sanity: Codable, Sendable {
        public let accountNumber: Int
        public let current: Int
        public let maximum: Int
        public let observedAt: Date
    }

    public struct Run: Codable, Sendable {
        public enum Outcome: String, Codable, Sendable {
            case running, completed, partial, failed, stopped, interrupted
        }

        public let id: UUID
        public let planID: UUID
        public let planNumber: Int?
        public let startedAt: Date
        public let updatedAt: Date
        public let outcome: Outcome
        public let phase: RunnerPhase
        public let progress: Double
        public let accountNumber: Int?
        public let accountCount: Int?
        public let task: String?
        public let completedSteps: Int
        public let totalSteps: Int?
        public let unexecutedSteps: Int?
        public let needsAttention: Bool
        public let reason: String?
        public let stale: Bool
        public let stopping: Bool
    }

    public let schemaVersion: Int
    public let generatedAt: Date
    public let busy: Bool
    public let active: Run?
    public let plans: [Plan]
    public let history: [Run]

    public func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    public static func read(in directories: AppDirectories, now: Date = Date()) throws -> Self {
        let configuration = try ConfigurationStore(directories: directories).readExisting()
        return try read(in: directories, configuration: configuration, now: now)
    }

    static func read(in directories: AppDirectories, configuration: AppConfiguration, now: Date) throws -> Self {
        let entries = try HistoryStore(directories: directories).readEntries()
        let state = try ExecutionStateStore(directories: directories).loadForExecution()
        let weekly = try WeeklyAnnihilationStore(directories: directories).load()
        let memory = try FightStageMemoryStore(directories: directories).load()
        let readings = try AccountSanityStore(directories: directories).load()
        let plans = configuration.plans.enumerated().map { index, plan in
            let accounts = configuration.targets(of: plan)
            let sanity = accounts.enumerated().compactMap { position, target -> Sanity? in
                guard let value = readings.reading(client: target.client, account: target.account),
                      value.isReliable, value.observedAt <= now,
                      now.timeIntervalSince(value.observedAt) < 24 * 3600 else { return nil }
                return Sanity(accountNumber: position + 1, current: value.current, maximum: value.maximum,
                              observedAt: value.observedAt)
            }
            let continuation = PlanContinuation(configuration: configuration, planID: plan.id, state: state,
                                                history: [], weeklyAnnihilation: weekly, stageMemory: memory, now: now)
            let round = continuation.resumableRoundID
            let needsReview = continuation.needsChoiceToContinue
            let ready = !ConfigurationValidator.readinessProblems(in: configuration, planID: plan.id, fightStageMemory: memory)
                .contains { $0.severity == .error }
            let canStart = ready && (round == nil || continuation.newRoundTasks > 0)
            return Plan(id: plan.id, number: index + 1, accountCount: accounts.count, tasks: plan.enabledTasks.map(\.title),
                        nextRunAt: PlanScheduleFormatter.nextRunDate(plan.schedule, after: now),
                        ready: ready, canStart: canStart, resumeRoundID: ready && !needsReview ? round : nil,
                        restartRoundID: canStart ? round : nil, needsReview: needsReview, sanity: sanity)
        }

        let sessions = ActivityHistory.sessions(from: entries)
        let control = WorkflowRunControl(directories: directories)
        let live = control.activeRun()
        let active = live.flatMap { identity -> Run? in
            let session = sessions.first { $0.runID == identity.runID && $0.planID == identity.planID }
            let acquired = try? directories.lock.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            guard let start = session?.startedAt ?? acquired else { return nil }
            let plan = configuration.plans.first { $0.id == identity.planID }
            let accounts = plan.map { configuration.targets(of: $0) }
            let last = session?.entries.last
            let updated = last?.timestamp ?? start
            let index = accounts?.firstIndex { $0.client.id == last?.clientID && $0.account.id == last?.accountID }
            return Run(id: identity.runID, planID: identity.planID,
                       planNumber: plans.first { $0.id == identity.planID }?.number,
                       startedAt: start, updatedAt: updated, outcome: .running, phase: last?.phase ?? .preparing,
                       progress: min(1, max(0, last?.progress ?? 0)), accountNumber: index.map { $0 + 1 },
                       accountCount: accounts?.count, task: last?.task?.title, completedSteps: session?.completedTaskCount ?? 0,
                       totalSteps: plan.map { $0.enabledTasks.count * (accounts?.count ?? 0) }, unexecutedSteps: nil,
                       needsAttention: last?.phase == .attention, reason: nil,
                       stale: last == nil || updated > now || now.timeIntervalSince(updated) > 300,
                       stopping: control.isStopRequested(for: identity))
        }
        let history = sessions.lazy.filter { $0.runID != live?.runID }.compactMap { session -> Run? in
            guard let id = session.runID, let planID = session.planID else { return nil }
            return Run(history: session, id: id, planID: planID, planNumber: plans.first { $0.id == planID }?.number)
        }
        return Self(schemaVersion: 1, generatedAt: now, busy: live != nil || ProcessLock.isHeld(at: directories.lock),
                    active: active, plans: plans, history: Array(history.prefix(20)))
    }
}

private extension AppConfiguration {
    func targets(of plan: AutomationPlan) -> [(client: ClientConfiguration, account: AccountConfiguration)] {
        clients.filter(\.enabled).flatMap { client in
            client.accounts.filter(plan.includes).map { (client, $0) }
        }
    }
}

private extension RemoteStatus.Run {
    init(history session: ActivitySession, id: UUID, planID: UUID, planNumber: Int?) {
        // A notification failure can append a .completed warning with no run summary.
        let end = session.entries.last {
            $0.phase == .failed || $0.phase == .cancelled
                || ($0.phase == .completed && ($0.level == .success || $0.runSummary != nil))
        }
        let last = end ?? session.entries.last
        let summary = session.runSummary
        let outcome: Outcome = switch end?.phase {
        case .failed: .failed
        case .cancelled: .stopped
        case .completed: summary?.isPartial == true ? .partial : .completed
        default: .interrupted
        }
        let reason: String?
        switch outcome {
        case .interrupted:
            reason = "未记录结束状态"
        case .failed, .partial:
            let fight = session.entries.last { $0.fightResult?.isResolved == false }?.fightResult
            reason = end?.startBlocker?.title ?? fight?.reason?.recordedTitle ?? "请在 Mac 查看运行记录"
        case .completed where end?.level == .warning:
            reason = "有待确认的提醒"
        default:
            reason = nil
        }
        self.init(id: id, planID: planID, planNumber: planNumber, startedAt: session.startedAt,
                  updatedAt: last?.timestamp ?? session.endedAt, outcome: outcome, phase: last?.phase ?? .idle,
                  progress: min(1, max(0, last?.progress ?? 0)), accountNumber: nil, accountCount: nil, task: nil,
                  completedSteps: session.completedTaskCount, totalSteps: summary?.totalSteps,
                  unexecutedSteps: summary?.unexecutedSteps, needsAttention: reason != nil,
                  reason: reason, stale: outcome == .interrupted, stopping: false)
    }
}
