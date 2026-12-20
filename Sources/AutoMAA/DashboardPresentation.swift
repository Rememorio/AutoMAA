import AutoMAAKit
import Foundation

enum DashboardScheduleState: Equatable {
    case unscheduled
    case synchronizing
    case needsAttention
    case scheduled(Date)

    static func resolve(plan: AutomationPlan, isCurrent: Bool, isInstalled: Bool,
                        isSynchronizing: Bool, now: Date, calendar: Calendar = .current) -> Self {
        if isCurrent, let date = PlanScheduleFormatter.nextRunDate(plan.schedule, after: now, calendar: calendar) {
            return .scheduled(date)
        }
        if plan.schedule.enabled || isInstalled {
            return isSynchronizing ? .synchronizing : .needsAttention
        }
        return .unscheduled
    }

    func title(relativeTo now: Date, calendar: Calendar = .current) -> String {
        switch self {
        case .unscheduled: return "定时未设置"
        case .synchronizing: return "定时同步中"
        case .needsAttention: return "定时需检查"
        case let .scheduled(date):
            let formatter = DateFormatter()
            formatter.locale = .current
            formatter.calendar = calendar
            formatter.timeZone = calendar.timeZone
            formatter.setLocalizedDateFormatFromTemplate("Md")
            let day = calendar.isDate(date, inSameDayAs: now) ? "今天"
                : calendar.date(byAdding: .day, value: 1, to: now).map { calendar.isDate(date, inSameDayAs: $0) } == true
                    ? "明天" : formatter.string(from: date)
            formatter.setLocalizedDateFormatFromTemplate("jmm")
            return "\(day) \(formatter.string(from: date))"
        }
    }

    func overviewTitle(at date: Date) -> String {
        let label = title(relativeTo: date)
        if case .scheduled = self { return "下次定时 · \(label)" }
        return label
    }
}

struct DashboardPlanSummary: Identifiable {
    let plan: AutomationPlan
    let progress: PlanContinuation
    let readiness: PlanReadiness
    let runState: PlanRunState
    let schedule: DashboardScheduleState
    let accounts: PlanAccountScope
    var accountCount: Int { accounts.targets.count }
    var clientCount: Int { accounts.clientCount }

    enum Actions: Equatable {
        case checkConfiguration
        case run(enabled: Bool, resume: PlanResumeTarget?)
    }

    @MainActor func actions(using controls: WorkspaceRunControlState) -> Actions {
        guard controls.planID == id else { return .run(enabled: false, resume: nil) }
        if runState == .configurationIncomplete { return .checkConfiguration }
        let target = controls.resumeTarget
        return .run(enabled: controls.canStart, resume: target?.roundID == progress.resumableRoundID ? target : nil)
    }

    var id: UUID { plan.id }
    var status: DashboardPlanStatus {
        .resolve(runState: runState, progress: progress, readiness: readiness)
    }
    var scope: String {
        guard progress.resumableRoundID != nil, progress.remainingCount > 0 else { return accounts.overviewTitle }
        return "\(accounts.overviewTitle) · 上轮\(progress.remainingSummary)"
    }

    init(plan: AutomationPlan, configuration: AppConfiguration, progress: PlanContinuation,
         readiness: PlanReadiness, runState: PlanRunState, schedule: DashboardScheduleState) {
        self.plan = plan
        self.progress = progress
        self.readiness = readiness
        self.runState = runState
        self.schedule = schedule
        accounts = PlanAccountScope(plan: plan, clients: configuration.clients)
    }
}

struct DashboardRunHighlight {
    enum Kind { case failure, recruitment }

    let kind: Kind
    let entryID: UUID?
    let title: String

    var help: String {
        switch kind {
        case .failure: "查看失败结果 · \(title)"
        case .recruitment: "查看运行结果 · \(title)"
        }
    }

