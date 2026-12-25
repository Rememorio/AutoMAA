import Foundation
import OSLog

struct MonotonicProgress {
    private(set) var value = 0.0

    mutating func reset() {
        value = 0
    }

    mutating func advance(to proposedValue: Double) -> Double {
        let normalized = proposedValue.isFinite ? min(max(proposedValue, 0), 1) : 0
        value = max(value, normalized)
        return value
    }
}

private struct TaskRunOutcome {
    let succeeded: Bool
    let recoveredAfterRetry: Bool
    let notices: [WorkflowNotice]
    let failureDetails: String?
    var fightResult: FightResult? = nil
    var fightDescription: String? = nil
    var executedFightPhases: [FightResult] = []
    var drops = FightDrops()
    var commandCancelled = false
    var heldEarlierBatch = false
    var expiredBeforeDispatch = false
    var rejectedStageBeforeStart = false

    var currentBattles: ArraySlice<FightResult> {
        // A held, undispatched batch refers to evidence from a previous run.
        let held = heldEarlierBatch && !succeeded && !expiredBeforeDispatch
        return executedFightPhases.dropLast(held ? 1 : 0)
    }

    func summarizingFightPhases(_ phases: [(kind: FightKind, result: FightResult)]) -> Self {
        var outcome = self
        outcome.executedFightPhases = phases.map(\.result)
        guard phases.count > 1, var result = fightResult else { return outcome }
        func title(_ kind: FightKind) -> String { kind == .annihilation ? "剿灭" : "常规" }
        outcome.fightDescription = "：" + phases.map { title($0.kind) + $0.result.description }.joined(separator: "；")
        let drops = phases.compactMap { phase in
            phase.result.totalDrops.map { title(phase.kind) + "：" + $0 }
        }
        result.totalDrops = drops.isEmpty ? nil : drops.joined(separator: "\n")
        if phases.allSatisfy({ $0.result.isResolved }) {
            let completed = phases.filter { $0.result.times > 0 }
            result.times = completed.reduce(0) { $0 + $1.result.times }
            result.status = result.times > 0 ? .completed : .unnecessary
            result.stage = completed.map { $0.result.stage ?? title($0.kind) }.joined(separator: " + ")
            result.kind = completed.count == 1 ? completed.first?.result.kind : nil
            result.reason = nil
            let unrecognized = completed.reduce(0) { $0 + ($1.result.unrecognizedSettlements ?? 0) }
            result.unrecognizedSettlements = unrecognized > 0 ? unrecognized : nil
            let missingDrops = completed.reduce(0) { $0 + ($1.result.missingDropRuns ?? 0) }
            result.missingDropRuns = missingDrops > 0 ? missingDrops : nil
        }
        outcome.fightResult = result
        return outcome
    }
}

private struct GameDayEnded: Error {}

private struct MaintenanceCommandOutcome {
    let result: CommandResult
    let recoveredAfterRetry: Bool
}

private struct InterventionImpact {
    let accounts: Int
    let skippedSteps: Int
}

private enum StagedMAAUpdateResult {
    case success(changed: Bool, recoveredAfterRetry: Bool)
    case incompatible(MAAResourceCompatibilityIssue)
    case failed(String)
    case cancelled
}

private enum StableCoreUpdatePreflight {
    case proceed(recoveredAfterRetry: Bool)
    case deferred(current: MAASemanticVersion, stable: MAASemanticVersion, recoveredAfterRetry: Bool)
    case failed(String)
    case cancelled
}

struct ClientShutdownPolicy: Sendable, Equatable {
    let maaGracePeriod: TimeInterval
    let systemGracePeriod: TimeInterval
    let forcedGracePeriod: TimeInterval

    static let playCover = ClientShutdownPolicy(
        maaGracePeriod: 5,
        systemGracePeriod: 5,
        forcedGracePeriod: 8
    )
}

private struct ClientShutdownState {
    let processRunning: Bool
    let portOpen: Bool

    var isClosed: Bool { !processRunning && !portOpen }
    var description: String {
        "进程：\(processRunning ? "仍在运行" : "已退出") · MaaTools 端口：\(portOpen ? "仍开放" : "已释放")"
    }
}

struct MAACommandTimeoutPolicy: Sendable, Equatable {
    let startup: TimeInterval
    let startupUpdate: TimeInterval
    let shutdown: TimeInterval
    let fight: TimeInterval
    let recruitBase: TimeInterval
    let recruitPerSlot: TimeInterval
    let recruitMaximum: TimeInterval
    let infrastQueueRotation: TimeInterval
    let infrastFullShift: TimeInterval
    let infrastCustomSchedule: TimeInterval
    let mall: TimeInterval
    let award: TimeInterval

    static let standard = MAACommandTimeoutPolicy(
        startup: 120,
        startupUpdate: 10 * 60,
        shutdown: 60,
        fight: 7_200,
        recruitBase: 180,
        recruitPerSlot: 60,
        recruitMaximum: 900,
        infrastQueueRotation: 900,
        infrastFullShift: 1_800,
        infrastCustomSchedule: 3_600,
        mall: 600,
        award: 300
    )

    func taskTimeout(for task: TaskKind, plan: AutomationPlan) -> TimeInterval {
        switch task {
        case .fight:
            fight
        case .recruit:
            min(recruitMaximum, recruitBase + recruitPerSlot * Double(max(0, plan.recruit.effectiveTimes)))
        case .infrast:
            switch plan.infrast.effectiveMode {
            case .queueRotation: infrastQueueRotation
            case .fullShift: infrastFullShift
            case .customSchedule: infrastCustomSchedule
            }
        case .mall:
            mall
        case .award:
            award
        }
    }
}

@MainActor
public final class WorkflowRunner {
    public typealias EventSink = @MainActor @Sendable (RunnerEvent) -> Void
    public typealias SignalSink = @MainActor @Sendable (WorkflowSignal) -> Void
    public typealias UpdateProgressSink = @MainActor @Sendable (UpdateProgress?) -> Void
    public typealias NoticeSink = @MainActor @Sendable ([WorkflowNotice], UUID) async -> NotificationDeliveryResult

    private let directories: AppDirectories
    private let commandRunner: any CommandRunning
    private let resourceProbeExecutable: URL
    private let resourceProbeTimeout: TimeInterval
    private let coreReleaseManifestFetcher: any MAACoreReleaseManifestFetching
    private let portProbe: any PortProbing
    private let gameController: any GameProcessControlling
    private let hasScreenCaptureAccess: @MainActor @Sendable () -> Bool
    private let shutdownPolicy: ClientShutdownPolicy
    private let timeoutPolicy: MAACommandTimeoutPolicy
    private let maintenanceRetryDelay: Duration
    private let maintenanceDownloadStallTimeout: TimeInterval
    private let historyStore: HistoryStore
    private let diagnosticLogStore: DiagnosticLogStore
    private let stateStore: ExecutionStateStore
    private let accountSanityStore: AccountSanityStore
    private let fightStageMemoryStore: FightStageMemoryStore
    private let weeklyAnnihilationStore: WeeklyAnnihilationStore
    private let now: @MainActor @Sendable () -> Date
    private let noticeSink: NoticeSink?
    private let eventSink: EventSink
    private let updateProgressSink: UpdateProgressSink?
    private var currentPlanID: UUID?
    private var currentRunID: UUID?
    private var currentRoundID: UUID?
    private var currentSensitiveValues: [String] = []
    private var reportedHistoryWriteError = false
    private var runProgress = MonotonicProgress()
    private var restartedAccountsByClient: [UUID: Set<UUID>] = [:]
    private var maaDownloadRecoveryMessage: String?
    private var ownedClients: [UUID: GameProcessIdentity] = [:]

    public convenience init(
        directories: AppDirectories = .init(),
        resourceProbeExecutable: URL? = nil,
        updateProgressSink: UpdateProgressSink? = nil,
        eventSink: @escaping EventSink = { _ in }
    ) {
        self.init(
            directories: directories,
            portProbe: PortProbe(),
            gameController: GameProcessController(),
            shutdownPolicy: .playCover,
            resourceProbeExecutable: resourceProbeExecutable,
            noticeSink: nil,
            updateProgressSink: updateProgressSink,
            eventSink: eventSink
        )
    }

    public convenience init(
        directories: AppDirectories = .init(),
        resourceProbeExecutable: URL? = nil,
        noticeSink: NoticeSink?,
        eventSink: @escaping EventSink
    ) {
        self.init(
            directories: directories,
            portProbe: PortProbe(),
            gameController: GameProcessController(),
            shutdownPolicy: .playCover,
            resourceProbeExecutable: resourceProbeExecutable,
            noticeSink: noticeSink,
            eventSink: eventSink
        )
    }

    init(
        directories: AppDirectories,
        portProbe: any PortProbing,
        gameController: any GameProcessControlling,
        shutdownPolicy: ClientShutdownPolicy,
        commandRunner: any CommandRunning = CommandRunner(),
        hasScreenCaptureAccess: @escaping @MainActor @Sendable () -> Bool = ScreenCaptureAccess.isGranted,
        timeoutPolicy: MAACommandTimeoutPolicy = .standard,
        maintenanceRetryDelay: Duration = UpdatePolicy.retryDelay,
        maintenanceDownloadStallTimeout: TimeInterval = UpdatePolicy.downloadStallTimeout,
        resourceProbeExecutable: URL? = nil,
        resourceProbeTimeout: TimeInterval = 30,
        coreReleaseManifestFetcher: any MAACoreReleaseManifestFetching = MAACoreReleaseManifestClient(),
        now: @escaping @MainActor @Sendable () -> Date = { Date() },
        noticeSink: NoticeSink? = nil,
        updateProgressSink: UpdateProgressSink? = nil,
        eventSink: @escaping EventSink = { _ in }
    ) {
        self.directories = directories
        self.portProbe = portProbe
        self.gameController = gameController
        self.hasScreenCaptureAccess = hasScreenCaptureAccess
        self.shutdownPolicy = shutdownPolicy
        self.commandRunner = commandRunner
        self.timeoutPolicy = timeoutPolicy
        self.maintenanceRetryDelay = maintenanceRetryDelay
        self.maintenanceDownloadStallTimeout = maintenanceDownloadStallTimeout
        self.resourceProbeExecutable = resourceProbeExecutable ?? Self.defaultResourceProbeExecutable()
        self.resourceProbeTimeout = resourceProbeTimeout
        self.coreReleaseManifestFetcher = coreReleaseManifestFetcher
        historyStore = HistoryStore(directories: directories)
        diagnosticLogStore = DiagnosticLogStore(directories: directories)
        stateStore = ExecutionStateStore(directories: directories)
        accountSanityStore = AccountSanityStore(directories: directories)
        fightStageMemoryStore = FightStageMemoryStore(directories: directories)
        weeklyAnnihilationStore = WeeklyAnnihilationStore(directories: directories)
        self.now = now
        self.noticeSink = noticeSink
        self.eventSink = eventSink
        self.updateProgressSink = updateProgressSink
    }

    public func run(
        _ configuration: AppConfiguration,
        planID: UUID,
        request: WorkflowRunRequest = .newRound,
        retryStep: WorkflowStep? = nil,
        reviewedFight: FightRecoveryItem? = nil,
        includingUncertainFights: [FightRecoveryItem] = [],
        signal: SignalSink? = nil
    ) async -> WorkflowReport {
        let runID = UUID()
        let control = WorkflowRunControl(directories: directories)
        let task = Task {
            await runWorkflow(configuration, planID: planID, request: request, retryStep: retryStep ?? reviewedFight?.step,
                              reviewedFight: reviewedFight, includingUncertainFights: includingUncertainFights,
                              runID: runID, signal: signal)
        }
        let monitor = Task {
            while !Task.isCancelled {
                if let identity = control.activeRun(), identity.runID == runID,
                   control.isStopRequested(for: identity) {
                    task.cancel()
                    return
                }
                do { try await Task.sleep(for: .milliseconds(200)) }
                catch { return }
            }
        }
        let report = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        monitor.cancel()
        await monitor.value
        signal?(.finished(RunDigest(runID: runID, planID: planID, report: report, finishedAt: now())))
        return report
    }

