import AutoMAAKit
import SwiftUI

extension LogEntry {
    var activityAccountID: ActivityAccountID? {
        accountID.map { .init(client: clientID, account: $0) }
    }
}

struct ActivityRunProgress {
    struct Step: Identifiable {
        let task: TaskKind
        let status: PlanTaskStatus
        let entryID: UUID?
        var id: TaskKind { task }
    }

    struct Account: Identifiable {
        let id: ActivityAccountID
        let name: String
        let context: String
        let steps: [Step]
        let hasIssue: Bool
    }

    let accounts: [Account]
    let current: ActivityAccountID?
    let isLive: Bool

    init(history session: ActivitySession, clients: [ClientConfiguration]) {
        current = nil
        isLive = false
        let summary = ActivityResultSummary(session: session)
        let events = Dictionary(grouping: session.entries, by: \.activityAccountID)
        accounts = summary.accounts.enumerated().map { index, group in
            let client = clients.first { $0.id == group.id.client }
            let account = client?.accounts.first { $0.id == group.id.account }
            let name = account?.displayName ?? "历史账号 \(index + 1)"
            let context = [client?.displayName, name].compactMap { $0 }.joined(separator: " · ")
            // The plan may have been edited or removed. Replay only tasks evidenced by this session.
            var recorded: [TaskKind: Step] = [:]
            for entry in group.outcomes {
                guard let task = entry.task else { continue }
                let status: PlanTaskStatus
                if entry.isCarriedForwardFight || entry.fightResult?.status == .unconfirmed {
                    status = .attention
                } else if entry.level == .error || entry.fightResult?.status == .failed {
                    status = .failure
                } else if entry.level == .warning || entry.fightResult?.reason == .navigationUnavailable {
                    status = .attention
                } else if entry.fightResult?.status == .manuallyHandled || entry.fightResult?.status == .unnecessary {
                    status = .skipped
                } else {
                    status = entry.isHandledTaskOutcome ? .success : .none
                }
                recorded[task] = Step(task: task, status: status, entryID: entry.id)
            }
            for item in group.supplementalTasks {
                guard let task = item.entry.task else { continue }
                recorded[task] = Step(task: task, status: item.kind == .skipped ? .skipped : .none, entryID: item.id)
            }
            var seen: Set<TaskKind> = []
            let steps = (events[group.id] ?? []).compactMap { entry -> Step? in
                guard let task = entry.task, seen.insert(task).inserted else { return nil }
                return recorded[task] ?? Step(task: task, status: entry.level == .warning ? .attention : .none, entryID: entry.id)
            }
            let issue = summary.eventsByAccount[group.id] != nil || steps.contains { $0.status == .none }
            return Account(id: group.id, name: name, context: context, steps: steps, hasIssue: issue)
        }
    }

    init(plan: AutomationPlan, clients: [ClientConfiguration], statuses: PlanTaskStatusSnapshot, entries: [LogEntry]) {
        isLive = true
        let scope = PlanAccountScope(plan: plan, clients: clients)
        let events = Dictionary(grouping: entries, by: \.activityAccountID)
        let byAccount = Dictionary(grouping: statuses.taskOrder.flatMap { statuses.accounts(for: $0) }) {
            ActivityAccountID(client: $0.step.clientID, account: $0.step.accountID)
        }
        accounts = scope.targets.map { target in
            let steps = (byAccount[target.id] ?? []).map { item in
                let task = item.step.task
                let event = events[target.id]?.last { $0.task == task }
                return Step(task: task, status: item.status, entryID: event?.id)
            }
            let issue = steps.contains { $0.status == .failure || $0.status == .attention }
            return Account(id: target.id, name: target.name, context: "\(target.clientName) · \(target.name)",
                           steps: steps, hasIssue: issue)
        }
        current = entries.last?.activityAccountID
    }

    func filter(_ id: ActivityAccountID?) -> ActivityAccountID? {
        guard accounts.count > 1, let id, accounts.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    func entries(_ entries: [LogEntry], for id: ActivityAccountID?) -> [LogEntry] {
        guard let id = filter(id) else { return entries }
        return entries.filter { $0.activityAccountID == id }
    }
}

struct ActivityProgressHeader: View {
    @EnvironmentObject private var model: AppModel
    let progress: ActivityRunProgress
    let sessionID: String?
    private var selected: ActivityAccountID? { progress.filter(model.activityAccountFilter) }

