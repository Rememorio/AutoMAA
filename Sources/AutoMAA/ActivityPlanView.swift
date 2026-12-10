import AutoMAAKit
import SwiftUI

struct ActivityPlanSnapshot {
    let isCurrent: Bool
    let currentSession: ActivitySession?
    let latestSession: ActivitySession?

    var displayedSession: ActivitySession? { isCurrent ? currentSession : latestSession }

    init(planID: UUID, sessions: [ActivitySession], activePlanID: UUID?, activeRunID: UUID?, isWorkflowRunning: Bool) {
        let current = isWorkflowRunning && activePlanID == planID
        isCurrent = current
        currentSession = current ? sessions.first { session in
            activeRunID != nil && session.runID == activeRunID && session.planID == planID
        } : nil
        latestSession = sessions.filter { session in
            session.planID == planID && !(current && activeRunID != nil && session.runID == activeRunID)
        }.max { $0.startedAt < $1.startedAt }
    }
}

struct ActivityTaskRecordDetail: View {
    @EnvironmentObject private var model: AppModel
    let target: PlanTaskRecordTarget
    let sessions: [ActivitySession]

    var body: some View {
        let plan = model.configuration.plans.first { $0.id == target.planID }
        let round = model.executionState.currentRound(for: target.planID)
        let current = plan != nil && round?.id == target.roundID
        let snapshot = current ? plan.map(taskStatuses) : nil
        let progress = current && snapshot?.isPreparingRound == false ? continuation : nil
        let accounts = progress != nil ? snapshot?.accounts(for: target.task) ?? [] : []
        let recovery = Dictionary((progress?.fightRecoveryItems ?? []).map { ($0.step, $0) }, uniquingKeysWith: { first, _ in first })
        let pending = Dictionary((progress?.pendingItems ?? []).map { ($0.step, $0) }, uniquingKeysWith: { first, _ in first })
        let weekly = recovery.compactMapValues { $0.isWeeklyResult ? $0.weeklyAttempt : nil }
        let evidence = ActivityTaskRecordEvidence(target: target, sessions: sessions, weeklyAttempts: weekly)
        let rows = recordRows(accounts: accounts, evidence: evidence, recovery: recovery, pending: pending)
        let date = current ? round?.startedAt ?? evidence.startedAt : evidence.startedAt

        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Text(target.task.title).font(.headline).accessibilityAddTraits(.isHeader)
                Text([plan?.displayName ?? "已移除的方案", date.map { $0.formatted(date: .abbreviated, time: .shortened) }]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if rows.isEmpty {
                        Text("这轮没有这项任务的账号记录").font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(rows, id: \.step) { row in
                        accountRow(row).padding(.vertical, 8)
                        if row.step != rows.last?.step { Divider() }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.vertical, 8)
            }
        }
    }

    private func taskStatuses(_ plan: AutomationPlan) -> PlanTaskStatusSnapshot {
        guard target.roundID == nil else { return model.taskStatuses(for: plan) }
        return PlanTaskStatusSnapshot(plan: plan, clients: model.configuration.clients, state: model.executionState,
            entries: [], weeklyAnnihilation: model.weeklyAnnihilation, now: model.currentDate)
    }

    private var continuation: PlanContinuation {
        guard target.roundID == nil else { return model.continuation(for: target.planID, roundID: target.roundID) }
        return PlanContinuation(configuration: model.configuration, planID: target.planID, state: model.executionState,
            history: [], weeklyAnnihilation: model.weeklyAnnihilation, stageMemory: model.fightStageMemory, now: model.currentDate)
    }

    private struct Row {
        let step: WorkflowStep
        let account: PlanTaskStatusSnapshot.Account?
        let event: ActivityTaskRecordEvidence.Event?
        var weeklyEvent: ActivityTaskRecordEvidence.Event?
        let recovery: FightRecoveryItem?
        let pending: PendingWorkflowItem?
        var showsWeeklyIssue: Bool { recovery?.isWeeklyResult == true && recovery?.weeklyAttempt != nil }
        var order: Int {
            if let account, !account.expired || account.status == .running || recovery?.canConfirmWeeklyCompletion == true {
                return account.displayOrder(recovery: recovery, pending: pending)
            }
            return event?.entry.isHandledTaskOutcome == true ? 4 : 2
        }
    }