    private func runWorkflow(
        _ configuration: AppConfiguration,
        planID: UUID,
        request: WorkflowRunRequest,
        retryStep: WorkflowStep?,
        reviewedFight: FightRecoveryItem?,
        includingUncertainFights: [FightRecoveryItem],
        runID: UUID,
        signal: SignalSink?
    ) async -> WorkflowReport {
        var report = WorkflowReport()
        guard currentRunID == nil else {
            report.fatalError = RuntimeError.alreadyRunning.localizedDescription
            return report
        }
        var lock: ProcessLock?
        var lease: CaffeinateLease?
        defer { withExtendedLifetime((lock, lease)) {} }
        let control = WorkflowRunControl(directories: directories)
        var identity: WorkflowRunIdentity?
        defer { if let identity { control.finish(identity) } }
        beginActivity(runID: runID, sensitiveValues: configuration.clients.flatMap { $0.accounts.map(\.accountSelector) })
        defer { endActivity() }
        currentPlanID = nil
        guard var plan = configuration.plans.first(where: { $0.id == planID }) else {
            report.fatalError = "找不到要运行的自动化方案"
            emit(.failed, report.fatalError ?? "方案不存在", 0, .error)
            return report
        }
        currentPlanID = plan.id
        // Keep the plan's numbering when retrying a single account or resuming across server resets.
        let accountIDs = configuration.clients.filter(\.enabled).flatMap { $0.accounts.filter(plan.includes).map(\.id) }
        let accountNumbers = Dictionary(zip(accountIDs, 1...), uniquingKeysWith: { first, _ in first })
        defer {
            currentPlanID = nil
            currentRoundID = nil
        }
        if let retryStep {
            guard retryStep.planID == planID,
                  let client = configuration.clients.first(where: { $0.id == retryStep.clientID && $0.enabled }),
                  let account = client.accounts.first(where: { $0.id == retryStep.accountID }),
                  plan.includes(account), plan.enabledTasks.contains(retryStep.task) else {
                report.fatalError = "重跑对象已停用或不再属于当前方案，请检查配置"
                emit(.failed, report.fatalError!, 0, .error)
                return report
            }
            plan.includesAllEnabledAccounts = false
            plan.accountIDs = [retryStep.accountID]
            plan.stepOrder = [retryStep.task]
        }
        if let problem = ConfigurationValidator.readinessProblems(
            in: configuration,
            planID: plan.id
        ).first(where: { $0.severity == .error }) {
            report.fatalError = problem.message
            emit(.failed, problem.message, 0, .error)
            return report
        }
        guard !plan.enabledTasks.isEmpty else {
            report.fatalError = "「\(plan.displayName)」没有启用任何步骤"
            emit(.failed, report.fatalError ?? "方案没有任务", 0, .error)
            return report
        }
        guard configuration.clients.contains(where: { client in
            client.enabled && client.accounts.contains(where: plan.includes)
        }) else {
            report.fatalError = "「\(plan.displayName)」没有可执行的账号"
            emit(.failed, report.fatalError ?? "方案没有账号", 0, .error)
            return report
        }
        do {
            try directories.prepare()
            guard FileManager.default.isExecutableFile(atPath: configuration.cliPath) else {
                throw CommandRunnerError.executableNotFound(configuration.cliPath)
            }
            lock = try ProcessLock(url: directories.lock)
            if let lock {
                let current = WorkflowRunIdentity(runID: runID, planID: planID, lockID: lock.identity)
                try control.activate(current)
                identity = current
            }
            lease = CaffeinateLease()
        } catch {
            report.fatalError = error.localizedDescription
            emit(.failed, error.localizedDescription, 0, .error)
            return report
        }
        _ = lock
        _ = lease

        let runDate = now()
        var fightStageMemory: FightStageMemory
        do {
            fightStageMemory = try fightStageMemoryStore.load()
        } catch {
            report.fatalError = "无法读取常规关卡记录：\(error.localizedDescription)"
            emit(.failed, report.fatalError ?? "常规关卡记录无法读取", 0, .error)
            return report
        }
        let persistedState: ExecutionState
        var state: ExecutionState
        var weeklyAnnihilation: WeeklyAnnihilationState
        do {
            persistedState = try stateStore.loadForExecution()
            state = persistedState.forGameDays(of: configuration.clients, at: runDate)
            weeklyAnnihilation = try weeklyAnnihilationStore.load()
        }
        catch {
            report.fatalError = "无法读取执行记录，请检查记录文件：\(error.localizedDescription)"
            emit(.failed, report.fatalError!, 0, .error)
            return report
        }
        let current = PlanContinuation(configuration: configuration, planID: planID, state: state,
                                       history: [], weeklyAnnihilation: weeklyAnnihilation, stageMemory: fightStageMemory, now: runDate)
        let isResume: Bool
        if case .resume = request { isResume = true } else { isResume = false }
        if retryStep != nil && !isResume {
            report.fatalError = FightManualHandlingError.staleResult.localizedDescription
            emit(.failed, report.fatalError!, 0, .error)
            return report
        }
        if let reviewedFight, retryStep != reviewedFight.step || !current.fightRecoveryItems.contains(reviewedFight) {
            report.fatalError = FightManualHandlingError.staleResult.localizedDescription
            emit(.failed, report.fatalError!, 0, .error)
            return report
        }
        guard includingUncertainFights.allSatisfy({ isResume && current.fightRecoveryItems.contains($0) }) else {
            report.fatalError = FightManualHandlingError.staleResult.localizedDescription
            emit(.failed, report.fatalError!, 0, .error)
            return report
        }
        let authorized = Set(includingUncertainFights.map(\.step.key))
        let safeToResume = isResume ? Set(current.fightRecoveryItems.filter(\.canRetrySafely).map(\.step.key)) : []
        let round: ExecutionRound
        switch request {
        case let .restart(roundID) where current.resumableRoundID != roundID || current.newRoundTasks == 0:
            report.fatalError = "当前轮次已变化，请重新查看方案"
            emit(.failed, report.fatalError!, 0, .error)
            return report
        case .newRound, .restart:
            round = state.startRound(for: planID, at: runDate)
        case let .resume(roundID):
            guard let current = state.currentRound(for: planID), current.id == roundID else {
                report.fatalError = "上次运行已结束，请返回方案查看"
                emit(.failed, report.fatalError!, 0, .error)
                return report
            }
            round = current
        }
        let activeClients = configuration.clients.filter { client in
            client.enabled && client.accounts.contains(where: plan.includes)
                && GameDay.contains(round.startedAt, for: client.kind, at: runDate)
        }
        guard !activeClients.isEmpty else {
            report.fatalError = "上次运行已结束，请返回方案查看"
            emit(.failed, report.fatalError!, 0, .error)
            return report
        }
        currentRoundID = round.id
        state.prepareWeeklyAnnihilation(plan: plan, clients: activeClients, weekly: weeklyAnnihilation, at: runDate)
        func mayRunFight(_ key: String) -> Bool {
            if retryStep?.key == key || authorized.contains(key) || safeToResume.contains(key) { return true }
            guard let phases = state.fightProgress?[key], phases.annihilation?.status == .unconfirmed else { return false }
            return phases.canRunRegularWhileAnnihilationHeld(configuration: plan.fight)
        }
        if let retryStep {
            guard !state.isResolved(retryStep.key) else {
                report.fatalError = "本项在本轮已处理"
                emit(.failed, report.fatalError!, 0, .error)
                return report
            }

        }
        let totalSteps = max(1, activeClients.reduce(0) { partial, client in
            partial + client.accounts.filter(plan.includes).count * plan.enabledTasks.count
        })
        report.totalSteps = totalSteps
        var visitedSteps = 0

        emit(.preparing, "正在准备「\(plan.displayName)」第 \(round.number) 轮", 0, .info)
        let pendingClients = activeClients.filter { client in
            client.accounts.filter(plan.includes).contains { account in
                plan.enabledTasks.contains { task in
                    let key = checkpointKey(plan: plan, client: client, account: account, task: task)
                    return !state.isResolved(key) && (mayRunFight(key) || !state.needsFightConfirmation(key))
                }
            }
        }
        // An entirely blocked run must not replace the previous round or refresh MAA resources.
        if !Task.isCancelled, !pendingClients.isEmpty, pendingClients.allSatisfy(\.usesSystemScreenCapture),
           !hasScreenCaptureAccess() {
            let reason = "未获得录屏权限，未启动游戏。\(ScreenCaptureAccess.guidance)"
            report.blocker = .screenCapturePermission
            report.fatalError = reason
            report.unexecutedSteps = totalSteps - activeClients.reduce(0) { count, client in
                count + completedStepCount(plan: plan, client: client, state: state)
            }
            emit(.failed, reason, 0, .error, startBlocker: .screenCapturePermission)
            return report
        }
        do {
            for client in pendingClients {
                try await requireAvailable(client, configuredClients: configuration.clients)
            }
            guard !Task.isCancelled else { throw RuntimeError.cancelled }
            if !pendingClients.isEmpty {
                try MAAConfigurationWriter(directories: directories).prepare(configuration, fightStageMemory: fightStageMemory)
            }
            try historyStore.preserveInterruptedFights(from: persistedState, beforeReplacingWith: state, sensitiveValues: currentSensitiveValues)
            try stateStore.save(state)
        } catch {
            report.unexecutedSteps = totalSteps
            if isCancellation(error) {
                report.cancelled = true
                emit(.cancelled, "流程已取消，未启动游戏", 1, .warning, runSummary: report.runSummary)
            } else {
                report.fatalError = error.localizedDescription
                report.blocker = WorkflowStartBlocker(error: error)
                emit(.failed, "运行前检查未通过，未接管或关闭游戏：\(error.localizedDescription)", 0, .error,
                     startBlocker: report.blocker)
            }
            return report
        }
        if !pendingClients.isEmpty, plan.policy.hotUpdateBeforeRun {
            emit(.updating, "正在更新识别数据", 0, .info)
            let update = await performStagedMAAUpdate(
                cliPath: configuration.cliPath,
                component: .resources,
                operation: "更新识别数据",
                deadline: UpdateDeadline(timeout: MAAUpdateContext.beforeRun.timeout(for: .resources))
            )
            switch update {
            case .cancelled:
                report.cancelled = true
            case .success:
                emit(.updating, "识别数据已同步并通过校验", 0, .success)
            case let .incompatible(issue):
                emit(
                    .updating,
                    "新资源与当前 MaaCore 不兼容，未启用",
                    0,
                    .warning,
                    details: issue.guidance + "\n" + issue.details
                )
            case let .failed(details):
                emit(
                    .updating,
                    "识别数据更新失败，将校验并使用本地数据",
                    0,
                    .warning,
                    details: details
                )
            }
        }

        if Task.isCancelled || report.cancelled {
            report.cancelled = true
            report.unexecutedSteps = totalSteps
            emit(.cancelled, "流程已取消，未启动游戏", 1, .warning, runSummary: report.runSummary)
            return report
        }
        let locations = pendingClients.isEmpty ? nil : await maaDirectories(cliPath: configuration.cliPath)
        let compatibilityIssue = await maaResourceCompatibilityIssue(paths: locations?.installation)
        if Task.isCancelled {
            report.cancelled = true
            report.unexecutedSteps = totalSteps
            emit(.cancelled, "流程已取消，未启动游戏", 1, .warning, runSummary: report.runSummary)
            return report
        }
        if let issue = compatibilityIssue {
            report.fatalError = issue.guidance
            report.unexecutedSteps = totalSteps
            emit(.failed, issue.guidance, 0, .error, details: issue.details)
            return report
        }

        func canContinueGameDay(_ client: ClientConfiguration) -> Bool {
            if GameDay.contains(runDate, for: client.kind, at: now()) { return true }
            emit(.attention, "\(clientText(client))已到下一个游戏日，本轮剩余任务未执行",
                 Double(visitedSteps) / Double(totalSteps), .warning, client: client)
            return false
        }

        let targets = activeClients.flatMap { client in
            client.accounts.filter(plan.includes).map { (client, $0) }
        }
        report.accounts = targets.enumerated().map { index, target in
            RunDigest.Account(number: accountNumbers[target.1.id] ?? index + 1,
                              client: target.0.kind, total: plan.enabledTasks.count)
        }
        var itemNames: [String: String]?
        signal?(.started(runID: runID, at: runDate, accountCount: targets.count))
        var accountOffset = 0
        clientLoop: for client in activeClients {
            if Task.isCancelled {
                report.cancelled = true
                break
            }
            let activeAccounts = client.accounts.filter(plan.includes)
            defer { accountOffset += activeAccounts.count }
            guard canContinueGameDay(client) else { continue }
            let clientStepCount = activeAccounts.count * plan.enabledTasks.count
            if clientStepCount == 0 {
                emit(.runningTask, "\(clientText(client))没有待执行任务，未启动", Double(visitedSteps) / Double(totalSteps), .info, client: client)
                continue
            }
            let completedClientSteps = completedStepCount(plan: plan, client: client, state: state)
            if completedClientSteps == clientStepCount {
                report.skippedSteps += clientStepCount
                visitedSteps += clientStepCount
                emit(
                    .runningTask,
                    "\(clientText(client))的本轮任务已全部处理，未启动",
                    Double(visitedSteps) / Double(totalSteps),
                    .info,
                    client: client
                )
                continue
            }
            if activeAccounts.allSatisfy({ account in
                plan.enabledTasks.allSatisfy { task in
                    let key = checkpointKey(plan: plan, client: client, account: account, task: task)
                    return state.isResolved(key) || (state.needsFightConfirmation(key) && !mayRunFight(key))
                }
            }) {
                visitedSteps += clientStepCount
                emit(.runningTask, "\(clientText(client))剩余作战可能已经结算，本次未再次派发",
                     Double(visitedSteps) / Double(totalSteps), .warning, client: client)
                continue
            }
            func recordIntervention(_ error: Error, at index: Int? = nil, excludingSteps: Int = 0) -> InterventionScope {
                let account = index.map { activeAccounts[$0] }
                let intervention = manualIntervention(for: error, client: client, account: account)
                let start = index ?? 0
                let affected = intervention.scope == .client ? activeAccounts[start...] : activeAccounts[start...start]
                for i in affected.indices {
                    report.accounts[accountOffset + i].attention = intervention.attention
                }
                let impact = interventionImpact(accounts: affected, excludingSteps: excludingSteps,
                                                plan: plan, client: client, state: state)
                appendIntervention(intervention, impact: impact, visitedSteps: &visitedSteps, totalSteps: totalSteps,
                                   report: &report, client: client, account: account)
                return intervention.scope
            }

            do {
                try await launch(client, configuredClients: configuration.clients)
            } catch {
                if isCancellation(error) {
                    report.cancelled = true
                    do {
                        if ownedClients[client.id] != nil {
                            try await close(client, configuration: configuration)
                        }
                    } catch {
                        report.fatalError = error.localizedDescription
                        emit(.failed, error.localizedDescription, Double(visitedSteps) / Double(totalSteps), .error, client: client)
                    }
                    break clientLoop
                }
                if isSafetyCritical(error) {
                    report.fatalError = error.localizedDescription
                    emit(.failed, error.localizedDescription, Double(visitedSteps) / Double(totalSteps), .error, client: client)
                    break
                }
                report.skippedSteps += completedClientSteps
                visitedSteps += completedClientSteps
                _ = recordIntervention(error)
                do {
                    if ownedClients[client.id] != nil {
                        try await close(client, configuration: configuration)
                    }
                } catch {
                    report.fatalError = error.localizedDescription
                    emit(.failed, error.localizedDescription, Double(visitedSteps) / Double(totalSteps), .error, client: client)
                    break
                }
                continue clientLoop
            }

            var stopAfterClosingClient = false
            accountLoop: for (accountIndex, account) in activeAccounts.enumerated() {
                let ordinal = accountOffset + accountIndex
                if Task.isCancelled {
                    report.cancelled = true
                    stopAfterClosingClient = true
                    break accountLoop
                }
                guard canContinueGameDay(client) else { break accountLoop }
                let enabledTasks = plan.enabledTasks
                if enabledTasks.allSatisfy({
                    state.isResolved(checkpointKey(plan: plan, client: client, account: account, task: $0))
                }) {
                    report.skippedSteps += enabledTasks.count
                    visitedSteps += enabledTasks.count
                    emit(
                        .runningTask,
                        "\(accountText(account))的本轮任务已全部处理，无需再次准备",
                        Double(visitedSteps) / Double(totalSteps),
                        .info,
                        client: client,
                        account: account
                    )
                    continue
                }
                do {
                    try await switchAccount(
                        account,
                        client: client,
                        configuration: configuration,
                        policy: plan.policy
                    )
                } catch {
                    if isCancellation(error) {
                        report.cancelled = true
                        stopAfterClosingClient = true
                        break accountLoop
                    }
                    if isSafetyCritical(error) {
                        report.fatalError = error.localizedDescription
                        emit(.failed, error.localizedDescription, Double(visitedSteps) / Double(totalSteps), .error, client: client)
                        break clientLoop
                    }
                    if recordIntervention(error, at: accountIndex) == .client { break accountLoop }
                    continue
                }

                taskLoop: for task in enabledTasks {
                    if Task.isCancelled {
                        report.cancelled = true
                        stopAfterClosingClient = true
                        break accountLoop
                    }
                    guard canContinueGameDay(client) else { break accountLoop }
                    let key = checkpointKey(plan: plan, client: client, account: account, task: task)
                    if state.isResolved(key) {
                        report.skippedSteps += 1
                        visitedSteps += 1
                        emit(
                            .runningTask,
                            "\(accountText(account))：\(task.title)本轮已处理，已跳过",
                            Double(visitedSteps) / Double(totalSteps),
                            .info,
                            client: client,
                            account: account,
                            task: task
                        )
                        continue
                    }

                    if state.needsFightConfirmation(key), !mayRunFight(key) {
                        visitedSteps += 1
                        var previousFight = state.fightResults?[key]
                        previousFight?.totalDrops = nil
                        emit(.runningTask, "\(accountText(account))：上次作战的结果未记录完整，本次跳过，继续其他任务",
                             Double(visitedSteps) / Double(totalSteps), .warning, client: client, account: account,
                             task: task, fightResult: previousFight, carriedForwardFight: true)
                        continue
                    }
                    let outcome: TaskRunOutcome
                    do {
                        if task == .fight {
                            outcome = try await runFight(plan: plan, account: account, client: client,
                                                        configuration: configuration, runDate: runDate, installation: locations?.installation,
                                                        cache: locations?.cache, state: &state,
                                                        memory: &fightStageMemory, weekly: &weeklyAnnihilation,
                                                        isSupplement: isResume || retryStep != nil,
                                                        includingUncertain: authorized.contains(key) || retryStep?.key == key)
                        } else {
                            outcome = try await runTask(
                                task, plan: plan, account: account, client: client, configuration: configuration,
                                runDate: runDate
                            )
                        }
                    } catch is GameDayEnded {
                        _ = canContinueGameDay(client)
                        break accountLoop
                    } catch {
                        if isCancellation(error) {
                            report.cancelled = true
                            stopAfterClosingClient = true
                            break accountLoop
                        }
                        if isSafetyCritical(error) {
                            report.fatalError = error.localizedDescription
                            emit(.failed, error.localizedDescription, Double(visitedSteps) / Double(totalSteps), .error, client: client)
                            break clientLoop
                        }
                        if error is FightPersistenceError {
                            report.fatalError = error.localizedDescription
                            stopAfterClosingClient = true
                            break accountLoop
                        }
                        if state.fightResults?[key]?.status != .unconfirmed {
                            report.failedSteps += 1
                            report.accounts[ordinal].failures.append(task)
                        }
                        visitedSteps += 1
                        emit(
                            .runningTask,
                            "\(accountText(account))：\(task.title)失败",
                            Double(visitedSteps) / Double(totalSteps),
                            .error,
                            client: client,
                            account: account,
                            task: task
                        )
                        if recordIntervention(error, at: accountIndex, excludingSteps: 1) == .client { break accountLoop }
                        break taskLoop
                    }
                    report.notices.append(contentsOf: outcome.notices)
                    if !outcome.notices.isEmpty {
                        signal?(.recruitment(account: report.accounts[ordinal].number, highestRarity: outcome.notices.compactMap(\.recruitRarity).max(),
                                            count: outcome.notices.count))
                        let delivered = if let noticeSink {
                            await noticeSink(outcome.notices, plan.id).wasDelivered
                        } else {
                            false
                        }
                        if !delivered {
                            report.pendingNotificationNotices.append(contentsOf: outcome.notices)
                        }
                    }
                    visitedSteps += 1
                    if task == .fight {
                        report.accounts[ordinal].battles = outcome.currentBattles.map {
                            RunDigest.Battle($0, sensitiveValues: currentSensitiveValues)
                        }
                        if !outcome.drops.isEmpty, let resource = locations?.installation?.resource {
                            if itemNames == nil {
                                itemNames = await Task.detached(priority: .utility) { FightDrops.itemNames(in: resource) }.value
                            }
                            report.accounts[ordinal].drops = outcome.drops.highlights(in: itemNames ?? [:], sensitiveValues: currentSensitiveValues)
                        }
                    }
                    if let result = outcome.fightResult {
                        if outcome.expiredBeforeDispatch, result.status == .unconfirmed {
                            var previous = result
                            previous.totalDrops = nil
                            emit(.runningTask, "\(accountText(account))：本次没有重打，上次作战仍待确认",
                                 Double(visitedSteps) / Double(totalSteps), .warning, client: client, account: account,
                                 task: task, fightResult: previous, carriedForwardFight: true)
                            continue taskLoop
                        }
                        state.recordFightCheckpoint(result, for: key, at: now())
                        do { try stateStore.save(state) }
                        catch {
                            report.fatalError = "作战记录保存失败，流程已停止：\(error.localizedDescription)"
                            stopAfterClosingClient = true
                            break accountLoop
                        }
                        let details = [result.dropsSummary, result.isResolved ? nil : outcome.failureDetails]
                            .compactMap { $0 }.joined(separator: "\n")
                        emit(.runningTask, "\(accountText(account))：理智作战\(outcome.fightDescription ?? result.description)",
                             Double(visitedSteps) / Double(totalSteps), result.status == .manuallyHandled ? .info : result.reason == .navigationUnavailable ? .warning : result.isResolved ? .success : result.status == .failed ? .error : .warning,
                             client: client, account: account, task: task,
                             details: details.isEmpty ? nil : details,
                             fightResult: result, executedFightPhases: outcome.executedFightPhases)
                        if result.status == .unconfirmed {
                            if outcome.heldEarlierBatch { continue taskLoop }
                            break accountLoop
                        }
                    }
                    if outcome.succeeded {
                        if outcome.fightResult == nil || (outcome.fightResult?.status == .completed && state.isResolved(key)) {
                            report.succeededSteps += 1
                        }
                        if outcome.fightResult == nil { state.completedSteps.insert(key) }
                        state.updatedAt = now()
                        do { try stateStore.save(state) }
                        catch {
                            report.fatalError = "完成记录保存失败，流程已停止：\(error.localizedDescription)"
                            stopAfterClosingClient = true
                            break accountLoop
                        }
                        if outcome.fightResult == nil {
                            report.accounts[ordinal].completed.append(task)
                            emit(
                                .runningTask,
                                "\(accountText(account))：\(task.title)\(outcome.recoveredAfterRetry ? "重试后" : "")已完成",
                                Double(visitedSteps) / Double(totalSteps),
                                .success,
                                client: client,
                                account: account,
                                task: task
                            )
                        }
                    } else {
                        report.failedSteps += 1
                        report.accounts[ordinal].failures.append(task)
                        if outcome.fightResult == nil {
                            emit(
                                .runningTask,
                                "\(accountText(account))：\(task.title)失败",
                                Double(visitedSteps) / Double(totalSteps),
                                .error,
                                client: client,
                                account: account,
                                task: task,
                                details: outcome.failureDetails,
                                executedFightPhases: task == .fight ? outcome.executedFightPhases : nil
                            )
                        }
                        if plan.policy.continueAfterStepFailure {
                            do {
                                try await switchAccount(
                                    account,
                                    client: client,
                                    configuration: configuration,
                                    policy: plan.policy
                                )
                            } catch {
                                if isCancellation(error) {
                                    report.cancelled = true
                                    stopAfterClosingClient = true
                                    break accountLoop
                                }
                                if isSafetyCritical(error) {
                                    report.fatalError = error.localizedDescription
                                    emit(.failed, error.localizedDescription, Double(visitedSteps) / Double(totalSteps), .error, client: client)
                                    break clientLoop
                                }
                                if recordIntervention(error, at: accountIndex, excludingSteps: 1) == .client { break accountLoop }
                                break taskLoop
                            }
                        } else {
                            report.fatalError = "\(accountText(account))的\(task.title)失败，已按设置停止后续步骤"
                            stopAfterClosingClient = true
                            break accountLoop
                        }
                    }
                }
            }

            do {
                try await close(client, configuration: configuration)
            } catch {
                report.fatalError = error.localizedDescription
                emit(.failed, error.localizedDescription, Double(visitedSteps) / Double(totalSteps), .error, client: client)
                break
            }
            if stopAfterClosingClient || report.cancelled { break }
        }

        if Task.isCancelled { report.cancelled = true }
        let sanity = report.accounts.contains { !$0.battles.isEmpty } ? try? accountSanityStore.load() : nil
        var completedSteps = 0
        for (index, (client, account)) in targets.enumerated() {
            if !report.accounts[index].battles.isEmpty, let reading = sanity?.reading(client: client, account: account),
               reading.isReliable, reading.observedAt >= runDate {
                report.accounts[index].sanity = reading
            }
            for task in plan.enabledTasks {
                let key = checkpointKey(plan: plan, client: client, account: account, task: task)
                if state.isResolved(key) {
                    completedSteps += 1
                    report.accounts[index].resolved += 1
                }
                guard task == .fight else { continue }
                let result = state.fightResults?[key]
                if state.needsFightConfirmation(key) {
                    report.unconfirmedSteps += 1
                    report.accounts[index].unconfirmed = true
                }
                if result?.status == .unnecessary { report.unnecessarySteps += 1 }
                if result?.status == .manuallyHandled { report.manuallyHandledSteps += 1 }
                if weeklyAnnihilation.status(for: plan.fight.weeklyAnnihilation, client: client, accountID: account.id, at: now()) == .pending {
                    report.pendingWeeklyAnnihilation += 1
                }
            }
            if report.accounts[index].resolved == report.accounts[index].total {
                report.accounts[index].attention = nil
            }
        }
        report.unexecutedSteps = max(0, totalSteps - completedSteps - report.failedSteps - report.unconfirmedSteps)
        if let fatalError = report.fatalError {
            emit(.failed, "流程中止：\(fatalError)", Double(visitedSteps) / Double(totalSteps), .error)
        } else if report.cancelled {
            emit(.cancelled, "流程已安全停止，当前客户端已关闭且连接已释放", Double(visitedSteps) / Double(totalSteps), .warning)
        } else if let summary = report.runSummary, summary.isPartial {
            let suffix = report.attentionMessages.isEmpty ? "" : "；\(attentionSummary(report.attentionMessages))"
            let noticeSuffix = report.notices.isEmpty ? "" : "，另有 \(report.notices.count) 项结果需要确认"
            emit(
                .completed,
                "流程部分完成：\(summary.completionDescription)\(noticeSuffix)\(suffix)",
                1,
                .warning,
                runSummary: summary
            )
        } else if !report.attentionMessages.isEmpty {
            emit(.completed, attentionSummary(report.attentionMessages), 1, .warning, runSummary: report.runSummary)
        } else if report.failedSteps > 0 {
            let suffix = report.notices.isEmpty ? "" : "，另有 \(report.notices.count) 项结果需要确认"
            emit(.completed, "流程完成，\(report.failedSteps) 个步骤失败\(suffix)", 1, .warning, runSummary: report.runSummary)
        } else if !report.notices.isEmpty {
            emit(.completed, noticeSummary(plan: plan, notices: report.notices), 1, .warning, runSummary: report.runSummary)
        } else {
            emit(.completed, report.runSummary?.successMessage(planName: plan.displayName) ?? "本轮运行已结束",
                 1, .success, runSummary: report.runSummary)
        }
        return report
    }

