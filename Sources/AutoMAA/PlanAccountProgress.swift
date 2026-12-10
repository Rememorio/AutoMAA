import AutoMAAKit
import Foundation

struct PlanAccountScope {
    struct Target {
        let id: ActivityAccountID
        let clientName: String
        let name: String
    }

    let targets: [Target]
    let clientCount: Int

    init(plan: AutomationPlan, clients: [ClientConfiguration]) {
        var seen: Set<ActivityAccountID> = []
        targets = clients.filter(\.enabled).flatMap { client in
            client.accounts.filter(plan.includes).compactMap { account -> Target? in
                let id = ActivityAccountID(client: client.id, account: account.id)
                guard seen.insert(id).inserted else { return nil }
                return Target(id: id, clientName: client.displayName, name: account.displayName)
            }
        }
        clientCount = Set(targets.map(\.id.client)).count
    }

    var planTitle: String {
        guard let first = targets.first else { return "尚未选择账号" }
        return targets.count == 1 ? first.name : "\(targets.count) 个账号"
    }

    var overviewTitle: String {
        guard let first = targets.first else { return planTitle }
        return targets.count == 1 ? "\(first.clientName) · \(first.name)" : "\(clientCount) 个客户端 · \(planTitle)"
    }

    func taskListSummary(schedule: String?) -> String {
        schedule.map { "\(planTitle) · \($0)" } ?? planTitle
    }

    func statusMessage(_ message: String, entry: LogEntry?) -> String {
        guard let entry, entry.message == message, let account = entry.accountID,
              let index = targets.firstIndex(where: { $0.id.client == entry.clientID && $0.id.account == account })
        else { return message }
        let target = targets[index]
        let ordinal = targets.count > 1 ? "（\(index + 1)/\(targets.count)）" : ""
        let context = "\(target.clientName) · \(target.name)\(ordinal)"
        if message.hasPrefix("账号「"), message.contains("」：") {
            return "\(context) · \(entry.accountResultMessage)"
        }
        let label = "账号「\(target.name)」"
        if message == "正在准备\(label)" { return "\(context) · 正在准备" }
        if message.contains(label) { return message.replacingOccurrences(of: label, with: context) }
        return "\(context) · \(message)"
    }
}

/// Transpose the plan's task results without changing the runner's client and account order.
struct PlanAccountProgress {
    struct Row: Identifiable {
        let id: ActivityAccountID
        let outcome: ActivityOutcome?
        let detail: String
        let hasMatchingIssue: Bool
    }

    let rows: [Row]

    init(plan: AutomationPlan, clients: [ClientConfiguration], statuses: PlanTaskStatusSnapshot,
         progress: PlanContinuation, running: Bool, cancelling: Bool, runID: UUID?) {
        let roundID = statuses.isPreparingRound ? nil : progress.roundID
        let tasks = Dictionary(grouping: statuses.taskOrder.flatMap { statuses.accounts(for: $0) }) {
            ActivityAccountID(client: $0.step.clientID, account: $0.step.accountID)
        }
        let pending = progress.taskStepsNeedingAttention
        let latest = running && runID != nil ? statuses.roundEntries.last { $0.runID == runID } : nil
        var lastEvents: [ActivityAccountID: LogEntry] = [:]
        for entry in statuses.roundEntries where roundID != nil && entry.roundID == roundID {
            if let client = entry.clientID, let account = entry.accountID {
                lastEvents[.init(client: client, account: account)] = entry
            }
        }
        var rows: [Row] = []
        var seen: Set<ActivityAccountID> = []
        for client in clients where client.enabled {
            let check = AccountSwitchingCheck(client: client)
            for account in client.accounts where plan.includes(account) {
                let id = ActivityAccountID(client: client.id, account: account.id)
                guard seen.insert(id).inserted else { continue }
                let steps = tasks[id] ?? []
                let last = lastEvents[id]
                let active = latest?.clientID == client.id && latest?.accountID == account.id
                func append(_ outcome: ActivityOutcome?, _ detail: String, matchingIssue: Bool = false) {
                    rows.append(.init(id: id, outcome: outcome, detail: detail, hasMatchingIssue: matchingIssue))
                }
                if active, cancelling {
                    append(.stopping, "正在停止")
                } else if active, latest?.phase == .switchingAccount {
                    append(.running, "正在准备")
                } else if let step = steps.first(where: { $0.status == .running }) {
                    append(.running, step.step.task.title)
                } else if check.multipleAccountsUnsupported || check.duplicateSelectorIDs.contains(account.id) {
                    append(nil, check.multipleAccountsUnsupported ? "不支持切换" : "匹配片段重复", matchingIssue: true)
                } else if check.containingAccounts[account.id] != nil {
                    append(nil, "匹配片段不唯一", matchingIssue: true)
                } else if check.missingSelectorIDs.contains(account.id) {
                    append(nil, "缺少匹配片段", matchingIssue: true)
                } else if statuses.isPreparingRound {
                    append(nil, "等待中")
                } else if let issue = steps.first(where: { $0.status == .failure || $0.status == .attention || pending.contains($0.step) }) {
                    let failed = issue.status == .failure
                    append(failed ? .failed : .awaitingReview, issue.step.task.title + (failed ? "失败" : "需处理"))
                } else if let last, last.phase == .attention {
                    append(.awaitingReview, "需要处理")
                } else if steps.contains(where: { $0.status == .cancelled }) {
                    append(.cancelled, "已停止")
                } else if let first = steps.first, first.expired {
                    append(nil, "游戏日已结束")
                } else if roundID != nil, !steps.isEmpty, steps.allSatisfy({ $0.status == .success || $0.status == .skipped }) {
                    let outcome: ActivityOutcome = steps.contains { $0.status == .skipped } ? .handled : .completed
                    append(outcome, outcome.title)
                } else if steps.contains(where: { $0.status == .success || $0.status == .skipped }) {
                    let count = steps.count { $0.status == .success || $0.status == .skipped }
                    append(.partiallyHandled, "已处理 \(count)/\(steps.count) 项")
                } else {
                    append(nil, running ? "等待中" : roundID == nil ? "尚未运行" : "尚未执行")
                }
            }
        }
        self.rows = rows
    }
}

extension AppModel {
    func accountProgress(for plan: AutomationPlan) -> PlanAccountProgress {
        PlanAccountProgress(plan: plan, clients: configuration.clients, statuses: taskStatuses(for: plan),
                            progress: continuation(for: plan.id), running: isWorkflowRunning && activePlanID == plan.id,
                            cancelling: isCancellingRun, runID: activeRunID)
    }
}
