import Foundation

/// The same bounded, non-identifying account facts drive both delivery and paired history.
struct RunReport: Encodable, Sendable {
    struct Sanity: Codable, Equatable, Sendable {
        let current: Int
        let maximum: Int
        let fullAt: Date
    }

    struct Account: Codable, Equatable, Sendable {
        let number: Int
        let server: String
        let resolved: Int
        let total: Int
        let alerts: [String]
        let tasks: [String]
        let battles: [String]
        let drops: [FightDrops.Highlight]
        let sanity: Sanity?
    }

    let carried: Int
    let commonTasks: [String]
    let accounts: [Account]

    init(_ input: [RunDigest.Account], at date: Date, sensitiveValues: [String] = [],
         notificationLabels: [Int: String]? = nil) {
        let pending = input.filter(\.needsReview)
        let active = input.filter { !$0.needsReview && (!$0.battles.isEmpty || !$0.completed.isEmpty) }
        carried = input.count - active.count - pending.count
        let rows = pending + active
        let common = rows.count > 1 ? rows.dropFirst().reduce(rows.first?.completed ?? []) { tasks, account in
            tasks.filter(account.completed.contains)
        } : []
        commonTasks = common.map(\.title)
        accounts = rows.map { row in
            let sanity = row.sanity.flatMap { reading in
                reading.estimate(at: date).map { Sanity(current: $0.current, maximum: reading.maximum, fullAt: $0.fullAt) }
            }
            let server = notificationLabels?[row.number] ?? row.client.title
            let compact = notificationLabels != nil && !row.unconfirmed && !row.failures.contains(.fight)
            return Account(number: row.number, server: server, resolved: row.resolved, total: row.total,
                           alerts: row.alerts, tasks: row.completed.filter { !common.contains($0) }.map(\.title),
                           battles: row.battles.map { $0.summary(sensitiveValues: sensitiveValues, compact: compact) },
                           drops: row.drops.prefix(3).filter { $0.isValid(sensitiveValues: sensitiveValues) }, sanity: sanity)
        }
    }
}

extension RunDigest.Account {
    fileprivate var needsReview: Bool { attention != nil || unconfirmed || !failures.isEmpty || resolved < total }

    var alerts: [String] {
        var lines: [String] = []
        if !failures.isEmpty { lines.append(failures.map(\.title).joined(separator: "、") + "失败") }
        if unconfirmed { lines.append("作战待确认，请核对结算记录") }
        if let attention {
            let action = switch attention {
            case .update: "请检查游戏更新"
            case .login: "请检查登录状态"
            case .maintenance: "可能正在维护"
            case .account: "请检查账号匹配"
            case .screenCapture: "请授予录屏权限"
            case .timeout: "执行超时"
            case .connection: "连接异常，请检查网络和 MaaTools"
            case .client: "请检查游戏客户端"
            }
            lines.append(action)
        }
        if lines.isEmpty && resolved < total { lines.append("尚有任务未执行") }
        return lines
    }
}

private extension RunDigest.Battle {
    func summary(sensitiveValues: [String], compact: Bool) -> String {
        let stage = stage == "剿灭" ? "剿灭" : Self.stageCode(stage, count: count, sensitiveValues: sensitiveValues)
        if count > 0 {
            let result = lowerBound ? "\(stage) 至少 \(count) 次" : "\(stage) × \(count)"
            guard let reason, reason != .timesLimit else { return result }
            if compact && !lowerBound && reason == .insufficientSanity { return result }
            return result + "（" + (reason == .weeklyLimit ? "本周奖励已满" : reason.recordedTitle) + "）"
        }
        return stage + " · " + (reason?.recordedTitle ?? "未确认结算")
    }
}