    public func hotUpdate(cliPath: String) async -> Bool {
        guard currentRunID == nil else { return false }
        beginActivity()
        defer { endActivity() }
        var lock: ProcessLock?
        var lease: CaffeinateLease?
        do {
            try directories.prepare()
            lock = try ProcessLock(url: directories.lock)
            lease = CaffeinateLease()
        } catch {
            emit(.failed, "暂时无法更新识别数据：\(error.localizedDescription)", 1, .error)
            return false
        }
        defer { withExtendedLifetime((lock, lease)) {} }
        emit(.updating, "正在更新识别数据", 0, .info)
        let outcome = await performStagedMAAUpdate(
            cliPath: cliPath,
            component: .resources,
            operation: "更新识别数据"
        )
        switch outcome {
        case .cancelled:
            emit(.cancelled, "识别数据更新已取消，当前安装未更改", 1, .info)
            return false
        case let .incompatible(issue):
            emit(
                .failed,
                "新资源与当前 MaaCore 不兼容，未启用",
                1,
                .error,
                details: issue.guidance + "\n" + issue.details
            )
            return false
        case let .failed(details):
            emit(.failed, "识别数据更新未完成", 1, .error, details: details)
            return false
        case let .success(_, recoveredAfterRetry):
            emit(
                .completed,
                recoveredAfterRetry ? "识别数据重试后已同步并通过校验" : "识别数据已同步并通过校验",
                1,
                .success
            )
            return true
        }
    }

    public func updateCore(
        cliPath: String,
        channel: MAAUpdateChannel = .stable,
        context: MAAUpdateContext = .manual
    ) async -> Bool {
        guard currentRunID == nil else { return false }
        beginActivity()
        defer { endActivity() }
        var lock: ProcessLock?
        var lease: CaffeinateLease?
        do {
            try directories.prepare()
            lock = try ProcessLock(url: directories.lock)
            lease = CaffeinateLease()
        } catch {
            emit(.failed, "暂时无法更新 MAA：\(error.localizedDescription)", 1, .error)
            return false
        }
        defer { withExtendedLifetime((lock, lease)) {} }
        let component = MAAComponentUpdate.core(channel)
        let deadline = UpdateDeadline(timeout: context.timeout(for: component))
        let operation = "更新 \(component.title)"
        emit(.updating, "正在\(operation)", 0, .info)
        var preflightRecoveredAfterRetry = false
        if channel == .stable {
            switch await stableCoreUpdatePreflight(cliPath: cliPath) {
            case let .proceed(recoveredAfterRetry):
                preflightRecoveredAfterRetry = recoveredAfterRetry
            case let .deferred(current, stable, recoveredAfterRetry):
                emit(
                    .completed,
                    "\(recoveredAfterRetry ? "重试后确认：" : "")稳定版 v\(stable) 尚未追上当前预发布版 v\(current)，已保留当前 MAA",
                    1,
                    .success
                )
                return true
            case let .failed(details):
                emit(.failed, "无法检查 MAA 稳定版", 1, .error, details: details)
                return false
            case .cancelled:
                emit(.cancelled, "MAA 更新已取消，当前安装未更改", 1, .info)
                return false
            }
        }
        let outcome = await performStagedMAAUpdate(
            cliPath: cliPath,
            component: component,
            operation: operation,
            deadline: deadline
        )
        let recovery = maaDownloadRecoveryMessage.map { "；" + $0 } ?? ""
        switch outcome {
        case .cancelled:
            emit(.cancelled, "MAA 更新已取消，当前安装未更改" + recovery, 1, .info, details: maaDownloadRecoveryMessage)
            return false
        case let .incompatible(issue):
            emit(
                .failed,
                (channel == .stable
                    ? "稳定通道候选组件未通过资源验证，未启用"
                    : "Beta 候选组件未通过资源验证，未启用") + recovery,
                1,
                .error,
                details: [issue.guidance, issue.details, maaDownloadRecoveryMessage].compactMap { $0 }.joined(separator: "\n")
            )
            return false
        case let .failed(details):
            emit(.failed, "MAA 更新失败" + recovery, 1, .error,
                 details: [details, maaDownloadRecoveryMessage].compactMap { $0 }.joined(separator: "\n"))
            return false
        case let .success(changed, recoveredAfterRetry):
            emit(
                .completed,
                updateCoreSuccessMessage(
                    channel: channel,
                    changed: changed,
                    recoveredAfterRetry: recoveredAfterRetry || preflightRecoveredAfterRetry
                ),
                1,
                .success
            )
            return true
        }
    }

    private func stableCoreUpdatePreflight(cliPath: String) async -> StableCoreUpdatePreflight {
        let versionResult = await runCommand(
            executable: cliPath,
            arguments: ["version", "maa-core", "--batch"],
            timeout: 20
        )
        guard !versionResult.cancelled, !Task.isCancelled else { return .cancelled }
        guard versionResult.exitCode == 0, !versionResult.timedOut else {
            return .failed("无法读取当前 MaaCore 版本：\(shortOutput(versionResult))")
        }
        guard let current = MAACoreVersionParser.parseCLIOutput(versionResult.combinedOutput) else {
            return .failed("maa-cli 返回了无法识别的 MaaCore 版本：\(shortOutput(versionResult))")
        }
        guard current.isPrerelease else { return .proceed(recoveredAfterRetry: false) }

        let manifestURL: URL
        do {
            manifestURL = try await coreManifestURL(cliPath: cliPath, channel: .stable)
        } catch {
            if Task.isCancelled { return .cancelled }
            return .failed("无法确定稳定版清单地址：\(error.localizedDescription)")
        }
        do {
            let (stable, recoveredAfterRetry) = try await coreReleaseVersion(at: manifestURL)
            if stable <= current {
                return .deferred(
                    current: current,
                    stable: stable,
                    recoveredAfterRetry: recoveredAfterRetry
                )
            }
            return .proceed(recoveredAfterRetry: recoveredAfterRetry)
        } catch is CancellationError {
            return .cancelled
        } catch {
            if Task.isCancelled { return .cancelled }
            return .failed("无法读取稳定版清单：\(error.localizedDescription)")
        }
    }

    private func coreReleaseVersion(at url: URL) async throws -> (MAASemanticVersion, Bool) {
        let deadline = UpdateDeadline(timeout: UpdatePolicy.checkTimeout)
        let fetcher = coreReleaseManifestFetcher
        do {
            return (try await deadline.perform(operation: "检查 MAA 稳定版") {
                try await fetcher.version(at: url)
            }, false)
        } catch {
            guard MAAMaintenanceFailureClassifier.isTransientNetworkFailure(error),
                  !Task.isCancelled
            else { throw error }
            emit(
                .updating,
                "检查稳定版时遇到临时网络问题，正在自动重试（1/1）",
                0,
                .info,
                details: error.localizedDescription
            )
            try await Task.sleep(for: min(maintenanceRetryDelay, .seconds(deadline.remaining)))
            guard !Task.isCancelled else { throw CancellationError() }
            return (try await deadline.perform(operation: "检查 MAA 稳定版") {
                try await fetcher.version(at: url)
            }, true)
        }
    }

    private func coreManifestURL(
        cliPath: String,
        channel: MAAUpdateChannel,
        timeout: TimeInterval = 20
    ) async throws -> URL {
        let configURL = MAACoreReleaseManifestEndpoint.configurationURL(in: directories.maaConfig)
        var configurationData: Data?
        if let configURL {
            let result = await runCommand(
                executable: cliPath,
                arguments: ["convert", configURL.path, "--format", "json", "--batch"],
                timeout: timeout
            )
            guard !result.cancelled, !Task.isCancelled else { throw RuntimeError.cancelled }
            guard result.exitCode == 0, !result.timedOut else {
                throw RuntimeError.taskFailed(shortOutput(result))
            }
            configurationData = Data(result.standardOutput.utf8)
        }
        return try MAACoreReleaseManifestEndpoint.url(
            channel: channel,
            configurationData: configurationData
        )
    }

    private func performStagedMAAUpdate(
        cliPath: String,
        component: MAAComponentUpdate,
        operation: String,
        deadline: UpdateDeadline? = nil
    ) async -> StagedMAAUpdateResult {
        let deadline = deadline ?? UpdateDeadline(timeout: MAAUpdateContext.manual.timeout(for: component))
        let timeoutMessage = "\(operation)超过 \(UpdatePolicy.durationDescription(deadline.timeout))上限（含重试）；当前安装未更改，可重新运行维护"
        guard !Task.isCancelled else { return .cancelled }
        emit(.updating, "正在准备\(component.title)更新", 0, .info)
        guard let paths = await maaDirectories(cliPath: cliPath, deadline: deadline).installation else {
            if Task.isCancelled { return .cancelled }
            if deadline.remaining == 0 { return .failed(timeoutMessage) }
            return .failed("无法定位 MaaCore、基础资源或热更新目录；当前安装没有更改")
        }
        guard !Task.isCancelled else { return .cancelled }
        let installationLock: ProcessLock
        do {
            installationLock = try ProcessLock(
                url: paths.data.appending(path: ".automaa-update.lock")
            )
        } catch {
            return .failed("另一个 AutoMAA 实例正在维护同一套 MAA 组件；当前安装没有更改")
        }
        defer { withExtendedLifetime(installationLock) {} }

        var prepared: (cache: MAADownloadCache, identity: MAACoreDownloadIdentity?)?
        if case let .core(channel) = component {
            do {
                let url = try await coreManifestURL(cliPath: cliPath, channel: channel,
                                                    timeout: min(UpdatePolicy.checkTimeout, deadline.remaining))
                let fetcher = coreReleaseManifestFetcher
                prepared = try await deadline.perform(operation: "准备 MAA 下载缓存") {
                    let cache = try MAADownloadCache(paths: paths, manifestURL: url, channel: channel)
                    do {
                        return (cache, try await cache.prepare(fetcher: fetcher))
                    } catch {
                        // Keep the previous attempt and its original integrity record.
                        try? FileManager.default.removeItem(at: cache.directory)
                        throw error
                    }
                }
                if let message = prepared?.cache.retainedMessage() { emit(.updating, message, 0, .info) }
            } catch {
                if Task.isCancelled { return .cancelled }
                return .failed("无法准备 MAA 下载缓存；当前安装未更改：\(error.localizedDescription)")
            }
        }

        let result = await validateAndActivateMAACandidate(cliPath: cliPath, component: component, operation: operation,
            paths: paths, deadline: deadline, timeoutMessage: timeoutMessage,
            downloadCache: prepared?.cache, reusedDownload: prepared?.identity)
        if let cache = prepared?.cache {
            do {
                try await cache.finish()
                maaDownloadRecoveryMessage = cache.retainedMessage() ?? "未保留可复用的引擎包，下次更新将重新下载"
            } catch {
                maaDownloadRecoveryMessage = "无法整理下载缓存，下次更新将重新检查：\(error.localizedDescription)"
            }
        }
        return result
    }

