import AutoMAAKit
import Foundation

struct DashboardMetric {
    let title: String
    let value: String
    var detail: String = ""
    var fraction: Double?
}

struct DashboardSanity {
    let metric: DashboardMetric
    let fullAt: Date?
    let observedAt: Date?

    var title: String { metric.title }
    var value: String { metric.value }
    var detail: String { metric.detail }

    init(reading: SanityReading?, at now: Date, calendar: Calendar = .current) {
        guard let reading, SanityReading.isValid(current: reading.current, maximum: reading.maximum),
              reading.observedAt <= now else {
            metric = .init(title: "理智", value: "暂未识别", detail: "等待作战读数")
            fullAt = nil
            observedAt = nil
            return
        }
        observedAt = reading.observedAt
        let elapsed = now.timeIntervalSince(reading.observedAt)
        guard reading.isReliable, elapsed < 24 * 3600 else {
            metric = .init(title: "上次理智", value: "\(reading.current) / \(reading.maximum)",
                           detail: reading.isReliable ? "读数已超过一天" : "后续理智待复核")
            fullAt = nil
            return
        }
        let missing = max(0, reading.maximum - reading.current)
        let full = reading.observedAt.addingTimeInterval(Double(missing) * 360)
        let current = reading.current + min(missing, Int(elapsed / 360))
        let detail = if missing == 0 { "识别时已满" }
            else if full <= now { "预计已回满" }
            else { DashboardScheduleState.scheduled(full).title(relativeTo: now, calendar: calendar) + " 回满" }
        fullAt = full
        metric = .init(title: "预计理智", value: "\(current) / \(reading.maximum)", detail: detail,
                       fraction: min(1, Double(current) / Double(reading.maximum)))
    }
}

struct DashboardAccountRow: Identifiable {
    let id: ActivityAccountID
    let name: String
    let clientName: String
    let sanity: DashboardSanity
    let weekly: WeeklyAnnihilationStatus
}

struct DashboardBoardMetrics {
    let sanity: DashboardMetric
    let weekly: DashboardMetric
    let schedule: DashboardMetric
    let footnote: String?
}

struct DashboardAccounts {
    let rows: [DashboardAccountRow]
    let schedule: DashboardScheduleState
    let date: Date
    let calendar: Calendar

    init(plan: AutomationPlan, clients: [ClientConfiguration], readings: AccountSanityState,
         weekly: WeeklyAnnihilationState, schedule: DashboardScheduleState, at date: Date,
         calendar: Calendar = .current) {
        self.schedule = schedule
        self.date = date
        self.calendar = calendar
        let weeklyPolicy = plan.fight.weeklyAnnihilation
        let scheduledWeeklyFight = plan.enabledTasks.contains(.fight) && weeklyPolicy.enabled
        rows = PlanAccountScope(plan: plan, clients: clients).targets.compactMap { target in
            guard let client = clients.first(where: { $0.id == target.id.client }),
                  let account = client.accounts.first(where: { $0.id == target.id.account }) else { return nil }
            let status = weekly.status(for: .init(enabled: true, startDay: weeklyPolicy.startDay),
                                       client: client, accountID: account.id, at: date)
            let hasWeeklyRecord = status == .completed || status == .unconfirmed
            return DashboardAccountRow(
                id: target.id, name: target.name, clientName: target.clientName,
                sanity: .init(reading: readings.reading(client: client, account: account), at: date, calendar: calendar),
                weekly: scheduledWeeklyFight || hasWeeklyRecord ? status : .disabled
            )
        }
    }