    var body: some View {
        let accounts = progress.accounts
        let focused = accounts.count == 1 ? accounts.first : accounts.first { $0.id == (selected ?? progress.current) }
        if !accounts.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    if accounts.count > 1 {
                        Button("全部") { model.activityAccountFilter = nil }
                            .buttonStyle(.plain)
                            .foregroundStyle(selected == nil ? Color.maaAccent : .secondary)
                            .accessibilityAddTraits(selected == nil ? .isSelected : [])
                            .help("查看全部账号和整次运行")
                        Divider().frame(height: 16)
                    }
                    ScrollViewReader { reader in
                        ScrollView(.horizontal) {
                            HStack(spacing: 10) {
                                ForEach(accounts) { account in
                                    let active = account.id == focused?.id
                                    if accounts.count == 1 {
                                        accountLabel(account, active: true)
                                    } else {
                                        Button { model.activityAccountFilter = account.id } label: {
                                            accountLabel(account, active: active)
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityAddTraits(account.id == selected ? .isSelected : [])
                                        .help(account.context + (account.hasIssue ? " · 需要留意" : ""))
                                        .id(account.id)
                                    }
                                }
                            }.padding(.vertical, 2)
                        }
                        .scrollIndicators(.hidden)
                        .onChange(of: focused?.id, initial: true) { _, id in
                            if let id { reader.scrollTo(id, anchor: .center) }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                if let focused, !focused.steps.isEmpty {
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(focused.steps) { step in
                            let symbol = step.status.progressSymbol(live: progress.isLive)
                            let description = step.task.title + " · " + symbol.title
                            Button {
                                if let sessionID, let entryID = step.entryID {
                                    model.showActivityLog(sessionID: sessionID, entryID: entryID)
                                }
                            } label: {
                                VStack(spacing: 4) {
                                    HStack(spacing: 4) {
                                        line(hidden: step.id == focused.steps.first?.id)
                                        Image(systemName: symbol.image)
                                            .font(.system(size: 16, weight: .medium))
                                            .foregroundStyle(symbol.color)
                                            .frame(width: 18, height: 18)
                                        line(hidden: step.id == focused.steps.last?.id)
                                    }
                                    Text(step.task.title).font(.caption).lineLimit(1).minimumScaleFactor(0.85)
                                }
                                .frame(maxWidth: .infinity)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(step.entryID == nil || sessionID == nil)
                            .accessibilityLabel(description)
                            .help(description + (step.entryID == nil ? "" : " · 查看日志"))
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .padding(.top, 5)
            .font(.callout)
        }
    }

    private func line(hidden: Bool) -> some View {
        Rectangle().fill(.quaternary).frame(height: 1).opacity(hidden ? 0 : 1)
    }

    private func accountLabel(_ account: ActivityRunProgress.Account, active: Bool) -> some View {
        let duplicate = progress.accounts.contains { $0.id != account.id && $0.name == account.name }
        let label = duplicate ? account.context : account.name
        return HStack(spacing: 5) {
            AccountMonogram(name: account.name, isSelected: active)
            Text(label).lineLimit(1).frame(maxWidth: 150)
                .fontWeight(active ? .semibold : .regular)
                .foregroundStyle(active ? Color.maaAccent : .primary)
            if account.id == progress.current {
                Image(systemName: "play.fill").font(.caption2).foregroundStyle(Color.maaAccent)
            } else if account.hasIssue {
                Image(systemName: "exclamationmark.circle.fill").font(.caption).foregroundStyle(.orange)
                    .accessibilityLabel("需要留意")
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(account.context + (account.id == progress.current ? "，当前运行" : account.hasIssue ? "，需要留意" : ""))
    }
}

private extension PlanTaskStatus {
    func progressSymbol(live: Bool) -> (image: String, title: String, color: Color) {
        switch self {
        case .none: live ? ("circle", "等待中", .secondary) : ("questionmark.circle", "未记录结果", .orange)
        case .running: ("play.circle.fill", "进行中", .maaAccent)
        case .success: ("checkmark.circle.fill", "已完成", .green)
        case .partial: ("circle.lefthalf.filled", "部分完成", .orange)
        case .skipped: ("arrow.right.circle", "已跳过", .secondary)
        case .failure: ("xmark.circle.fill", "失败", .red)
        case .cancelled: ("slash.circle", "已停止", .secondary)
        case .attention: ("exclamationmark.circle.fill", "需留意", .orange)
        }
    }
}