    private func validateAndActivateMAACandidate(
        cliPath: String, component: MAAComponentUpdate, operation: String, paths: MAAInstallationPaths,
        deadline: UpdateDeadline, timeoutMessage: String, downloadCache: MAADownloadCache?, reusedDownload: MAACoreDownloadIdentity?
    ) async -> StagedMAAUpdateResult {
        let staging: MAAUpdateStaging
        let installedCoreChecksum: String?
        do {
            let cacheDirectory = downloadCache?.directory
            let preparation = Task.detached(priority: .utility) {
                let staging = try self.prepareMAAUpdateStaging(paths: paths, includesCore: component.includesCore,
                                                              downloadCache: cacheDirectory)
                let checksum = component.includesCore
                    ? try? SoftwareUpdateVerifier.sha256(of: paths.library.appending(path: "libMaaCore.dylib"))
                    : nil
                return (staging, checksum)
            }
            (staging, installedCoreChecksum) = try await withTaskCancellationHandler(
                operation: { try await preparation.value },
                onCancel: { preparation.cancel() }
            )
        } catch {
            if Task.isCancelled { return .cancelled }
            return .failed("无法准备隔离更新目录；当前安装没有更改：\(error.localizedDescription)")
        }
        defer { staging.remove() }

        guard !Task.isCancelled else { return .cancelled }
        guard deadline.remaining > 0 else { return .failed(timeoutMessage) }
        let before = await installedVersions(
            cliPath: cliPath, resource: paths.resource, recognition: paths.hotUpdate,
            deadline: deadline
        )
        var information = MAAUpdateInformation(title: component.title, before: before)
        information.manifestURL = downloadCache.flatMap { ReleaseNotes.safeSourceURL($0.manifestURL) }
        guard !Task.isCancelled else { return .cancelled }
        guard deadline.remaining > 0 else { return .failed(timeoutMessage) }
        emit(.updating, component.includesCore ? "正在获取 MAA 下载信息与同步识别数据…" : "正在同步识别数据…", 0, .info, updateInformation: information)
        let outcome = await runMaintenanceCommand(
            executable: cliPath,
            arguments: component.arguments,
            deadline: deadline,
            operation: operation,
            environment: [
                "MAA_DATA_DIR": staging.data.path,
                "MAA_CACHE_DIR": staging.cache.path,
                "MAA_STATE_DIR": staging.state.path,
            ],
            progressReader: {
                if case let .core(channel) = component {
                    return MAAUpdateProgressReader(cache: staging.cache, channel: channel)
                }
                return nil
            }()
        )
        let result = outcome.result
        guard !result.cancelled, !Task.isCancelled else { return .cancelled }
        if result.timedOut || deadline.remaining == 0 {
            return .failed(timeoutMessage + "\n" + shortOutput(result))
        }
        guard result.exitCode == 0, !result.timedOut, !result.downloadStalled else {
            if !MAAMaintenanceFailureClassifier.isTransientNetworkFailure(result),
               !result.combinedOutput.localizedCaseInsensitiveContains("failed to update resource repository"),
               downloadCache?.cachedDownload()?.file.pathExtension == "zip" {
                try? downloadCache?.discard()
            }
            return .failed(shortOutput(result) + "；当前安装未更改")
        }
        if let reusedDownload, let downloadCache,
           MAACoreReleaseManifest.read(at: downloadCache.manifestFile)?.downloadIdentity != reusedDownload {
            try? downloadCache.discard()
            return .failed("下载期间 MAA 包信息发生变化，已丢弃缓存；请重新更新，当前安装未更改")
        }
        if result.combinedOutput.localizedCaseInsensitiveContains("failed to update resource repository") {
            return .failed("识别数据下载失败，请检查网络后重试；当前安装未更改\n" + shortOutput(result))
        }
        guard FileManager.default.fileExists(
            atPath: staging.hotUpdate.appending(path: "resource", directoryHint: .isDirectory).path
        ) else {
            return .failed("maa-cli 未生成可验证的热更新资源；当前安装没有更改")
        }

        emit(.updating, "正在校验 MAA 引擎与识别数据的兼容性", 0, .info)
        let library = component.includesCore ? staging.library : paths.library
        let resource = component.includesCore ? staging.resource : paths.resource
        let issue = await maaResourceCompatibilityIssue(
            libraryDirectory: library,
            resourceDirectory: resource,
            hotUpdateDirectory: staging.hotUpdate,
            cacheDirectory: staging.cache,
            candidateWasNotActivated: true,
            deadline: deadline
        )
        guard !Task.isCancelled else { return .cancelled }
        guard deadline.remaining > 0 else { return .failed(timeoutMessage) }
        if let issue {
            if issue.timedOut { return .failed(issue.guidance + "\n" + issue.details) }
            try? downloadCache?.discard()
            return .incompatible(issue)
        }
        let componentChanged = component.includesCore && installedCoreChecksum != (try? SoftwareUpdateVerifier.sha256(
            of: staging.library.appending(path: "libMaaCore.dylib")
        ))
        let candidate: MAAInstalledVersions
        if component.includesCore {
            candidate = await installedVersions(
                cliPath: cliPath, resource: staging.resource, recognition: staging.hotUpdate,
                deadline: deadline, environment: ["MAA_DATA_DIR": staging.data.path]
            )
        } else {
            candidate = .init(core: before.core, baseResources: before.baseResources,
                              recognitionData: MAAResourceVersion.read(at: staging.hotUpdate, repository: true))
        }

        guard !Task.isCancelled else { return .cancelled }
        guard deadline.remaining > 0 else { return .failed(timeoutMessage) }
        emit(.updating, "正在启用已验证的\(component.title)", 0, .info)
        // Activation is synchronous; preserve its result even if cancellation arrives while it commits.
        do {
            try FileReplacementTransaction.commit(
                replacements(
                    for: component,
                    paths: paths,
                    staging: staging
                )
            )
        } catch {
            return .failed("无法启用已验证的候选组件；当前安装已尝试恢复：\(error.localizedDescription)")
        }
        information.after = candidate
        emit(.updating, "已启用通过校验的\(component.title)", 0, .info, updateInformation: information)
        return .success(
            changed: componentChanged,
            recoveredAfterRetry: outcome.recoveredAfterRetry
        )
    }

    private func installedVersions(
        cliPath: String, resource: URL, recognition: URL,
        deadline: UpdateDeadline, environment: [String: String] = [:]
    ) async -> MAAInstalledVersions {
        var version: String?
        if !Task.isCancelled, deadline.remaining > 0 {
            let result = await runCommand(executable: cliPath, arguments: ["version", "maa-core", "--batch"],
                                          timeout: min(3, deadline.remaining), environment: environment)
            if result.exitCode == 0, !result.timedOut, !result.cancelled {
                version = MAACoreVersionParser.parseCLIOutput(result.combinedOutput)?.description
            }
        }
        return .init(core: version, baseResources: MAAResourceVersion.read(at: resource, repository: false),
                     recognitionData: MAAResourceVersion.read(at: recognition, repository: true))
    }

    private func maaDirectories(cliPath: String, deadline: UpdateDeadline? = nil) async
        -> (installation: MAAInstallationPaths?, cache: URL?) {
        async let data = maaDirectory(cliPath: cliPath, name: "data", deadline: deadline)
        async let cache = maaDirectory(cliPath: cliPath, name: "cache", deadline: deadline)
        async let library = maaDirectory(cliPath: cliPath, name: "library", deadline: deadline)
        async let resource = maaDirectory(cliPath: cliPath, name: "resource", deadline: deadline)
        async let hotUpdate = maaDirectory(cliPath: cliPath, name: "hot-update", deadline: deadline)
        let cacheDirectory = await cache
        guard let cache = cacheDirectory, let data = await data,
              let library = await library,
              let resource = await resource,
              let hotUpdate = await hotUpdate
        else { return (nil, cacheDirectory) }
        return (MAAInstallationPaths(
            data: data,
            cache: cache,
            library: library,
            resource: resource,
            hotUpdate: hotUpdate
        ), cache)
    }

    private func maaDirectory(cliPath: String, name: String, deadline: UpdateDeadline? = nil) async -> URL? {
        let result = await runCommand(
            executable: cliPath,
            arguments: ["dir", name, "--batch"],
            timeout: min(20, deadline?.remaining ?? 20)
        )
        guard result.exitCode == 0, !result.timedOut, !result.cancelled,
              let path = result.standardOutput
                .split(whereSeparator: \Character.isNewline)
                .last
                .map(String.init)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              path.hasPrefix("/")
        else { return nil }
        return URL(filePath: path, directoryHint: .isDirectory)
    }

    nonisolated private func prepareMAAUpdateStaging(
        paths: MAAInstallationPaths,
        includesCore: Bool,
        downloadCache: URL? = nil
    ) throws -> MAAUpdateStaging {
        try Task.checkCancellation()
        try removeOwnedStagingItems(in: paths.data, prefix: ".automaa-update-")
        try removeOwnedStagingItems(in: paths.cache, prefix: ".automaa-update-")
        try removeOwnedStagingItems(in: directories.root, prefix: ".maa-update-state-")
        let identifier = UUID().uuidString
        let staging = MAAUpdateStaging(
            data: paths.data.appending(
                path: ".automaa-update-\(identifier)",
                directoryHint: .isDirectory
            ),
            cache: downloadCache ?? paths.cache.appending(
                path: ".automaa-update-\(identifier)",
                directoryHint: .isDirectory
            ),
            state: directories.root.appending(
                path: ".maa-update-state-\(identifier)",
                directoryHint: .isDirectory
            ),
            keepsDownloadCache: downloadCache != nil
        )
        do {
            try FileManager.default.createDirectory(at: staging.data, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: staging.cache, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: staging.state, withIntermediateDirectories: true)
            if includesCore {
                try copyIfPresent(from: paths.library, to: staging.library)
                try copyIfPresent(from: paths.resource, to: staging.resource)
            }
            try copyIfPresent(from: paths.hotUpdate, to: staging.hotUpdate)
            try copyIfPresent(
                from: paths.cache.appending(path: "resource", directoryHint: .isDirectory),
                to: staging.cache.appending(path: "resource", directoryHint: .isDirectory)
            )
            try copyIfPresent(
                from: paths.cache.appending(path: "StageActivityV2.json"),
                to: staging.cache.appending(path: "StageActivityV2.json")
            )
            try copyIfPresent(
                from: paths.cache.appending(path: "StageActivityV2.json.etag"),
                to: staging.cache.appending(path: "StageActivityV2.json.etag")
            )
            return staging
        } catch {
            staging.remove()
            throw error
        }
    }

    nonisolated private func copyIfPresent(from source: URL, to target: URL) throws {
        try Task.checkCancellation()
        guard FileManager.default.fileExists(atPath: source.path) else { return }
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.copyItem(at: source, to: target)
    }