    func metrics(for selected: ActivityAccountID?) -> DashboardBoardMetrics {
        if let row = rows.count == 1 ? rows.first : rows.first(where: { $0.id == selected }) {
            let footnote = row.sanity.observedAt.map {
                "上次识别 " + DashboardScheduleState.scheduled($0).title(relativeTo: date, calendar: calendar)
            }
            let notes = [footnote, scheduleComparison(fullAt: row.sanity.fullAt)].compactMap { $0 }
            return .init(sanity: row.sanity.metric, weekly: weeklyMetric(for: row.weekly), schedule: scheduleMetric,
                         footnote: notes.isEmpty ? nil : notes.joined(separator: " · "))
        }
        let candidates = rows.compactMap { row in row.sanity.fullAt.map { (row, $0) } }
        let earliest = candidates.min { $0.1 < $1.1 }
        let sanity: DashboardMetric
        if let (row, full) = earliest {
            let name = rows.contains { $0.id != row.id && $0.name == row.name }
                ? "\(row.clientName) · \(row.name)" : row.name
            sanity = .init(title: "最早预计回满", value: full <= date ? "预计已满" :
                            DashboardScheduleState.scheduled(full).title(relativeTo: date, calendar: calendar),
                           detail: "\(name) · \(candidates.count)/\(rows.count) 可估算")
        } else {
            sanity = .init(title: "最早预计回满", value: "暂无估算", detail: "等待可用的作战读数")
        }
        let completed = rows.filter { $0.weekly == .completed }.count
        let uncertain = rows.filter { $0.weekly == .unconfirmed }.count
        let weekly: DashboardMetric
        if let first = rows.first, rows.allSatisfy({ $0.weekly == first.weekly && first.weekly != .completed }) {
            weekly = weeklyMetric(for: first.weekly)
        } else {
            weekly = .init(title: "本周剿灭", value: "\(completed) / \(rows.count) 已满",
                           detail: uncertain > 0 ? "\(uncertain) 个账号待确认" : "按账号统计周奖励")
        }
        return .init(sanity: sanity, weekly: weekly, schedule: scheduleMetric,
                     footnote: scheduleComparison(fullAt: earliest?.1))
    }

    private func weeklyMetric(for status: WeeklyAnnihilationStatus) -> DashboardMetric {
        switch status {
        case .disabled: .init(title: "本周剿灭", value: "未启用", detail: "本方案未安排剿灭")
        case .notStarted: .init(title: "本周剿灭", value: "未到开始日", detail: "按方案的每周安排执行")
        case .pending: .init(title: "本周剿灭", value: "尚未记满", detail: "等待确认周奖励已满")
        case .unconfirmed: .init(title: "本周剿灭", value: "待确认", detail: "周奖励进度未知")
        case .completed: .init(title: "本周剿灭", value: "本周已满", detail: "已确认达到周奖励上限")
        }
    }

    private var scheduleMetric: DashboardMetric {
        switch schedule {
        case .unscheduled: .init(title: "下次定时", value: "未设置", detail: "设置方案定时")
        case .needsAttention: .init(title: "下次定时", value: "需检查", detail: "查看方案定时")
        case .synchronizing: .init(title: "下次定时", value: "同步中", detail: "正在同步方案定时")
        case .scheduled: .init(title: "下次定时", value: schedule.title(relativeTo: date, calendar: calendar),
                               detail: "本方案执行时间")
        }
    }

    private func scheduleComparison(fullAt: Date?) -> String? {
        guard let fullAt, case let .scheduled(next) = schedule, fullAt > date, fullAt < next else { return nil }
        let minutes = Int(next.timeIntervalSince(fullAt) / 60)
        guard minutes > 0 else { return nil }
        let hours = minutes / 60
        let duration = hours == 0 ? "\(minutes) 分钟" : "\(hours) 小时" + (minutes % 60 > 0 ? " \(minutes % 60) 分钟" : "")
        return "预计比本方案定时早 \(duration) 回满"
    }
}

extension AppModel {
    func dashboardAccounts(for summary: DashboardPlanSummary, at date: Date) -> DashboardAccounts {
        .init(plan: summary.plan, clients: configuration.clients, readings: accountSanity,
              weekly: weeklyAnnihilation, schedule: summary.schedule, at: date)
    }
}