    init?(_ session: ActivitySession, clients: [ClientConfiguration]) {
        guard let run = session.runSummary, run.unconfirmedSteps == 0, run.unexecutedSteps == 0 else { return nil }
        if run.failedSteps == 1, [.partial, .partiallyHandled, .failed].contains(session.outcome) {
            // Use the final outcome for each task so a successful retry clears its earlier error.
            let failures = ActivityAccountSummary.groups(in: session).flatMap(\.outcomes).filter {
                $0.level == .error || $0.fightResult?.status == .failed
            }
            guard failures.count == 1, let entry = failures.first, let task = entry.task,
                  let name = Self.accountName(for: entry, clients: clients) else { return nil }
            kind = .failure
            entryID = entry.id
            title = "\(name) · \(task.title)失败"
            return
        }

        guard let runID = session.runID, session.outcome == .completed,
              session.entries.contains(where: { $0.recruitRarity != nil }) else { return nil }
        let result = ActivityResultSummary(session: session)
        guard result.exceptions.isEmpty, let first = result.notices.first, let rarity = first.recruitRarity,
              result.notices.allSatisfy({
                  $0.runID == runID && $0.phase == .runningTask && $0.task == .recruit && $0.level == .warning
                      && $0.clientID != nil && $0.accountID != nil && ($0.recruitRarity == 5 || $0.recruitRarity == 6)
              }) else { return nil }
        kind = .recruitment
        if result.notices.count == 1 {
            let name = result.accounts.count > 1 ? Self.accountName(for: first, clients: clients) : nil
            entryID = first.id
            title = (name.map { "\($0) · " } ?? "") + "公招发现 \(rarity)★ 组合"
        } else {
            entryID = nil
            title = "\(result.notices.count) 条高星公招提醒"
        }
    }

    private static func accountName(for entry: LogEntry, clients: [ClientConfiguration]) -> String? {
        guard let client = clients.first(where: { $0.id == entry.clientID }),
              let account = client.accounts.first(where: { $0.id == entry.accountID }),
              !client.accounts.contains(where: { $0.id != account.id && $0.displayName == account.displayName })
        else { return nil }
        let ambiguous = clients.contains { other in
            other.id != client.id && other.accounts.contains { $0.displayName == account.displayName }
        }
        let name = ambiguous ? "\(client.displayName) · \(account.displayName)" : account.displayName
        return SensitiveDataRedactor.redact(name, sensitiveValues: clients.flatMap { $0.accounts.map(\.accountSelector) })
    }
}

struct DashboardAttentionItem: Identifiable, Equatable {
    enum Destination: Equatable { case planActivity(UUID), readiness(UUID), schedule(UUID) }
    let id: String
    let title: String
    let detail: String
    let destination: Destination
    var recovery: FightRecoveryItem?

    func inlineRecovery(focusedPlanID: UUID?) -> FightRecoveryItem? {
        guard let recovery else { return nil }
        return recovery.step.planID == focusedPlanID || recovery.canConfirmWeeklyCompletion
            || recovery.result.reason == .missingRegularTarget ? recovery : nil
    }
}

private extension ReadinessIssue {
    var dashboardID: String {
        let owner = if case let .plan(id) = scope { id.uuidString } else { "shared" }
        return "configuration/\(owner)/\(id)"
    }

    var dashboardTitle: String {
        id == "maa-cli-missing" ? "找不到可执行的 maa-cli" : message
    }
}

/// Presentation data keeps the overview scoped to current checkpoints and verified schedules.
struct DashboardSnapshot {
    let plans: [DashboardPlanSummary]
    let focusedPlan: DashboardPlanSummary?
    let focusedBlocker: String?
    let attention: [DashboardAttentionItem]
    let nextOtherSchedule: DashboardPlanSummary?
    let recentRuns: [ActivityHistoryGroup]

