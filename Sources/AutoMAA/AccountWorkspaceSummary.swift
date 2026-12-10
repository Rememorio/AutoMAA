import AutoMAAKit
import Foundation

extension ActivityOutcome {
    static func accountListIndicator(_ outcome: Self?, hasMatchingIssue: Bool) -> Self? {
        switch outcome {
        case .running, .stopping, .failed, .awaitingReview, .incomplete, .blocked, .unfinished: outcome
        default: hasMatchingIssue ? .awaitingReview : nil
        }
    }
}

struct AccountPlanMembership: Identifiable {
    let plan: AutomationPlan
    let detail: String
    private let isParticipating: Bool
    var id: UUID { plan.id }
    var title: String { plan.displayName }

    init?(plan: AutomationPlan, clientEnabled: Bool, account: AccountConfiguration) {
        guard plan.includesAllEnabledAccounts || plan.accountIDs.contains(account.id) else { return nil }
        self.plan = plan
        isParticipating = clientEnabled && account.enabled
        let pending: String
        switch (clientEnabled, account.enabled) {
        case (true, true):
            detail = plan.includesAllEnabledAccounts ? "自动包含所有已启用账号" : "方案已指定此账号"
            return
        case (false, true): pending = "客户端"
        case (true, false): pending = "账号"
        case (false, false): pending = "客户端和账号"
        }
        detail = plan.includesAllEnabledAccounts ? "启用\(pending)后自动参与" : "方案已指定，启用\(pending)后参与"
    }

    func caption(schedule: DashboardScheduleState, at date: Date) -> String? {
        let condition = isParticipating ? nil : detail
        guard schedule != .unscheduled else { return condition }
        let label = schedule.title(relativeTo: date)
        let timing = if case .scheduled = schedule { "方案下次定时 \(label)" } else { label }
        return [condition, timing].compactMap { $0 }.joined(separator: " · ")
    }
}

struct AccountWorkspaceSummary {
    let memberships: [AccountPlanMembership]
    let stage: String?
    let weeklyStatus: WeeklyAnnihilationStatus
    let recentRuns: [AccountRecentRun]

    init(client: ClientConfiguration, account: AccountConfiguration, plans: [AutomationPlan], at date: Date,
         memory: FightStageMemory, weekly: WeeklyAnnihilationState, entries: [LogEntry], activeRunID: UUID?) {
        memberships = plans.compactMap { AccountPlanMembership(plan: $0, clientEnabled: client.enabled, account: account) }
        stage = memory.stage(clientID: client.id, accountID: account.id)
        let statuses = plans.compactMap { plan -> WeeklyAnnihilationStatus? in
            guard client.enabled, plan.includes(account), plan.fight.enabled, plan.fight.weeklyAnnihilation.enabled else { return nil }
            return weekly.status(for: plan.fight.weeklyAnnihilation, client: client, accountID: account.id, at: date)
        }
        if let first = statuses.first {
            weeklyStatus = statuses.contains(.pending) ? .pending : first
        } else {
            // The shared result can outlive participation in the plans that produced it.
            let recorded = weekly.status(for: .init(enabled: true), client: client, accountID: account.id, at: date)
            weeklyStatus = recorded == .completed || recorded == .unconfirmed ? recorded : .disabled
        }
        let identity = ActivityAccountID(client: client.id, account: account.id)
        recentRuns = Array(ActivityHistory.sessions(from: entries).lazy.compactMap { session -> AccountRecentRun? in
            guard session.planID != nil, activeRunID == nil || session.runID != activeRunID,
                  let summary = ActivityAccountSummary.groups(in: session).first(where: { $0.id == identity }) else { return nil }
            return AccountRecentRun(session: session, account: summary, plans: plans)
        }.prefix(3))
    }
}

struct AccountRecentRun: Identifiable {
    let id: String
    let runID: UUID?
    let entryID: UUID
    let title: String
    let startedAt: Date
    let detail: String
    let issue: ActivityOutcome?

    init(session: ActivitySession, account: ActivityAccountSummary, plans: [AutomationPlan]) {
        id = session.id
        runID = session.runID
        title = ActivityRecordPresentation.title(session, plans: plans)
        startedAt = session.startedAt
        if let entry = account.exceptions.first {
            entryID = entry.id
            let event = ActivityTaskRecordEvidence.Event(sessionID: session.id, entry: entry, isCheckpoint: false)
            detail = [entry.task?.title, event.archivedStatus].compactMap { $0 }.joined(separator: " · ")
            if entry.isCarriedForwardFight || entry.fightResult?.status == .unconfirmed {
                issue = .awaitingReview
            } else {
                issue = entry.level == .error || entry.fightResult?.status == .failed ? .failed : .awaitingReview
            }
        } else if let unfinished = account.supplementalTasks.first(where: { $0.kind == .unfinished }) {
            entryID = unfinished.id
            detail = unfinished.title
            issue = .unfinished
        } else if let handled = account.handledTasks.last {
            entryID = handled.id
            detail = "已处理 \(account.handledTasks.count) 项"
            issue = nil
        } else {
            entryID = account.lastEvent.id
            detail = account.supplementalTasks.isEmpty ? "未记录任务结果" : "本次已跳过"
            issue = account.supplementalTasks.isEmpty ? .unfinished : nil
        }
    }
}