    nonisolated private func removeOwnedStagingItems(in directory: URL, prefix: String) throws {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
        for item in try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: []
        ) where item.lastPathComponent.hasPrefix(prefix) {
            let values = try item.resourceValues(forKeys: [.contentModificationDateKey])
            guard let modificationDate = values.contentModificationDate,
                  modificationDate < cutoff
            else { continue }
            try FileManager.default.removeItem(at: item)
        }
    }

    private func replacements(
        for component: MAAComponentUpdate,
        paths: MAAInstallationPaths,
        staging: MAAUpdateStaging
    ) -> [FileReplacement] {
        var replacements: [FileReplacement] = []
        if component.includesCore {
            replacements.append(.init(
                source: staging.library,
                target: paths.data.appending(path: "lib", directoryHint: .isDirectory)
            ))
            replacements.append(.init(
                source: staging.resource,
                target: paths.data.appending(path: "resource", directoryHint: .isDirectory)
            ))
        }
        replacements.append(.init(source: staging.hotUpdate, target: paths.hotUpdate))
        replacements.append(.init(
            source: staging.cache.appending(path: "resource", directoryHint: .isDirectory),
            target: paths.cache.appending(path: "resource", directoryHint: .isDirectory)
        ))
        replacements.append(.init(
            source: staging.cache.appending(path: "StageActivityV2.json"),
            target: paths.cache.appending(path: "StageActivityV2.json")
        ))
        replacements.append(.init(
            source: staging.cache.appending(path: "StageActivityV2.json.etag"),
            target: paths.cache.appending(path: "StageActivityV2.json.etag")
        ))
        return replacements
    }

    private func runMaintenanceCommand(
        executable: String,
        arguments: [String],
        deadline: UpdateDeadline,
        operation: String,
        environment: [String: String] = [:],
        progressReader: MAAUpdateProgressReader? = nil
    ) async -> MaintenanceCommandOutcome {
        let first = await runMaintenanceAttempt(
            executable: executable,
            arguments: arguments,
            timeout: deadline.remaining,
            environment: environment,
            progressReader: progressReader
        )
        guard MAAMaintenanceFailureClassifier.isTransientNetworkFailure(first), !Task.isCancelled,
              deadline.remaining > 0 else {
            return .init(result: first, recoveredAfterRetry: false)
        }
        emit(
            .updating,
            "\(operation)遇到临时网络问题，正在自动重试（1/1）",
            0,
            .info,
            details: shortOutput(first)
        )
        do {
            try await Task.sleep(for: min(maintenanceRetryDelay, .seconds(deadline.remaining)))
        } catch {
            return .init(result: first, recoveredAfterRetry: false)
        }
        guard !Task.isCancelled else {
            return .init(result: first, recoveredAfterRetry: false)
        }
        guard deadline.remaining > 0 else {
            return .init(result: first, recoveredAfterRetry: false)
        }
        let retried = await runMaintenanceAttempt(
            executable: executable,
            arguments: arguments,
            timeout: deadline.remaining,
            environment: environment,
            progressReader: progressReader,
            retryingStalledTransfer: first.downloadStalled
        )
        return .init(
            result: retried,
            recoveredAfterRetry: retried.exitCode == 0 && !retried.timedOut && !retried.downloadStalled
        )
    }

    private func runMaintenanceAttempt(
        executable: String, arguments: [String], timeout: TimeInterval,
        environment: [String: String], progressReader: MAAUpdateProgressReader?, retryingStalledTransfer: Bool = false
    ) async -> CommandResult {
        let initial = progressReader?.read()
        let command = Task {
            await runCommand(executable: executable, arguments: arguments, timeout: timeout, environment: environment)
        }
        let observer: Task<Bool, Never>?
        if let progressReader {
            let updateProgressSink = updateProgressSink
            let stallTimeout = maintenanceDownloadStallTimeout
            observer = Task.detached(priority: .utility) {
                var tracker = MAADownloadTracker(initial: initial, retryingStalledTransfer: retryingStalledTransfer)
                var previous: UpdateProgress?
                while !Task.isCancelled {
                    let update = tracker.observe(progressReader.read())
                    guard !Task.isCancelled else { break }
                    if update != previous {
                        await updateProgressSink?(update)
                        previous = update
                    }
                    if tracker.isStalled(timeout: stallTimeout) {
                        command.cancel()
                        return true
                    }
                    do { try await Task.sleep(for: .milliseconds(250)) }
                    catch { break }
                }
                return false
            }
        } else {
            observer = nil
        }
        let result = await withTaskCancellationHandler {
            await command.value
        } onCancel: {
            command.cancel()
        }
        observer?.cancel()
        let stalled = await observer?.value ?? false
        updateProgressSink?(nil)
        if stalled, !Task.isCancelled {
            var failure = CommandResult(exitCode: result.exitCode, standardOutput: result.standardOutput,
                standardError: result.standardError + "\n引擎包下载连续 \(UpdatePolicy.durationDescription(maintenanceDownloadStallTimeout))没有新增数据，已停止本次传输",
                timedOut: false)
            failure.downloadStalled = true
            return failure
        }
        return result
    }

    private func requireAvailable(_ client: ClientConfiguration, configuredClients: [ClientConfiguration]) async throws {
        guard !Task.isCancelled else { throw RuntimeError.cancelled }
        let address = try PortAddress(client.address)
        let port = try await portProbe.inspect(client.address)
        guard !Task.isCancelled else { throw RuntimeError.cancelled }
        let related = configuredClients.filter { $0.id == client.id || (try? PortAddress($0.address)) == address }
        if case let .listening(pids) = port,
           let owner = related.first(where: { gameController.instances(for: $0).contains { pids.contains($0.pid) } }) {
            throw RuntimeError.portOccupiedByClient(address: client.address, client: owner.displayName)
        }
        if port.isOpen { throw RuntimeError.portOccupied(client.address) }
        if let occupied = related.first(where: { !gameController.instances(for: $0).isEmpty }) {
            throw RuntimeError.clientAlreadyRunning(occupied.displayName)
        }
    }

    private func canCapture(_ client: ClientConfiguration) -> Bool {
        !client.usesSystemScreenCapture || hasScreenCaptureAccess()
    }

    private func requireCaptureAccess(_ client: ClientConfiguration) throws {
        guard canCapture(client) else {
            throw ManualInterventionError(scope: .client, reason: "未获得录屏权限", guidance: ScreenCaptureAccess.guidance,
                                          attention: .screenCapture)
        }
    }

    private func launch(_ client: ClientConfiguration, configuredClients: [ClientConfiguration]) async throws {
        guard !Task.isCancelled else { throw RuntimeError.cancelled }
        try requireCaptureAccess(client)
        emit(.launching, "正在启动\(clientText(client))", 0, .info, client: client)
        guard !client.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RuntimeError.bundleIdentifierMissing(client.displayName)
        }
        guard FileManager.default.fileExists(atPath: client.appPath) else {
            throw RuntimeError.appNotFound(client.appPath)
        }
        if ownedClients[client.id] != nil {
            let state = try await shutdownState(client)
            if state.isClosed { ownedClients[client.id] = nil }
        }
        if ownedClients[client.id] == nil {
            try await requireAvailable(client, configuredClients: configuredClients)
            let instance = try await gameController.launch(client)
            ownedClients[client.id] = instance
        }
        guard !Task.isCancelled else { throw RuntimeError.cancelled }
        let connected = try await portProbe.wait(forOpen: true, address: client.address, timeout: 90)
        guard !Task.isCancelled else { throw RuntimeError.cancelled }
        guard connected else { throw RuntimeError.connectionTimeout(client.address) }
        try await requireConnection(client)
        emit(.launching, "\(clientText(client))已连接 MaaTools", 0, .success, client: client)
    }

    private func requireConnection(_ client: ClientConfiguration) async throws {
        guard !Task.isCancelled else { throw RuntimeError.cancelled }
        let state = try await shutdownState(client)
        guard !Task.isCancelled else { throw RuntimeError.cancelled }
        guard state.processRunning, state.portOpen else { throw RuntimeError.clientOwnershipLost(client.displayName) }
        try requireCaptureAccess(client)
    }

    private func switchAccount(
        _ account: AccountConfiguration,
        client: ClientConfiguration,
        configuration: AppConfiguration,
        policy: ExecutionPolicy
    ) async throws {
        guard !Task.isCancelled else { throw RuntimeError.cancelled }
        let selector = client.kind.maaAccountSelector(from: account.accountSelector)
        if client.kind.supportsAccountSwitching,
           client.accounts.filter(\.enabled).count > 1,
           selector == nil {
            throw RuntimeError.accountSelectorMissing(account.displayName)
        }

        emit(.switchingAccount, "正在准备\(accountText(account))", 0, .info, client: client, account: account)
        // Core cannot relaunch a native client; all lifecycle recovery belongs to this runner.
        let name = MAAConfigurationWriter(directories: directories).startupTaskName(clientID: client.id, accountID: account.id)
        let arguments = ["run", name, "--no-auto-reconnect"] + commonArguments(client)
        var remainingRetries = max(0, policy.maxRetries)
        var didRestartClient = false
        var didRetry = false
        var attempt = 0
        var lastResult = CommandResult(exitCode: -1, standardOutput: "", standardError: "", timedOut: false)
        while true {
            guard !Task.isCancelled else { throw RuntimeError.cancelled }
            attempt += 1
            try await requireConnection(client)
            lastResult = await runDiagnosticCommand(
                executable: configuration.cliPath,
                arguments: arguments,
                timeout: timeoutPolicy.startup,
                context: "\(clientText(client)) · \(accountText(account)) · 账号准备 · 第 \(attempt) 次",
                startupScreenshotPolicy: .standard,
                startupUpdateWait: .init(timeout: timeoutPolicy.startupUpdate) {
                    self.emit(.switchingAccount, "正在等待游戏资源更新", 0, .info, client: client, account: account,
                              details: "本次账号准备的总时限为 \(Int(self.timeoutPolicy.startupUpdate)) 秒。")
                }
            )
            guard !lastResult.cancelled, !Task.isCancelled else { throw RuntimeError.cancelled }
            let detail = shortOutput(lastResult, sensitiveValues: [selector].compactMap { $0 })
            let outcome = StartupFailureClassifier.commandOutcome(
                result: lastResult,
                output: detail
            )
            if outcome == .ready {
                emit(
                    .switchingAccount,
                    "\(accountText(account))\(didRestartClient ? "恢复后" : (didRetry ? "重试后" : ""))已就绪",
                    0,
                    .success,
                    client: client,
                    account: account
                )
                return
            }
            if outcome == .coreInitializationFailed {
                break
            }
            if case .needsIntervention = outcome {
                break
            }
            if outcome == .connectionLost || outcome == .accountNavigationFailed {
                let message = if outcome == .accountNavigationFailed {
                    "从设置页返回账号选择页失败，正在重启\(clientText(client))后恢复\(accountText(account))"
                } else if lastResult.stopReason == .startupScreenshotFailure {
                    "连续截图失败，已提前结束账号准备，正在重启\(clientText(client))后恢复\(accountText(account))"
                } else if lastResult.timedOut {
                    "\(accountText(account))准备超时，正在重启\(clientText(client))后恢复"
                } else if StartupFailureClassifier.isGameOffline(detail) {
                    "检测到游戏连接离线，正在重启\(clientText(client))后恢复\(accountText(account))"
                } else {
                    "检测到截图连接异常，正在重启\(clientText(client))后恢复\(accountText(account))"
                }
                if try await restartClientForRecovery(
                    client,
                    configuration: configuration,
                    message: message,
                    account: account,
                    details: lastResult.timedOut
                        ? timeoutDetails(timeout: lastResult.effectiveTimeout ?? timeoutPolicy.startup,
                                         output: commandFailureDetails(lastResult))
                        : commandFailureDetails(lastResult)
                ) {
                    didRestartClient = true
                    continue
                }
                break
            }
            guard remainingRetries > 0 else { break }
            let retry = policy.maxRetries - remainingRetries + 1
            remainingRetries -= 1
            didRetry = true
            emit(
                .switchingAccount,
                "\(accountText(account))准备暂未完成，正在自动重试（\(retry)/\(policy.maxRetries)）",
                0,
                .info,
                client: client,
                account: account,
                details: commandFailureDetails(lastResult)
            )
            try? await Task.sleep(for: .seconds(2))
        }
        let detail = shortOutput(lastResult, sensitiveValues: [selector].compactMap { $0 })
        let diagnosis: StartupFailureDiagnosis
        switch StartupFailureClassifier.commandOutcome(result: lastResult, output: detail) {
        case let .needsIntervention(value):
            diagnosis = value
        case .accountNavigationFailed:
            diagnosis = StartupFailureDiagnosis(scope: .client,
                guidance: "从设置页返回账号选择页失败，自动恢复仍未完成；请手动返回登录页后继续未完成任务")
        default:
            diagnosis = StartupFailureClassifier.diagnose(output: detail, hasAccountSelector: selector != nil)
        }
        throw ManualInterventionError(
            scope: diagnosis.scope,
            reason: "\(accountText(account))准备失败",
            guidance: diagnosis.guidance,
            details: commandFailureDetails(lastResult),
            attention: diagnosis.attention
        )
    }

    private func restartClientForRecovery(
        _ client: ClientConfiguration,
        configuration: AppConfiguration,
        message: String,
        account: AccountConfiguration,
        task: TaskKind? = nil,
        details: String? = nil
    ) async throws -> Bool {
        guard restartedAccountsByClient[client.id, default: []].insert(account.id).inserted else { return false }
        emit(
            task == nil ? .switchingAccount : .runningTask,
            message,
            0,
            .info,
            client: client,
            account: account,
            task: task,
            details: details
        )
        try await close(client, configuration: configuration)
        try await launch(client, configuredClients: configuration.clients)
        return true
    }

    private func maaResourceCompatibilityIssue(paths: MAAInstallationPaths?) async -> MAAResourceCompatibilityIssue? {
        guard let paths else { return nil }
        return await maaResourceCompatibilityIssue(
            libraryDirectory: paths.library,
            resourceDirectory: paths.resource,
            hotUpdateDirectory: paths.hotUpdate,
            cacheDirectory: paths.cache,
            candidateWasNotActivated: false
        )
    }

    private func maaResourceCompatibilityIssue(
        libraryDirectory: URL,
        resourceDirectory: URL,
        hotUpdateDirectory: URL,
        cacheDirectory: URL,
        candidateWasNotActivated: Bool,
        deadline: UpdateDeadline? = nil
    ) async -> MAAResourceCompatibilityIssue? {
        let manager = FileManager.default
        let library = libraryDirectory.appending(path: "libMaaCore.dylib")
        guard manager.isReadableFile(atPath: library.path),
              manager.fileExists(atPath: resourceDirectory.path)
        else {
            return .init(
                details: "无法读取 MaaCore 动态库或基础资源目录",
                candidateWasNotActivated: candidateWasNotActivated
            )
        }

        var baseRoots = [resourceDirectory.deletingLastPathComponent()]
        if manager.fileExists(
            atPath: hotUpdateDirectory.appending(path: "resource", directoryHint: .isDirectory).path
        ) {
            baseRoots.append(hotUpdateDirectory)
        }
        if manager.fileExists(
            atPath: cacheDirectory.appending(path: "resource", directoryHint: .isDirectory).path
        ) {
            baseRoots.append(cacheDirectory)
        }

        let globalResources: [String?] = [nil, "txwy", "YoStarEN", "YoStarJP", "YoStarKR"]
        var validatedRoots: Set<[URL]> = []
        for globalResource in globalResources {
            guard !Task.isCancelled else { return nil }
            var roots = baseRoots
            if let globalResource {
                roots += overlayRoots(
                    in: baseRoots,
                    relativePath: "resource/global/\(globalResource)/resource"
                )
            }
            roots += overlayRoots(
                in: baseRoots,
                relativePath: "resource/platform_diff/iOS/resource"
            )
            guard validatedRoots.insert(roots).inserted else { continue }
            if let issue = await resourceProbeFailure(library: library, resourceRoots: roots,
                candidateWasNotActivated: candidateWasNotActivated, deadline: deadline) {
                return issue
            }
        }
        return nil
    }

    private func overlayRoots(in baseRoots: [URL], relativePath: String) -> [URL] {
        baseRoots.compactMap { root in
            let resource = root.appending(path: relativePath)
            guard FileManager.default.fileExists(atPath: resource.path) else { return nil }
            return resource.deletingLastPathComponent()
        }
    }

    private func resourceProbeFailure(library: URL, resourceRoots: [URL], candidateWasNotActivated: Bool,
                                      deadline: UpdateDeadline?) async -> MAAResourceCompatibilityIssue? {
        let timeout = min(resourceProbeTimeout, deadline?.remaining ?? resourceProbeTimeout)
        guard timeout > 0 else {
            return .init(details: "更新总时限已到", candidateWasNotActivated: candidateWasNotActivated, timedOut: true)
        }
        let userDirectory = directories.root.appending(
            path: ".maa-resource-probe-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        defer { try? FileManager.default.removeItem(at: userDirectory) }
        var environment: [String: String] = [
            "DYLD_LIBRARY_PATH": library.deletingLastPathComponent().path,
        ]
        if let inherited = ProcessInfo.processInfo.environment["DYLD_LIBRARY_PATH"], !inherited.isEmpty {
            environment["DYLD_LIBRARY_PATH"]? += ":\(inherited)"
        }
        let result = await runCommand(
            executable: resourceProbeExecutable.path,
            arguments: [library.path, userDirectory.path] + resourceRoots.map(\.path),
            timeout: timeout,
            environment: environment
        )
        guard result.exitCode == 0, !result.timedOut, !result.cancelled else {
            let diagnostics = MAACommandDiagnostics.read(from: userDirectory, sensitiveValues: currentSensitiveValues)
            let details = [
                shortOutput(result),
                diagnostics.firstIssue,
                diagnostics.lastError == diagnostics.firstIssue ? nil : diagnostics.lastError,
            ].compactMap { $0 }.joined(separator: "\n")
            return .init(details: details, candidateWasNotActivated: candidateWasNotActivated, timedOut: result.timedOut)
        }
        return nil
    }

    private func updateCoreSuccessMessage(
        channel: MAAUpdateChannel,
        changed: Bool,
        recoveredAfterRetry: Bool
    ) -> String {
        if !changed {
            let message = channel == .beta
                ? "MAA Beta 引擎未变，识别数据已同步并通过校验"
                : "MAA 引擎未变，识别数据已同步并通过校验"
            return recoveredAfterRetry ? "重试后确认：\(message)" : message
        }
        if channel == .beta {
            return recoveredAfterRetry
                ? "MAA Beta 引擎重试后已更新，识别数据已通过校验"
                : "MAA Beta 引擎已更新，识别数据已通过校验"
        }
        return recoveredAfterRetry
            ? "MAA 引擎重试后已更新，识别数据已通过校验"
            : "MAA 引擎已更新，识别数据已通过校验"
    }

    private func inspectFightStage(configuration: AppConfiguration, client: ClientConfiguration, account: AccountConfiguration,
                                   installation: MAAInstallationPaths?, cache: URL?) async throws
        -> (stage: FightStageInspection, catalog: FightStageCatalog) {
        let root = FileManager.default.temporaryDirectory.appending(path: "automaa-stage-inspection-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let resourceDirectory: URL?
        if let installation { resourceDirectory = installation.resource }
        else { resourceDirectory = await maaDirectory(cliPath: configuration.cliPath, name: "resource") }
        try FightStageInspection.prepare(at: root, client: client, resourceDirectory: resourceDirectory)
        emit(.runningTask, "\(accountText(account))：正在识别当前/上次关卡（不开始作战）", 0, .info,
             client: client, account: account, task: .fight)
        try await requireConnection(client)
        let result = await runCommand(executable: configuration.cliPath,
                                      arguments: ["run", FightStageInspection.taskName, "-p", FightStageInspection.taskName, "--batch"],
                                      timeout: 60, environment: ["MAA_STATE_DIR": root.path], configurationDirectory: root)
        guard !result.cancelled, !Task.isCancelled else { throw RuntimeError.cancelled }
        let resources = [resourceDirectory, installation?.hotUpdate.appending(path: "resource"),
                         cache?.appending(path: "resource")].compactMap { $0 }
        let (evidence, catalog) = await Task.detached(priority: .utility) {
            (FightCommandEvidence.read(from: root), FightStageCatalog.load(resources: resources, client: client.kind))
        }.value
        guard !Task.isCancelled else { throw RuntimeError.cancelled }
        if let currentRunID {
            diagnosticLogStore.append(CommandResult(exitCode: result.exitCode, standardOutput: evidence.callbacks,
                                                    standardError: "", timedOut: result.timedOut),
                                      command: "Stage inspection callbacks", runID: currentRunID, sensitiveValues: currentSensitiveValues)
        }
        guard let stage = FightStageInspection.read(evidence.callbacks, command: result, catalog: catalog) else {
            throw MAAConfigurationWriterError.invalidConfiguration("无法在开战前确认关卡页面，未开始作战；请检查游戏与 MAA 识别资源，或改用固定关卡")
        }
        if catalog.hasReadFailure {
            emit(.runningTask, "部分关卡表读取失败，仅用可读取的关卡表复核编号", 0, .warning,
                 client: client, account: account, task: .fight)
        }
        return (stage, catalog)
    }

    private func fightStageSchedule(cache: URL?) async -> FightStageSchedule {
        guard let cache else { return FightStageSchedule() }
        let date = now()
        do {
            return try await Task.detached(priority: .utility) {
                try FightStageSchedule.load(from: cache, at: date)
            }.value
        } catch {
            emit(.runningTask, "无法读取本地活动时间表，仍由 MAA 尝试选关", 0, .warning, task: .fight)
            return FightStageSchedule()
        }
    }

    private func runFight(
        plan: AutomationPlan,
        account: AccountConfiguration,
        client: ClientConfiguration,
        configuration: AppConfiguration,
        runDate: Date,
        installation: MAAInstallationPaths?,
        cache: URL?,
        state: inout ExecutionState,
        memory: inout FightStageMemory,
        weekly: inout WeeklyAnnihilationState,
        isSupplement: Bool,
        includingUncertain: Bool
    ) async throws -> TaskRunOutcome {
        let key = checkpointKey(plan: plan, client: client, account: account, task: .fight)
        let weeklyStatus = weekly.status(for: plan.fight.weeklyAnnihilation, client: client, accountID: account.id, at: now())
        var previous = state.fightProgress?[key]
        // Older checkpoints can predate phase storage. Restore the stage before resolving or inspecting a target.
        if previous == nil, let stored = state.fightResults?[key], !stored.isResolved {
            var restored = FightProgress(regularStage: "")
            if (stored.kind == .annihilation || FightStagePolicy.isAnnihilation(stored.stage ?? "")),
               plan.fight.weeklyAnnihilation.enabled {
                restored.annihilation = stored
            } else {
                restored.regular = stored
                restored.regularStage = FightStagePolicy.isAnnihilation(stored.stage ?? "")
                    ? "Annihilation" : FightStagePolicy.regularStage(from: stored.stage ?? "", times: 1) ?? ""
            }
            previous = restored
        }
        if isSupplement, previous?.regular?.status == .unconfirmed, previous?.regularStage.isEmpty == true,
           let observed = FightStagePolicy.regularStage(from: previous?.regular?.stage ?? "", times: 1) {
            previous?.regularStage = observed
        }
        let holdsAnnihilation = (weeklyStatus == .unconfirmed || previous?.annihilation?.status == .unconfirmed) && !includingUncertain
        let needsAnnihilation = !holdsAnnihilation && FightProgress.needsAnnihilation(previous, weeklyStatus: weeklyStatus)
        // The game's last stage can still be annihilation when another plan left its weekly attempt open.
        var targetConfiguration = plan.fight
        if !plan.fight.usesCustomSettings || plan.fight.stageStrategy != .fixed,
           weekly.uncertainAttempt(client: client, accountID: account.id, at: now()) != nil {
            targetConfiguration.weeklyAnnihilation.enabled = true
        }
        let needsRegularTarget = FightStagePolicy.requiresExplicitRegularStage(in: targetConfiguration, progress: previous)
        let canSelect = previous == nil || previous?.canReselectRegularStage == true
            || (previous?.regular == nil && previous?.regularStage.isEmpty == true)
        let inspect = canSelect && needsRegularTarget && !(plan.fight.usesCustomSettings && plan.fight.stageStrategy == .fixed)
        var observation: FightStageInspection?
        if inspect {
            let result = try await inspectFightStage(configuration: configuration, client: client, account: account,
                                                     installation: installation, cache: cache)
            if result.stage == .pageUnrecognized {
                return TaskRunOutcome(
                    succeeded: false,
                    recoveredAfterRetry: false,
                    notices: [],
                    failureDetails: "无法识别开战前的关卡页面，未开始作战；请检查游戏页面或改用固定关卡"
                )
            }
            observation = result.stage
            if memory.discardMisreadRecovery(clientID: client.id, accountID: account.id, catalog: result.catalog) {
                do { try fightStageMemoryStore.save(memory) }
                catch { throw FightPersistenceError(details: error.localizedDescription) }
                emit(.runningTask, "\(accountText(account))：恢复编号混入关卡标签，已保留账号原有常规目标", 0, .warning,
                     client: client, account: account, task: .fight)
            }
        }
        let resolution = FightStagePolicy.resolve(targetConfiguration, memory: memory, clientID: client.id, accountID: account.id, progress: previous)
        var stage: String
        var useCurrentStage = false
        let remembered = memory.stage(clientID: client.id, accountID: account.id)
        switch resolution {
        case let .value(value): stage = value
        case .omitted: stage = ""
        case .unavailable: stage = ""
        }
        if let observed = observation {
            if case let .regular(current) = observed,
               memory.entry(clientID: client.id, accountID: account.id)?.temporaryStage != current {
                stage = current
                useCurrentStage = !needsAnnihilation
                emit(.runningTask, "\(accountText(account))：当前/上次常规关卡 \(current)，优先使用游戏目标",
                     0, .info, client: client, account: account, task: .fight)
            } else {
                let reason = switch observed {
                case .annihilation: "当前/上次是剿灭"
                case .unknown: "未识别到常规关卡编号"
                case .unavailable, .pageUnrecognized: "无法从上次作战入口进入关卡"
                case .regular: "游戏停留在上次临时改刷的关卡"
                }
                emit(.runningTask, "\(accountText(account))：\(reason)，\(remembered.map { "恢复常规目标 \($0)" } ?? "没有常规目标记录")",
                     0, .info, client: client, account: account, task: .fight)
            }
        }
        var progress = previous ?? FightProgress(regularStage: stage)
        if progress.canReselectRegularStage {
            let previousAttempt = progress.regular
            progress.reselectRegularStage(stage)
            // A navigation failure permits a different target, but cannot renew the original round's budget.
            if previousAttempt?.retryBudget != nil { progress.regular = previousAttempt }
            emit(.runningTask, "\(accountText(account))：上次选关失败，尚未开战。本次按当前设置重新选关，已完成的阶段将跳过",
                 0, .info, client: client, account: account, task: .fight)
        }
        if needsRegularTarget, FightStagePolicy.regularStage(from: progress.fallbackStage ?? progress.regularStage, times: 1) == nil {
            if FightStagePolicy.regularStage(from: stage, times: 1) != nil {
                progress.regularStage = stage
            } else if canSelect, plan.fight.usesCustomSettings,
                      let fallback = FightStagePolicy.regularStage(from: plan.fight.fallbackStage, times: 1) {
                progress.fallbackStage = fallback
            } else if canSelect {
                let result = FightResult(status: .failed, reason: .missingRegularTarget, kind: .regular, failurePhase: .navigation)
                progress.regular = result
                if state.fightProgress == nil { state.fightProgress = [:] }
                state.fightProgress?[key] = progress
                return TaskRunOutcome(succeeded: false, recoveredAfterRetry: false, notices: [], failureDetails: nil,
                                      fightResult: result)
            } else {
                throw MAAConfigurationWriterError.invalidConfiguration("无法确定常规关卡。请先在游戏里选好关卡，或在方案里设置账号常规目标或备用关卡。")
            }
        }
        var lastOutcome: TaskRunOutcome?
        var phases: [(kind: FightKind, result: FightResult)] = []
        var recoveryStage = plan.fight.usesCustomSettings && plan.fight.stageStrategy == .fixed ? nil : progress.regularStage
        if weeklyStatus == .completed {
            emit(.runningTask, "\(accountText(account))：本周剿灭奖励已满，已跳过剿灭", 0, .info,
                 client: client, account: account, task: .fight)
        } else if holdsAnnihilation {
            emit(.runningTask, "\(accountText(account))：本周剿灭上次可能已结算，本次只做常规作战", 0, .info,
                 client: client, account: account, task: .fight)
        }
        for isAnnihilation in (needsAnnihilation ? [true, false] : [false]) {
            if !isAnnihilation, progress.isRegularManuallyHandled { continue }
            let previous = isAnnihilation ? progress.annihilation : progress.regular
            if previous?.isResolved == true { continue }
            // Account preparation and annihilation can both refresh maa-cli's local calendar.
            let schedule = isAnnihilation ? FightStageSchedule() : await fightStageSchedule(cache: cache)
            if isAnnihilation {
                memory.markRecoveryRequired(clientID: client.id, accountID: account.id, stage: recoveryStage)
                do { try fightStageMemoryStore.save(memory) }
                catch { throw FightPersistenceError(details: error.localizedDescription) }
            }
            if !isAnnihilation, let fallback = progress.fallbackStage, !schedule.isExpired(fallback, for: client.kind, at: now()) {
                memory.markRecoveryRequired(clientID: client.id, accountID: account.id,
                                            stage: recoveryStage, temporaryStage: fallback)
                do { try fightStageMemoryStore.save(memory) }
                catch { throw FightPersistenceError(details: error.localizedDescription) }
            }
            var outcome = try await runFightPhase(
                isAnnihilation: isAnnihilation, plan: plan, account: account, client: client,
                configuration: configuration, runDate: runDate, schedule: schedule, progress: &progress, state: &state, weekly: &weekly,
                isSupplement: isSupplement, includingUncertain: includingUncertain,
                useCurrentStage: !isAnnihilation && useCurrentStage && progress.fallbackStage == nil
            )
            var candidates: [String] = []
            if !isAnnihilation, progress.fallbackStage == nil, !FightStagePolicy.isAnnihilation(progress.regularStage) {
                // Keep the original attempt in the round. Only the next recovery target changes.
                if outcome.rejectedStageBeforeStart, recoveryStage != nil,
                   let entry = memory.entry(clientID: client.id, accountID: account.id),
                   let known = entry.stage, known != progress.regularStage {
                    recoveryStage = known
                    if entry.recoveryStage == progress.regularStage {
                        memory.markRecoveryRequired(clientID: client.id, accountID: account.id, stage: known)
                        do { try fightStageMemoryStore.save(memory) }
                        catch { throw FightPersistenceError(details: error.localizedDescription) }
                    }
                    emit(.runningTask, "\(accountText(account))：MaaCore 不接受关卡编号 \(progress.regularStage)，保留原有常规目标 \(known)",
                         0, .warning, client: client, account: account, task: .fight)
                }
                if inspect, let remembered, remembered != progress.regularStage { candidates.append(remembered) }
                if let result = outcome.fightResult,
                   let fallback = FightStagePolicy.fallback(in: plan.fight, after: result, primaryStage: progress.regularStage),
                   !candidates.contains(fallback) { candidates.append(fallback) }
            }
            for fallback in candidates {
                guard let result = outcome.fightResult, FightStagePolicy.canChangeStage(after: result) else { break }
                if schedule.isExpired(fallback, for: client.kind, at: now()) {
                    emit(.runningTask, "\(accountText(account))：本地活动时间表显示 \(fallback) 已结束，已跳过该关卡",
                         0, .warning, client: client, account: account, task: .fight)
                    continue
                }
                emit(.runningTask, "\(accountText(account))：\(progress.fallbackStage ?? (progress.regularStage.isEmpty ? "游戏当前/上次关卡" : progress.regularStage)) 无法进入，改试 \(fallback)",
                     0, .warning, client: client, account: account, task: .fight, fightResult: result)
                // Re-establish the same account's ready state before navigating elsewhere.
                if !outcome.expiredBeforeDispatch {
                    try await switchAccount(account, client: client, configuration: configuration, policy: plan.policy)
                }
                progress.fallbackStage = fallback
                memory.markRecoveryRequired(clientID: client.id, accountID: account.id,
                                            stage: recoveryStage, temporaryStage: fallback)
                do { try fightStageMemoryStore.save(memory) }
                catch { throw FightPersistenceError(details: error.localizedDescription) }
                outcome = try await runFightPhase(
                    isAnnihilation: false, plan: plan, account: account, client: client,
                    configuration: configuration, runDate: runDate, schedule: schedule, progress: &progress, state: &state, weekly: &weekly,
                    isSupplement: isSupplement, includingUncertain: includingUncertain
                )
            }
            if let previous = lastOutcome { outcome.drops.merge(previous.drops) }
            lastOutcome = outcome
            guard let result = outcome.fightResult else { return outcome.summarizingFightPhases(phases) }
            if !outcome.expiredBeforeDispatch || result.status != .unconfirmed {
                phases.append((isAnnihilation ? .annihilation : .regular, result))
            }
            if memory.recordSuccessfulFight(result, clientID: client.id, accountID: account.id) {
                do { try fightStageMemoryStore.save(memory) }
                catch { throw FightPersistenceError(details: error.localizedDescription) }
            }
            guard result.isResolved else { return outcome.summarizingFightPhases(phases) }
        }
        if needsAnnihilation, weekly.status(for: plan.fight.weeklyAnnihilation, client: client, accountID: account.id, at: now()) == .pending {
            emit(.runningTask, "\(accountText(account))：本周剿灭还没完成，下次会继续。已完成的日常任务会跳过",
                 0, .info, client: client, account: account, task: .fight)
        }
        if let handled = progress.handledRegularResult {
            return TaskRunOutcome(succeeded: true, recoveredAfterRetry: false, notices: lastOutcome?.notices ?? [],
                                  failureDetails: nil, fightResult: handled,
                                  fightDescription: "：" + (phases.map { "剿灭" + $0.result.description } + ["常规" + handled.description]).joined(separator: "；"),
                                  executedFightPhases: phases.map(\.result), drops: lastOutcome?.drops ?? FightDrops())
        }
        if let lastOutcome { return lastOutcome.summarizingFightPhases(phases) }
        let result = progress.regular ?? FightResult(status: .unconfirmed, reason: .missingEvidence)
        return TaskRunOutcome(succeeded: result.isResolved, recoveredAfterRetry: false, notices: [],
                              failureDetails: nil, fightResult: result)
    }

    private func runFightPhase(
        isAnnihilation: Bool,
        plan: AutomationPlan,
        account: AccountConfiguration,
        client: ClientConfiguration,
        configuration: AppConfiguration,
        runDate: Date,
        schedule: FightStageSchedule,
        progress: inout FightProgress,
        state: inout ExecutionState,
        weekly: inout WeeklyAnnihilationState,
        isSupplement: Bool, includingUncertain: Bool,
        useCurrentStage: Bool = false
    ) async throws -> TaskRunOutcome {
        guard !Task.isCancelled else { throw RuntimeError.cancelled }
        try await requireConnection(client)
        let dispatchDate = now()
        guard GameDay.contains(runDate, for: client.kind, at: dispatchDate) else { throw GameDayEnded() }
        let key = checkpointKey(plan: plan, client: client, account: account, task: .fight)
        let stage = isAnnihilation ? "Annihilation" : progress.fallbackStage ?? progress.regularStage
        let fallbackFrom = !isAnnihilation && progress.fallbackStage != nil ? progress.regularStage : nil
        let weekStart = GameWeek(client: client.kind, at: dispatchDate).start
        var phasePlan = plan
        if isAnnihilation {
            phasePlan.fight = FightConfiguration()
        }
        let prior = isAnnihilation ? progress.annihilation : progress.regular
        let budget = FightRetryBudget.prior(to: prior, configuration: phasePlan.fight)
        let allowed = includingUncertain ? budget.remaining : budget.safeRemaining
        if isSupplement {
            phasePlan.fight.medicine = nil
            phasePlan.fight.medicineExpireDays = nil
            phasePlan.fight.stone = nil
            if let allowed {
                if allowed == 0 {
                    if budget.remaining == 0 {
                        var done = FightResult(status: .unnecessary, stage: stage, reason: .timesLimit, kind: .regular)
                        done.retryBudget = budget
                        record(done)
                        try persistFightState(state)
                        return TaskRunOutcome(succeeded: true, recoveredAfterRetry: false, notices: [],
                                              failureDetails: nil, fightResult: done)
                    }
                    return TaskRunOutcome(succeeded: false, recoveredAfterRetry: false, notices: [],
                                          failureDetails: nil, fightResult: prior, heldEarlierBatch: true)
                }
                phasePlan.fight.usesCustomSettings = true
                phasePlan.fight.times = allowed
                phasePlan.fight.series = 1
            }
        }
        phasePlan.fight.weeklyAnnihilation.enabled = false
        let dispatchedStage = useCurrentStage ? "" : stage
        if !isAnnihilation, !dispatchedStage.isEmpty, !FightStagePolicy.isAnnihilation(stage),
           schedule.isExpired(dispatchedStage, for: client.kind, at: dispatchDate) {
            let message = "本地活动时间表显示 \(stage) 已结束，未开始作战"
            emit(.runningTask, "\(accountText(account))：\(message)", 0, .warning,
                 client: client, account: account, task: .fight)
            // An earlier unconfirmed battle still needs a decision, even when its stage has since closed.
            if let prior, prior.status == .unconfirmed {
                return TaskRunOutcome(succeeded: false, recoveredAfterRetry: false, notices: [],
                                      failureDetails: message, fightResult: prior, expiredBeforeDispatch: true)
            }
            var unavailable = FightResult(status: .failed, stage: stage, reason: .stageUnavailable, kind: .regular,
                                          fallbackFrom: fallbackFrom, failurePhase: .navigation)
            unavailable.retryBudget = budget
            record(unavailable)
            try persistFightState(state)
            return TaskRunOutcome(succeeded: false, recoveredAfterRetry: false, notices: [],
                                  failureDetails: message, fightResult: unavailable, expiredBeforeDispatch: true)
        }
        phasePlan.fight.stageStrategy = dispatchedStage.isEmpty ? .gameCurrentOrLast : .fixed
        phasePlan.fight.stage = dispatchedStage
        try MAAConfigurationWriter(directories: directories).writeTask(
            .fight, plan: phasePlan, account: account, client: client,
            fightStageResolution: phasePlan.fight.usesCustomSettings || !stage.isEmpty ? .value(dispatchedStage) : .omitted
        )
        func record(_ result: FightResult) {
            if isAnnihilation { progress.annihilation = result }
            else { progress.regular = result }
            if state.fightProgress == nil { state.fightProgress = [:] }
            state.fightProgress?[key] = progress
            state.recordFightCheckpoint(result, for: key, at: now())
        }
        // Persist the exact attempt before dispatch, including a selected fallback.
        var dispatched = FightResult(status: .unconfirmed, stage: stage, reason: .missingEvidence, fallbackFrom: fallbackFrom)
        dispatched.retryBudget = budget.dispatching(times: allowed)
        record(dispatched)
        try persistFightState(state)
        if isAnnihilation || FightStagePolicy.isAnnihilation(stage) {
            weekly.record(dispatched, client: client, accountID: account.id, weekStart: weekStart, at: now())
            do { try weeklyAnnihilationStore.save(weekly) }
            catch { throw FightPersistenceError(details: error.localizedDescription) }
        }
        if plan.fight.weeklyAnnihilation.enabled {
            emit(.runningTask, "\(accountText(account))：\(isAnnihilation ? "优先剿灭" : "常规作战")",
                 0, .info, client: client, account: account, task: .fight)
        }
        if !isAnnihilation, !stage.isEmpty {
            emit(.runningTask, "\(accountText(account))：常规目标 \(stage)\(fallbackFrom == nil ? "" : "（临时换关）")", 0, .info,
                 client: client, account: account, task: .fight)
        }
        var outcome = try await runTask(.fight, plan: phasePlan, account: account, client: client, configuration: configuration)
        guard var result = outcome.fightResult else { return outcome }
        if !result.isResolved, result.times == 0, result.stage?.isEmpty != false, !stage.isEmpty {
            result.stage = stage
        }
        if useCurrentStage, result.isResolved, result.times > 0, result.stage != stage || result.kind != .regular {
            result.status = .unconfirmed
            result.reason = result.stage == nil && result.missingDropRuns != nil ? .missingEvidence : .unexpectedStage
            result.failurePhase = .battleOrSettlement
            outcome = TaskRunOutcome(succeeded: false, recoveredAfterRetry: false, notices: outcome.notices,
                                     failureDetails: outcome.failureDetails)
        }
        result.fallbackFrom = fallbackFrom
        result.retryBudget = budget.recording(result, includingUncertain: includingUncertain)
        if isSupplement, budget.requiresDecision, result.status != .unconfirmed,
           !includingUncertain || !result.isResolved {
            outcome.heldEarlierBatch = result.isResolved
            result.status = .unconfirmed
            result.reason = prior?.reason ?? .interruptedBattle
        }
        outcome.fightResult = result
        record(result)
        if isAnnihilation || result.kind == .annihilation || FightStagePolicy.isAnnihilation(stage) {
            weekly.record(result, client: client, accountID: account.id, weekStart: weekStart, at: now())
            do { try weeklyAnnihilationStore.save(weekly) }
            catch { throw FightPersistenceError(details: error.localizedDescription) }
        }
        if isAnnihilation, result.isResolved, progress.regular?.isResolved != true {
            state.record(FightResult(status: .unconfirmed, stage: progress.fallbackStage ?? progress.regularStage, reason: .missingEvidence),
                         for: key, at: now())
        }
        try persistFightState(state)
        if outcome.commandCancelled || Task.isCancelled { throw RuntimeError.cancelled }
        if plan.fight.weeklyAnnihilation.enabled {
            emit(.runningTask, "\(accountText(account))：\(isAnnihilation ? "剿灭" : "常规作战")\(result.description)",
                 0, result.reason == .navigationUnavailable ? .warning : .info, client: client, account: account, task: .fight,
                 details: result.dropsSummary,
                 executedFightPhases: result.status == .completed && result.times > 0 ? [result] : nil)
        }
        return outcome
    }

    private func persistFightState(_ state: ExecutionState) throws {
        do { try stateStore.save(state) }
        catch { throw FightPersistenceError(details: error.localizedDescription) }
    }

    private func reportSanityStoreError(_ error: any Error, client: ClientConfiguration, account: AccountConfiguration) {
        emit(.runningTask, "账号理智记录未能更新", 0, .warning, client: client, account: account,
             details: error.localizedDescription)
    }

    private func runTask(
        _ task: TaskKind,
        plan: AutomationPlan,
        account: AccountConfiguration,
        client: ClientConfiguration,
        configuration: AppConfiguration,
        runDate: Date? = nil
    ) async throws -> TaskRunOutcome {
        guard !Task.isCancelled else { throw RuntimeError.cancelled }
        let writer = MAAConfigurationWriter(directories: directories)
        let taskName = writer.taskName(
            planID: plan.id,
            clientID: client.id,
            accountID: account.id,
            task: task
        )
        let attempts = max(1, plan.policy.maxRetries + 1)
        let timeout = timeoutPolicy.taskTimeout(for: task, plan: plan)
        var notices: [WorkflowNotice] = []
        var failureDetails: String?
        for attempt in 1...attempts {
            guard !Task.isCancelled else { throw RuntimeError.cancelled }
            emit(
                .runningTask,
                "\(accountText(account))：正在执行\(task.title)\(attempt > 1 ? "（重试 \(attempt - 1)）" : "")",
                0,
                .info,
                client: client,
                account: account,
                task: task
            )
            let observationRoot = task == .fight
                ? FileManager.default.temporaryDirectory.appending(path: "automaa-fight-\(UUID())", directoryHint: .isDirectory)
                : nil
            if let observationRoot { try FileManager.default.createDirectory(at: observationRoot, withIntermediateDirectories: true) }
            defer { if let observationRoot { try? FileManager.default.removeItem(at: observationRoot) } }
            if let runDate {
                try await requireConnection(client)
                guard GameDay.contains(runDate, for: client.kind, at: now()) else { throw GameDayEnded() }
            }
            // Invalidate before dispatch so a crash or a killed runner cannot leave an old estimate active.
            var previousSanity: SanityReading?
            if task == .fight || (task == .mall && plan.mall.usesCustomSettings && plan.mall.creditFight) {
                do { previousSanity = try accountSanityStore.invalidate(client: client, account: account) }
                catch { reportSanityStoreError(error, client: client, account: account) }
            }
            let result: CommandResult
            if let observationRoot {
                let startedAt = now()
                result = await runCommand(executable: configuration.cliPath,
                    arguments: ["run", taskName] + commonArguments(client), timeout: timeout,
                    environment: ["MAA_STATE_DIR": observationRoot.path])
                let endedAt = now()
                let evidence = await Task.detached(priority: .utility) { FightCommandEvidence.read(from: observationRoot) }.value
                let fightResult = evidence.observation.result(for: result,
                    configuredStage: plan.fight.stageStrategy == .fixed ? plan.fight.stage : nil, cancelled: Task.isCancelled)
                if let currentRunID, !evidence.callbacks.isEmpty {
                    diagnosticLogStore.append(
                        CommandResult(exitCode: result.exitCode, standardOutput: evidence.callbacks, standardError: "", timedOut: result.timedOut),
                        command: "Fight callbacks", runID: currentRunID, sensitiveValues: currentSensitiveValues
                    )
                }
                var reading = evidence.observation.sanityReading
                // Core reports local wall time to millisecond precision.
                if let sample = reading, sample.observedAt < startedAt.addingTimeInterval(-0.001) || sample.observedAt > endedAt {
                    reading = nil
                }
                let stoppedBeforeBattle = !evidence.observation.mayHaveChangedSanity &&
                    (fightResult.reason == .stageUnavailable || (fightResult.status == .unnecessary && fightResult.reason == .navigationUnavailable))
                if !fightResult.isResolved && !stoppedBeforeBattle {
                    reading?.isReliable = false
                }
                if reading == nil, stoppedBeforeBattle {
                    reading = previousSanity
                }
                if let reading {
                    do { try accountSanityStore.record(reading, client: client, account: account) }
                    catch { reportSanityStoreError(error, client: client, account: account) }
                }
                return TaskRunOutcome(succeeded: fightResult.isResolved, recoveredAfterRetry: false, notices: [],
                                      failureDetails: shortOutput(result), fightResult: fightResult, drops: evidence.observation.drops,
                                      commandCancelled: result.cancelled || Task.isCancelled,
                                      rejectedStageBeforeStart: FightStagePolicy.canChangeStage(after: fightResult)
                                        && evidence.observation.rejectedBeforeStart(plan.fight.stage))
            }
            result = await runDiagnosticCommand(executable: configuration.cliPath,
                arguments: ["run", taskName] + commonArguments(client), timeout: timeout,
                context: "\(clientText(client)) · \(accountText(account)) · \(task.title) · 第 \(attempt) 次")
            guard !result.cancelled, !Task.isCancelled else { throw RuntimeError.cancelled }
            let outputNotices = workflowNotices(
                for: task,
                command: result,
                plan: plan,
                client: client,
                account: account
            )
            for notice in outputNotices where !notices.contains(notice) {
                notices.append(notice)
                emit(
                    .runningTask,
                    notice.message,
                    0,
                    .warning,
                    client: client,
                    account: account,
                    task: task,
                    details: notice.details,
                    recruitRarity: notice.recruitRarity
                )
            }
            if result.succeeded {
                return TaskRunOutcome(
                    succeeded: true,
                    recoveredAfterRetry: attempt > 1,
                    notices: notices,
                    failureDetails: nil
                )
            }
            failureDetails = commandFailureDetails(result)
            if let runDate, !GameDay.contains(runDate, for: client.kind, at: now()) { throw GameDayEnded() }
            if result.timedOut {
                guard attempt < attempts,
                      try await restartClientForRecovery(
                          client,
                          configuration: configuration,
                          message: "\(accountText(account))：\(task.title)执行超时，正在重启\(clientText(client))后重试（\(attempt)/\(attempts - 1)）",
                          account: account,
                          task: task,
                          details: timeoutDetails(timeout: timeout, output: failureDetails)
                      )
                else {
                    throw taskTimeoutIntervention(
                        task: task,
                        account: account,
                        timeout: timeout,
                        details: failureDetails,
                        recoveredBeforeFailure: restartedAccountsByClient[client.id]?.contains(account.id) == true
                    )
                }
                try await switchAccount(
                    account,
                    client: client,
                    configuration: configuration,
                    policy: plan.policy
                )
                continue
            }
            if attempt < attempts {
                emit(
                    .runningTask,
                    "\(accountText(account))：\(task.title)未完成，正在自动重试（\(attempt)/\(attempts - 1)）",
                    0,
                    .info,
                    client: client,
                    account: account,
                    task: task,
                    details: failureDetails
                )
                if try await !portProbe.inspect(client.address).isOpen {
                    try await launch(client, configuredClients: configuration.clients)
                }
                try await switchAccount(
                    account,
                    client: client,
                    configuration: configuration,
                    policy: plan.policy
                )
            }
        }
        return TaskRunOutcome(
            succeeded: false,
            recoveredAfterRetry: false,
            notices: notices,
            failureDetails: failureDetails
        )
    }

    private func taskTimeoutIntervention(
        task: TaskKind,
        account: AccountConfiguration,
        timeout: TimeInterval,
        details: String?,
        recoveredBeforeFailure: Bool
    ) -> ManualInterventionError {
        ManualInterventionError(
            scope: .client,
            reason: "\(accountText(account))：\(task.title)执行超时",
            guidance: recoveredBeforeFailure
                ? "客户端自动重启后仍未恢复，可能停在网络、登录、更新或异常弹窗页面；请手动进入一次主界面"
                : "客户端状态已不可靠；请手动检查网络、登录、更新或异常弹窗",
            details: timeoutDetails(timeout: timeout, output: details),
            attention: .timeout
        )
    }

    private func timeoutDetails(timeout: TimeInterval, output: String?) -> String {
        let limit = if timeout.truncatingRemainder(dividingBy: 60) == 0 {
            "\(Int(timeout / 60)) 分钟"
        } else {
            "\(Int(timeout)) 秒"
        }
        guard let output, !output.isEmpty else { return "超时上限：\(limit)" }
        return "超时上限：\(limit)\n\(output)"
    }

    private func workflowNotices(
        for task: TaskKind,
        command: CommandResult,
        plan: AutomationPlan,
        client: ClientConfiguration,
        account: AccountConfiguration
    ) -> [WorkflowNotice] {
        guard task == .recruit else { return [] }
        let preservedTags = plan.recruit.usesCustomSettings ? plan.recruit.preserveTags : ["支援机械"]
        let recruitment = MAAOutputNoticeParser.recruitmentOutput(
            in: command.combinedOutput, preservedTags: preservedTags, taskSucceeded: command.succeeded
        )
        for result in recruitment.handled {
            let message = result.action == .recruited
                ? "公招发现 \(result.level)★ 组合，MAA 已自动确认招募"
                : "公招标签已由 MAA 刷新（原 \(result.level)★ 组合）"
            emit(.runningTask, "\(accountText(account))：\(message)", 0, .info,
                 client: client, account: account, task: task,
                 details: "识别标签：\(result.tags.joined(separator: "、"))")
        }
        return recruitment.notices.map { notice in
            switch notice {
            case let .highRarity(level, tags, preservedTag):
                let reason = preservedTag.map { "，同时命中保留标签「\($0)」，已跳过该槽位" } ?? ""
                return WorkflowNotice(
                    message: "\(accountText(account))：公招发现 \(level)★ 组合\(reason)，请前往游戏确认",
                    details: "识别标签：\(tags.joined(separator: "、"))",
                    kind: .highRarityRecruit(level: level)
                )
            case let .preservedTag(tag, tags):
                return WorkflowNotice(
                    message: "\(accountText(account))：公招命中保留标签「\(tag)」，已跳过该槽位",
                    details: "识别标签：\(tags.joined(separator: "、"))",
                    kind: .preservedRecruitTag
                )
            case let .specialTag(tag):
                return WorkflowNotice(
                    message: "\(accountText(account))：公招发现特殊标签「\(tag)」，请前往游戏确认",
                    kind: .specialRecruitTag
                )
            }
        }
    }

    private func close(_ client: ClientConfiguration, configuration: AppConfiguration) async throws {
        guard let instance = ownedClients[client.id] else { return }
        emit(.closing, "正在关闭\(clientText(client))", 0, .info, client: client)
        let initial = try await shutdownState(client)
        if initial.portOpen, initial.processRunning, !Task.isCancelled, canCapture(client) {
            let startedAt = ContinuousClock.now
            let result = await runCommand(
                executable: configuration.cliPath,
                arguments: ["closedown", client.kind.maaClientType] + commonArguments(client),
                timeout: timeoutPolicy.shutdown,
                ignoreCancellation: true,
                logContext: "\(clientText(client)) · MAA 退出请求"
            )
            let state = try await waitUntilClosed(client, timeout: shutdownPolicy.maaGracePeriod)
            let request = "退出码 \(result.exitCode)\(result.timedOut ? " · 命令超时" : "")\(result.cancelled ? " · 命令已取消" : "")"
            let details = recordShutdown(client, method: "MAA 退出请求", request: request, startedAt: startedAt, state: state)
            if state.isClosed {
                emitClientClosed(client, details: details)
                return
            }
        } else if initial.isClosed {
            emitClientClosed(client, details: "检查时进程已退出，MaaTools 端口已释放；未发送退出请求。")
            return
        }

        for (force, method, timeout) in [
            (false, "macOS 常规退出", shutdownPolicy.systemGracePeriod),
            (true, "macOS 强制清理", shutdownPolicy.forcedGracePeriod),
        ] {
            let startedAt = ContinuousClock.now
            _ = try await shutdownState(client)
            let accepted = gameController.terminate(client, instance: instance, force: force)
            let state = try await waitUntilClosed(client, timeout: timeout)
            let details = recordShutdown(client, method: method, request: accepted ? "已被系统接受" : "未被系统接受",
                                         startedAt: startedAt, state: state)
            if state.isClosed {
                emitClientClosed(client, details: force
                    ? "客户端未响应常规退出请求，已由 macOS 完成进程清理。\n\(details)"
                    : details)
                return
            }
        }
        throw RuntimeError.portReleaseTimeout(client.address)
    }

    private func recordShutdown(_ client: ClientConfiguration, method: String, request: String,
                                startedAt: ContinuousClock.Instant, state: ClientShutdownState) -> String {
        let elapsed = startedAt.duration(to: .now).components
        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        let details = "退出方式：\(method)\n请求结果：\(request)\n耗时：\(String(format: "%.1f", seconds)) 秒（含退出等待）\n\(state.description)"
        emit(.closing, "\(clientText(client))：\(method)检查完成", 0, .info, client: client, details: details)
        return details
    }

    private func emitClientClosed(_ client: ClientConfiguration, details: String? = nil) {
        ownedClients[client.id] = nil
        emit(
            .closing,
            "\(clientText(client))已关闭，MaaTools 连接已释放",
            0,
            .success,
            client: client,
            details: details
        )
    }

    private func waitUntilClosed(_ client: ClientConfiguration, timeout: TimeInterval) async throws -> ClientShutdownState {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let state = try await shutdownState(client)
            if state.isClosed { return state }
            await cleanupPause(.milliseconds(500))
        }
        return try await shutdownState(client)
    }

    private func shutdownState(_ client: ClientConfiguration) async throws -> ClientShutdownState {
        guard let instance = ownedClients[client.id] else { throw RuntimeError.clientOwnershipLost(client.displayName) }
        let port = try await portProbe.inspect(client.address, observeCancellation: false)
        let processes = gameController.instances(for: client)
        guard processes.allSatisfy({ $0 == instance }) else { throw RuntimeError.clientOwnershipLost(client.displayName) }
        if case let .listening(pids) = port {
            guard pids == [instance.pid] else {
                throw RuntimeError.clientOwnershipLost(client.displayName)
            }
        }
        return .init(processRunning: processes.contains(instance), portOpen: port.isOpen)
    }

    private func appendIntervention(
        _ intervention: ManualInterventionError,
        impact: InterventionImpact,
        visitedSteps: inout Int,
        totalSteps: Int,
        report: inout WorkflowReport,
        client: ClientConfiguration,
        account: AccountConfiguration? = nil
    ) {
        let skipped = impact.skippedSteps
        let message: String
        if intervention.scope == .client {
            let impactDescription = if skipped > 0, impact.accounts > 0 {
                "，已跳过该客户端中 \(impact.accounts) 个账号的 \(skipped) 个待执行任务"
            } else if skipped > 0 {
                "，已跳过该客户端的 \(skipped) 个待执行任务"
            } else {
                ""
            }
            message = "\(clientText(client))不可用\(impactDescription)。触发原因：\(intervention.localizedDescription)"
        } else {
            message = intervention.localizedDescription
        }
        report.skippedSteps += skipped
        report.attentionMessages.append(message)
        visitedSteps += skipped
        emit(
            .attention,
            message,
            Double(visitedSteps) / Double(totalSteps),
            .warning,
            client: client,
            account: account,
            details: intervention.details
        )
    }

    private func manualIntervention(
        for error: Error,
        client: ClientConfiguration,
        account: AccountConfiguration? = nil
    ) -> ManualInterventionError {
        if let intervention = error as? ManualInterventionError { return intervention }
        let reason = error.localizedDescription
        guard let runtimeError = error as? RuntimeError else {
            return .init(
                scope: .client,
                reason: reason,
                guidance: "请手动打开\(clientText(client))并确认已进入主界面"
            )
        }
        switch runtimeError {
        case .accountSelectorMissing:
            return .init(
                scope: .account,
                reason: reason,
                guidance: "请补充唯一账号片段；其他账号仍会继续执行",
                attention: .account
            )
        case .appNotFound:
            return .init(
                scope: .client,
                reason: reason,
                guidance: "请重新选择安装后的游戏应用"
            )
        case .bundleIdentifierMissing, .invalidAddress:
            return .init(
                scope: .client,
                reason: reason,
                guidance: "请修正客户端连接配置"
            )
        case .connectionTimeout:
            return .init(
                scope: .client,
                reason: reason,
                guidance: "游戏可能停在大版本更新、协议确认、登录或维护页面，请手动处理",
                attention: .timeout
            )
        case .launchFailed:
            return .init(
                scope: .client,
                reason: "\(clientText(client))启动失败",
                guidance: "请手动确认所选游戏应用能够正常启动"
            )
        default:
            return .init(
                scope: account == nil ? .client : .account,
                reason: reason,
                guidance: "请手动检查后再运行"
            )
        }
    }

    private func isSafetyCritical(_ error: Error) -> Bool {
        guard let runtimeError = error as? RuntimeError else { return false }
        switch runtimeError {
        case .alreadyRunning, .portOccupied, .portOccupiedByClient, .portReleaseTimeout,
             .clientAlreadyRunning, .clientOwnershipLost, .portProbeFailed, .launchUnconfirmed:
            return true
        default:
            return false
        }
    }

    private func interventionImpact(
        accounts: ArraySlice<AccountConfiguration>,
        excludingSteps: Int = 0,
        plan: AutomationPlan,
        client: ClientConfiguration,
        state: ExecutionState
    ) -> InterventionImpact {
        let unfinishedSteps = accounts.map { account in
            plan.enabledTasks.count { task in
                !state.isResolved(
                    checkpointKey(plan: plan, client: client, account: account, task: task)
                )
            }
        }
        return InterventionImpact(
            accounts: unfinishedSteps.count { $0 > 0 },
            skippedSteps: max(0, unfinishedSteps.reduce(0, +) - excludingSteps)
        )
    }

    private func isCancellation(_ error: Error) -> Bool {
        if case RuntimeError.launchUnconfirmed = error { return false }
        if case RuntimeError.cancelled = error { return true }
        return Task.isCancelled
    }

    private func cleanupPause(_ duration: Duration) async {
        await Task.detached(priority: .utility) {
            try? await Task.sleep(for: duration)
        }.value
    }

    private func attentionSummary(_ messages: [String]) -> String {
        guard let first = messages.first else { return "流程完成" }
        let firstLine = first.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? first
        let concise = String(firstLine.prefix(240))
        let suffix = messages.count > 1 ? "（另有 \(messages.count - 1) 项，详见运行记录）" : ""
        return "需要手动处理：\(concise)\(suffix)"
    }

    private func noticeSummary(plan: AutomationPlan, notices: [WorkflowNotice]) -> String {
        "「\(plan.displayName)」已完成，公招有 \(notices.count) 项结果需要确认"
    }

    private func commonArguments(_ client: ClientConfiguration) -> [String] {
        ["-a", client.address, "-p", safeProfileName(client.profileName), "--batch"]
    }

    private func clientText(_ client: ClientConfiguration) -> String {
        "客户端「\(client.displayName)」"
    }

    private func accountText(_ account: AccountConfiguration) -> String {
        "账号「\(account.displayName)」"
    }

    private func safeProfileName(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let result = value.unicodeScalars.map { allowed.contains($0) ? String($0) : "-" }.joined()
        let trimmed = result.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? "default" : trimmed
    }

    private func runDiagnosticCommand(
        executable: String,
        arguments: [String],
        timeout: TimeInterval,
        context: String,
        startupScreenshotPolicy: StartupScreenshotPolicy? = nil,
        startupUpdateWait: StartupUpdateWait? = nil
    ) async -> CommandResult {
        let root = FileManager.default.temporaryDirectory.appending(path: "automaa-diagnostics-\(UUID())", directoryHint: .isDirectory)
        var preparationFailure: String?
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                   attributes: [.posixPermissions: 0o700])
        } catch {
            preparationFailure = "无法创建本次命令的核心诊断目录，最后执行步骤未确认"
        }
        let start = ContinuousClock.now
        var result = await runCommand(executable: executable, arguments: arguments, timeout: timeout,
            environment: preparationFailure == nil ? ["MAA_STATE_DIR": root.path] : [:],
            startupScreenshotPolicy: startupScreenshotPolicy,
            startupUpdateWait: preparationFailure == nil ? startupUpdateWait : nil, logContext: context)
        let duration = start.duration(to: .now).components
        let elapsed = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
        let startupFailed = startupScreenshotPolicy != nil
            && StartupFailureClassifier.commandOutcome(result: result, output: shortOutput(result)) != .ready
        if result.exitCode != 0 || result.timedOut || result.cancelled || result.stopReason != nil
            || startupFailed || preparationFailure != nil {
            let summary: String
            let output: String
            if let preparationFailure {
                summary = preparationFailure
                output = ""
            } else {
                let secrets = currentSensitiveValues
                let stoppedByTimeout = result.timedOut && !result.cancelled && result.stopReason == nil
                let (evidence, captureFailure, navigationFailed, waitingForUpdate) = await Task.detached(priority: .utility) {
                    let log = MAACoreLog.read(from: root)
                    return (MAACommandDiagnostics(log: log, sensitiveValues: secrets),
                            startupScreenshotPolicy == nil ? nil : SystemCaptureFailure.read(log),
                            startupScreenshotPolicy != nil && StartupNavigationObservation.failedInSettings(log),
                            startupScreenshotPolicy != nil
                                && StartupUpdateObservation.isWaitingForDownload(log, stoppedByTimeout: stoppedByTimeout))
                }.value
                result.captureFailure = captureFailure
                result.startupNavigationFailed = navigationFailed
                result.startupWaitingForUpdate = waitingForUpdate
                summary = evidence.summary
                output = evidence.output
            }
            let reason = if result.cancelled { "已取消" }
                else if result.stopReason == .startupScreenshotFailure { "连续截图失败，提前停止" }
                else if result.timedOut { "执行超时" }
                else if result.exitCode != 0 { "命令退出码：\(result.exitCode)" }
                else if startupFailed { "账号准备未就绪" }
                else { "诊断采集不可用" }
            let metadata = "\(reason) · 耗时 \(String(format: "%.1f", elapsed)) 秒 · 上限 \(Int(result.effectiveTimeout ?? timeout)) 秒"
            result.diagnosticDetails = metadata + "\n" + summary
            if let currentRunID {
                diagnosticLogStore.append(
                    CommandResult(exitCode: result.exitCode,
                        standardOutput: metadata + "\n" + summary + (output.isEmpty ? "" : "\n\n" + output),
                        standardError: "", timedOut: result.timedOut, cancelled: result.cancelled, stopReason: result.stopReason),
                    command: context + " · 核心诊断", runID: currentRunID, sensitiveValues: currentSensitiveValues)
            }
        }
        if preparationFailure == nil {
            do { try FileManager.default.removeItem(at: root) }
            catch {
                let message = "本次命令的临时核心诊断目录未能清理：\(root.path)"
                result.diagnosticDetails = [result.diagnosticDetails, message].compactMap { $0 }.joined(separator: "\n")
                if let currentRunID {
                    diagnosticLogStore.append(.init(exitCode: result.exitCode, standardOutput: message,
                        standardError: "", timedOut: result.timedOut, cancelled: result.cancelled),
                        command: context + " · 诊断清理", runID: currentRunID, sensitiveValues: currentSensitiveValues)
                }
            }
        }
        return result
    }

    private func commandFailureDetails(_ result: CommandResult) -> String {
        [shortOutput(result), result.diagnosticDetails].compactMap { $0 }.joined(separator: "\n")
    }

    private func runCommand(
        executable: String,
        arguments: [String],
        timeout: TimeInterval,
        environment: [String: String] = [:],
        configurationDirectory: URL? = nil,
        ignoreCancellation: Bool = false,
        startupScreenshotPolicy: StartupScreenshotPolicy? = nil,
        startupUpdateWait: StartupUpdateWait? = nil,
        logContext: String? = nil
    ) async -> CommandResult {
        let command = arguments.first(where: { !$0.hasPrefix("-") }) ?? URL(filePath: executable).lastPathComponent
        let result: CommandResult
        do {
            var commandEnvironment = environment
            commandEnvironment["MAA_CONFIG_DIR"] = (configurationDirectory ?? directories.maaConfig).path
            result = try await commandRunner.run(
                executable: executable,
                arguments: arguments,
                environment: commandEnvironment,
                timeout: timeout,
                observeCancellation: !ignoreCancellation,
                startupScreenshotPolicy: startupScreenshotPolicy,
                startupUpdateWait: startupUpdateWait
            )
        } catch {
            result = CommandResult(
                exitCode: -1,
                standardOutput: "",
                standardError: error.localizedDescription,
                timedOut: false,
                cancelled: !ignoreCancellation && Task.isCancelled
            )
        }
        if let currentRunID {
            diagnosticLogStore.append(
                result,
                command: logContext ?? command,
                runID: currentRunID,
                sensitiveValues: currentSensitiveValues
            )
        }
        return result
    }

    private static func defaultResourceProbeExecutable() -> URL {
        let executable = Bundle.main.executableURL
            ?? URL(filePath: CommandLine.arguments.first ?? "AutoMAA")
        return executable.deletingLastPathComponent().appending(path: "AutoMAAResourceProbe")
    }

    private func beginActivity(runID: UUID = UUID(), sensitiveValues: [String] = []) {
        maaDownloadRecoveryMessage = nil
        reportedHistoryWriteError = false
        currentRunID = runID
        currentSensitiveValues = sensitiveValues
        runProgress.reset()
        restartedAccountsByClient = [:]
        ownedClients = [:]
        diagnosticLogStore.begin(runID: runID)
    }

    private func endActivity() {
        ownedClients = [:]
        currentRunID = nil
        currentSensitiveValues = []
    }

    private func shortOutput(_ result: CommandResult, sensitiveValues: [String] = []) -> String {
        let output = SensitiveDataRedactor.redact(
            result.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines),
            sensitiveValues: currentSensitiveValues + sensitiveValues
        )
        if result.timedOut {
            guard !output.isEmpty else { return "执行超时" }
            return "执行超时：\(String(output.suffix(1_480)))"
        }
        guard !output.isEmpty else { return "命令退出码：\(result.exitCode)" }
        return String(output.suffix(1_500))
    }

    private func checkpointKey(
        plan: AutomationPlan,
        client: ClientConfiguration,
        account: AccountConfiguration,
        task: TaskKind
    ) -> String {
        "\(plan.id.uuidString)/\(client.id.uuidString)/\(account.id.uuidString)/\(task.rawValue)"
    }

    private func completedStepCount(plan: AutomationPlan, client: ClientConfiguration, state: ExecutionState) -> Int {
        client.accounts.filter(plan.includes).reduce(0) { count, account in
            count + plan.enabledTasks.filter { task in
                state.isResolved(checkpointKey(plan: plan, client: client, account: account, task: task))
            }.count
        }
    }

    private func emit(
        _ phase: RunnerPhase,
        _ message: String,
        _ proposedProgress: Double,
        _ level: LogLevel,
        startBlocker: WorkflowStartBlocker? = nil,
        client: ClientConfiguration? = nil,
        account: AccountConfiguration? = nil,
        task: TaskKind? = nil,
        details: String? = nil,
        recruitRarity: Int? = nil,
        runSummary: WorkflowRunSummary? = nil,
        updateInformation: MAAUpdateInformation? = nil,
        fightResult: FightResult? = nil,
        executedFightPhases: [FightResult]? = nil,
        carriedForwardFight: Bool? = nil
    ) {
        let normalizedProgress = runProgress.advance(to: proposedProgress)
        let message = SensitiveDataRedactor.redact(message, sensitiveValues: currentSensitiveValues)
        let details = details.map { SensitiveDataRedactor.redact($0, sensitiveValues: currentSensitiveValues) }
        let log = LogEntry(
            timestamp: now(),
            level: level,
            message: message,
            details: details,
            runID: currentRunID,
            phase: phase,
            startBlocker: startBlocker,
            carriedForwardFight: carriedForwardFight,
            progress: normalizedProgress,
            planID: currentPlanID,
            clientID: client?.id,
            accountID: account?.id,
            task: task,
            recruitRarity: recruitRarity,
            runSummary: runSummary,
            updateInformation: updateInformation,
            fightResult: fightResult.map { SensitiveDataRedactor.redact($0, sensitiveValues: currentSensitiveValues) },
            executedFightPhases: executedFightPhases?.map { SensitiveDataRedactor.redact($0, sensitiveValues: currentSensitiveValues) },
            roundID: currentRoundID
        )
        var event = RunnerEvent(phase: phase, message: message, progress: normalizedProgress, log: log)
        do {
            try historyStore.append(log)
            reportedHistoryWriteError = false
        } catch {
            if !reportedHistoryWriteError {
                let details = SensitiveDataRedactor.redact(error.localizedDescription, sensitiveValues: currentSensitiveValues)
                event.historyWriteError = "运行记录写入失败：\(details)"
                Logger(subsystem: "AutoMAA", category: "History").error("运行记录写入失败：\(details, privacy: .private)")
                reportedHistoryWriteError = true
            }
        }
        eventSink(event)
    }
}