    private func recordRows(accounts: [PlanTaskStatusSnapshot.Account], evidence: ActivityTaskRecordEvidence,
                            recovery: [WorkflowStep: FightRecoveryItem], pending: [WorkflowStep: PendingWorkflowItem]) -> [Row] {
        var included = Set<WorkflowStep>()
        var rows = accounts.compactMap { account -> Row? in
            let step = account.step
            let item = recovery[step]
            let event = evidence.events[step]
            if account.expired && account.status != .running && item?.canConfirmWeeklyCompletion != true && event == nil { return nil }
            included.insert(step)
            return Row(step: step, account: account, event: event, weeklyEvent: evidence.weeklyEvents[step],
                       recovery: item, pending: pending[step])
        }
        for (step, event) in evidence.events.sorted(by: { $0.key.key < $1.key.key }) where !included.contains(step) {
            rows.append(Row(step: step, account: nil, event: event, recovery: nil, pending: nil))
        }
        return rows.sorted {
            if $0.step == target.focusedStep { return $1.step != target.focusedStep }
            if $1.step == target.focusedStep { return false }
            return $0.order < $1.order
        }
    }

    private func accountRow(_ row: Row) -> some View {
        let account = row.account
        let name = row.event.flatMap { ActivityRecordPresentation.accountName($0.entry, clients: model.configuration.clients) }
            ?? model.pendingWorkContext(row.step)
        let current = account?.expired == false || account?.status == .running
        let weekly = row.showsWeeklyIssue && account?.status != .running
        let status = current ? account?.label(recovery: row.recovery, pending: row.pending)
            : weekly ? row.recovery?.title : row.event?.archivedStatus
        let logEvent = weekly ? row.weeklyEvent : row.event
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(name).font(.callout.weight(.medium))
                Spacer(minLength: 4)
                if let status {
                    Text(status).font(.caption).foregroundStyle(current ? account?.statusColor(recovery: row.recovery) ?? .secondary : .secondary)
                }
                if let event = logEvent, event.canOpenLog(forCurrentResult: current) {
                    let logTitle = event.isCheckpoint ? "查看\(name)的跳过记录" : "查看\(name)这次运行的日志"
                    Button {
                        model.showActivityLog(sessionID: event.sessionID, entryID: event.entry.id, sourceTask: target)
                    } label: {
                        Image(systemName: "text.magnifyingglass").frame(width: 22, height: 22)
                    }
                    .buttonStyle(.borderless).accessibilityLabel(logTitle).help(logTitle)
                }
            }
            if account?.status != .running {
                if weekly && logEvent == nil {
                    Text("本周剿灭进度由此账号的方案共享，本轮没有对应的剿灭日志。").font(.caption).foregroundStyle(.secondary)
                } else if current, row.event?.isCheckpoint == true {
                    Text("仅保留了续跑时的跳过记录。").font(.caption).foregroundStyle(.secondary)
                } else if current, row.event == nil, account?.status == .success {
                    Text("没有对应的执行日志。").font(.caption).foregroundStyle(.secondary)
                }
                if let item = row.recovery {
                    if current && item.belongsToCurrentDay {
                        FightRecoveryRow(item: item, context: name, showsResumeGuidance: false)
                    } else if item.canConfirmWeeklyCompletion {
                        WeeklyRewardAction(item: item, context: name)
                    }
                } else if current, let pending = row.pending,
                          pending.reason != nil || pending.lastFailure != nil || pending.targets == [.weeklyAnnihilation] {
                    if let detail = pending.detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                } else if !current, let event = row.event, !event.entry.isHandledTaskOutcome {
                    Text(event.entry.exceptionLine.title).font(.caption).foregroundStyle(.secondary)
                }
                if current, let account, (row.recovery != nil || row.pending != nil), !account.settledPhases.isEmpty {
                    Text(account.settledPhases.map { ActivityResultLine($0).title }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                } else if weekly, let event = row.event, !event.isCheckpoint {
                    let regular = (event.entry.executedFightPhases ?? [event.entry.fightResult].compactMap { $0 }).filter {
                        $0.status == .completed && $0.times > 0 && $0.kind != .annihilation && !FightStagePolicy.isAnnihilation($0.stage ?? "")
                    }
                    if !regular.isEmpty {
                        Text(regular.map { ActivityResultLine($0).title }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

extension PlanTaskStatusSnapshot.Account {
    fileprivate func displayOrder(recovery: FightRecoveryItem?, pending: PendingWorkflowItem?) -> Int {
        if recovery?.canConfirmWeeklyCompletion == true || recovery?.result.reason == .missingRegularTarget { return 0 }
        if status == .running { return 1 }
        if recovery != nil || status == .failure || status == .attention { return 2 }
        return pending != nil ? 3 : 4
    }

    fileprivate func statusColor(recovery: FightRecoveryItem?) -> Color {
        if status == .running { return .primary }
        if status == .failure { return ActivityOutcome.failed.color }
        if recovery != nil || status == .attention { return ActivityOutcome.awaitingReview.color }
        return .secondary
    }

    func label(recovery: FightRecoveryItem?, pending: PendingWorkflowItem?) -> String {
        if status == .running { return "正在执行" }
        if let recovery { return recovery.title }
        if expired { return "本轮游戏日已结束" }
        if pending?.targets == [.weeklyAnnihilation] { return "本周剿灭未完成" }
        if fightResult?.status == .manuallyHandled { return "这次已跳过" }
        if pending == nil, let fightResult, fightResult.status == .unnecessary {
            return fightResult.reason?.recordedTitle ?? "无需作战"
        }
        switch status {
        case .running: return "正在执行"
        case .success: return "已完成"
        case .partial: return "部分完成"
        case .skipped: return "这次已跳过"
        case .failure: return "失败"
        case .cancelled: return "已停止"
        case .attention: return "需要处理"
        case .none: return "尚未执行"
        }
    }
}

struct ActivityCurrentRunView: View {
    @EnvironmentObject private var model: AppModel
    var title = "后台运行"
    var navigation: ActivityNavigationRequest?
    @Binding var followsLatest: Bool

    private var session: ActivitySession? {
        guard model.isWorkflowRunning, let runID = model.activeRunID else { return nil }
        return ActivityHistory.sessions(from: model.activityEntries).first {
            $0.runID == runID && !$0.isStandaloneMaintenance && (model.activePlanID == nil || $0.planID == model.activePlanID)
        }
    }

    var body: some View {
        let session = self.session
        let entries = session?.entries ?? []
        let progress = model.configuration.plans.first(where: { $0.id == model.activePlanID }).map { plan in
            ActivityRunProgress(plan: plan, clients: model.configuration.clients,
                                statuses: model.taskStatuses(for: plan), entries: entries)
        }
        let account = progress?.filter(model.activityAccountFilter)
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(title).font(.headline)
                    ActivityOutcomeLabel(outcome: model.liveActivityOutcome).font(.callout)
                }
                if session?.entries.last?.message != model.activeStatusMessage {
                    Text(model.activeStatusMessage)
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                if model.isExternalRunActive, !model.canCancelRun, !model.isCancellingRun {
                    Text(WorkspaceRunControlState(model: model).stopHelp)
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let progress {
                    ActivityProgressHeader(progress: progress, sessionID: session?.id)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.vertical, 10)
            Divider()
            ActivityLiveLog(entries: progress?.entries(entries, for: account) ?? entries,
                            navigation: session?.id == navigation?.sessionID ? navigation : nil,
                            followsLatest: $followsLatest)
                .id(account)
                .id(model.activeRunID)
                .padding(.horizontal, 16).padding(.vertical, 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