    init(plans: [DashboardPlanSummary], currentPlanID: UUID?, activePlanID: UUID?, activeRunID: UUID?,
         isRunning: Bool, hasClients: Bool, entries: [LogEntry]) {
        self.plans = plans
        // An unidentified external run or maintenance never borrows the idle selection.
        focusedPlan = isRunning ? plans.first { $0.id == activePlanID }
            : plans.first { $0.id == currentPlanID } ?? plans.first
        let blocker: ReadinessIssue?
        if !isRunning, hasClients, let focus = focusedPlan, focus.runState == .configurationIncomplete {
            blocker = focus.readiness.directIssues.first { $0.severity == .error } ?? focus.readiness.externalBlockers.first
        } else {
            blocker = nil
        }
        if let blocker, case let .plan(owner) = blocker.scope, owner != focusedPlan?.id,
           let other = plans.first(where: { $0.id == owner }) {
            focusedBlocker = "「\(other.plan.displayName)」：\(blocker.dashboardTitle)"
        } else {
            focusedBlocker = blocker?.dashboardTitle
        }
        let next = plans.compactMap { plan -> (plan: DashboardPlanSummary, date: Date)? in
            guard case let .scheduled(date) = plan.schedule else { return nil }
            return (plan, date)
        }.min { $0.date < $1.date }?.plan
        let inlineScheduleID = hasClients ? focusedPlan?.id : nil
        nextOtherSchedule = next?.id == inlineScheduleID ? nil : next
        let history = ActivityHistory.sessions(from: entries).filter { !(isRunning && activeRunID != nil && $0.runID == activeRunID) }
        recentRuns = Array(ActivityHistoryGroup.groups(history).filter { $0.latest.planID != nil }.prefix(3))
        let onboarding = !hasClients && recentRuns.isEmpty && !isRunning
        attention = Self.attentionItems(plans, focusedID: focusedPlan?.id, isRunning: isRunning).filter { item in
            if onboarding, case .readiness = item.destination { return false }
            if case let .schedule(planID) = item.destination, planID == inlineScheduleID { return false }
            return item.id != blocker?.dashboardID
        }
    }

    private static func attentionItems(_ plans: [DashboardPlanSummary], focusedID: UUID?,
                                       isRunning: Bool) -> [DashboardAttentionItem] {
        var results: [DashboardAttentionItem] = []
        var configuration: [DashboardAttentionItem] = []
        var schedules: [DashboardAttentionItem] = []
        var issueIDs: Set<String> = []
        for summary in plans {
            let progress = summary.progress
            let recovery = progress.fightRecoveryItems
            if !isRunning, summary.runState == .ready || summary.runState == .configurationIncomplete,
               !recovery.isEmpty {
                for item in recovery where item.canConfirmWeeklyCompletion {
                    results.append(.init(id: "reward/\(item.id)", title: item.title, detail: summary.plan.displayName,
                                         destination: .planActivity(summary.id), recovery: item))
                }
                let others = recovery.filter { !$0.canConfirmWeeklyCompletion }
                if !others.isEmpty {
                    results.append(.init(id: "result/\(summary.id)", title: DashboardPlanStatus.recoveryTitle(others),
                        detail: summary.plan.displayName, destination: .planActivity(summary.id),
                        recovery: others.count == 1 ? others[0] : nil))
                }
            } else if !isRunning, summary.id != focusedID, summary.runState == .ready, progress.resumableRoundID != nil {
                results.append(.init(id: "resume/\(summary.id)", title: "还剩 \(progress.remainingCount) 项任务",
                    detail: summary.plan.displayName, destination: .planActivity(summary.id)))
            }
            for issue in summary.readiness.directIssues + summary.readiness.externalBlockers where issue.severity == .error {
                let key = issue.dashboardID
                guard issueIDs.insert(key).inserted else { continue }
                let shared = issue.scope == .shared
                let owner = if case let .plan(id) = issue.scope { plans.first { $0.id == id } ?? summary } else { summary }
                configuration.append(.init(id: key,
                    title: issue.dashboardTitle,
                    detail: shared ? "运行前检查" : owner.plan.displayName,
                    destination: .readiness(owner.id)))
            }
            if summary.schedule == .needsAttention {
                schedules.append(.init(id: "schedule/\(summary.id)", title: "定时需检查",
                    detail: summary.plan.displayName, destination: .schedule(summary.id)))
            }
        }
        return results + configuration + schedules
    }
}

@MainActor
extension AppModel {
    func dashboardSnapshot(at date: Date) -> DashboardSnapshot {
        let summaries = configuration.plans.map { plan in
            DashboardPlanSummary(plan: plan, configuration: configuration,
                progress: continuation(for: plan.id, at: date), readiness: planReadiness(for: plan.id),
                runState: planRunState(planID: plan.id),
                schedule: .resolve(plan: plan, isCurrent: isPlanScheduleCurrent(plan),
                    isInstalled: installedPlanIDs.contains(plan.id), isSynchronizing: isSynchronizingSchedules, now: date))
        }
        return DashboardSnapshot(plans: summaries, currentPlanID: currentPlanID, activePlanID: activePlanID,
            activeRunID: activeRunID, isRunning: isWorkflowRunning,
            hasClients: !configuration.clients.isEmpty, entries: activityEntries)
    }
}
