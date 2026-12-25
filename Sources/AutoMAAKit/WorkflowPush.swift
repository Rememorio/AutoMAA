import Foundation
import OSLog

public enum PushEvent: String, CaseIterable, Codable, Sendable {
    case started, completed, failure, attention, recruitment

    public static let defaults: Set<Self> = [.completed, .failure, .attention, .recruitment]
}

struct PushMessage: Codable, Equatable, Sendable {
    enum Tone: String, Codable { case info, success, warning, failure }
    enum Body: Codable, Equatable, Sendable {
        case text(String)
        case report(Report)
    }

    struct Report: Codable, Equatable, Sendable {
        let overview: String
        let details: [String]
        let finishedAt: Date
        var accounts: [RunReport.Account] = []
        var omitted = 0
    }

    let tone: Tone
    let title: String
    let body: Body
    let footer: String

    static let test = PushMessage(tone: .info, title: "推送测试", body: .text("机器人已收到 AutoMAA 的测试消息。"),
                                  footer: "这是一条测试消息，未启动任何任务。")
}

struct PushComposer {
    let events: Set<PushEvent>
    private let source: String
    private let schedule: PlanSchedule
    private let labels: [Int: String]
    private var startedAt: Date?

    init(events: Set<PushEvent>, plan: AutomationPlan, planNumber: Int, scheduled: Bool, servers: [ClientKind]) {
        self.events = events
        source = "方案 \(planNumber) · " + (scheduled ? "定时运行" : "手动运行")
        schedule = plan.schedule
        labels = Self.accountLabels(servers)
    }

    // Number the whole plan before filtering retries or putting accounts with alerts first.
    private static func accountLabels(_ servers: [ClientKind]) -> [Int: String] {
        let groups = Dictionary(grouping: servers.indices) { servers[$0] }
        let numerals = Array("①②③④⑤⑥⑦⑧⑨⑩⑪⑫⑬⑭⑮⑯⑰⑱⑲⑳")
        var labels: [Int: String] = [:]
        for (server, indices) in groups {
            let name = switch server {
            case .official: "官服"
            case .bilibili: "B服"
            default: server.title
            }
            for (offset, index) in indices.enumerated() {
                let ordinal = offset < numerals.count ? String(numerals[offset]) : "(\(offset + 1))"
                labels[index + 1] = indices.count > 1 ? "\(name) \(ordinal)" : name
            }
        }
        return labels
    }

    mutating func message(for signal: WorkflowSignal) -> PushMessage? {
        switch signal {
        case let .started(_, at, count):
            startedAt = at
            guard events.contains(.started) else { return nil }
            return .init(tone: .info, title: "开始运行", body: .text("共 \(count) 个账号"),
                         footer: "\(source) · \(time(at))")
        case let .recruitment(account, level, count):
            guard events.contains(.recruitment) else { return nil }
            let title = level.map { "公招发现 \($0)★ 组合" } ?? "公招需要确认"
            let label = labels[account] ?? "账号 \(account)"
            return .init(tone: .warning, title: title,
                         body: .text("\(label) · \(count) 项招募结果待确认\n请在游戏中查看保留的招募位。"),
                         footer: source)
        case let .finished(digest):
            return summary(digest)
        }
    }

    private func summary(_ digest: RunDigest) -> PushMessage? {
        let attention = digest.needsAttention && events.contains(.attention)
        let title: String
        let tone: PushMessage.Tone
        switch digest.outcome {
        case .stopped:
            return nil
        case .completed:
            guard events.contains(.completed) else { return nil }
            title = "运行完成"
            tone = .success
        case .partial, .failed:
            guard events.contains(.failure) || attention else { return nil }
            title = digest.blocker?.title ?? (digest.outcome == .failed ? "运行中止" : "部分完成")
            tone = digest.outcome == .failed ? .failure : .warning
        }

        let report = RunReport(digest.accounts, at: digest.finishedAt, notificationLabels: labels)
        var overview: [String] = []
        if digest.accounts.count > 1 { overview.append("\(digest.accounts.count) 个账号") }
        if let steps = digest.steps, steps.totalSteps > 0 {
            overview.append(steps.completedSteps == steps.totalSteps && steps.pendingWeeklyAnnihilation == 0
                ? "\(steps.completedSteps)/\(steps.totalSteps) 步骤完成" : steps.completionDescription)
        }
        if let start = startedAt {
            let seconds = max(0, Int(digest.finishedAt.timeIntervalSince(start)))
            overview.append(seconds < 60 ? "耗时 \(seconds) 秒" : "耗时 \(seconds / 60) 分钟")
        }

        var details: [String] = []
        if report.carried > 0 { details.append("\(report.carried) 个账号此前已处理") }
        if !report.commonTasks.isEmpty { details.append(report.commonTasks.joined(separator: "、") + "均已完成") }
        if digest.outcome != .completed { details.append("请在 Mac 的「运行记录」中查看详情。") }

        var body = PushMessage.Report(overview: overview.joined(separator: " · "), details: details, finishedAt: digest.finishedAt)
        // Leave room for the summary, the Runner envelope and the channel's formatting.
        let encoder = JSONEncoder()
        var remaining = 12_000
        for account in report.accounts.prefix(30) {
            guard let size = try? encoder.encode(account).count, size <= remaining else { break }
            remaining -= size
            body.accounts.append(account)
        }
        body.omitted = report.accounts.count - body.accounts.count

        var footer = "\(source) · \(time(digest.finishedAt)) 结束"
        if let next = PlanScheduleFormatter.nextRunLabel(schedule, after: digest.finishedAt) {
            footer += " · 下次计划 \(next)"
        }
        return .init(tone: tone, title: title, body: .report(body), footer: footer)
    }

    private func time(_ date: Date) -> String {
        date.formatted(.dateTime.hour().minute())
    }
}

/// Each destination has its own ordered queue. Network and Keychain work never run in the callback.
@MainActor
public final class WorkflowPush {
    private let queues: [PushQueue]

    public convenience init?(configuration: AppConfiguration, planID: UUID, scheduled: Bool,
                             directories: AppDirectories, runner: URL) {
        self.init(configuration: configuration, planID: planID, scheduled: scheduled,
                  directories: directories, providers: PushProvider.all) { provider, id in
            PushService(provider: provider, runner: runner, credentialID: id)
        }
    }

    init?(configuration: AppConfiguration, planID: UUID, scheduled: Bool, directories: AppDirectories,
          providers: [PushProvider], channel: (PushProvider, UUID) -> any NotificationChannel) {
        guard let index = configuration.plans.firstIndex(where: { $0.id == planID }) else { return nil }
        let servers = configuration.targets(of: configuration.plans[index]).map(\.client.kind)
        queues = providers.compactMap { provider in
            guard let settings = configuration.notifications[provider], settings.enabled,
                  !settings.events.isEmpty else { return nil }
            let composer = PushComposer(events: settings.events, plan: configuration.plans[index],
                                        planNumber: index + 1, scheduled: scheduled, servers: servers)
            return PushQueue(provider: provider, settings: settings, directories: directories,
                             channel: channel(provider, settings.credentialID), composer: composer)
        }
        if queues.isEmpty { return nil }
    }

    public func receive(_ signal: WorkflowSignal) {
        for queue in queues { queue.receive(signal) }
    }

    public func finish() async {
        let workers = queues.map { $0.finish() }
        // One exit deadline for the entire run, regardless of channel count.
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            for worker in workers { worker.cancel() }
        }
        for worker in workers { await worker.value }
        timeout.cancel()
    }
}

@MainActor
private final class PushQueue {
    private var composer: PushComposer
    private let queue: AsyncStream<PushMessage>.Continuation
    private let worker: Task<Void, Never>

    init(provider: PushProvider, settings: PushSettings, directories: AppDirectories,
         channel: any NotificationChannel, composer: PushComposer) {
        self.composer = composer
        let (stream, queue) = AsyncStream.makeStream(of: PushMessage.self)
        self.queue = queue
        worker = Task.detached(priority: .utility) {
            for await message in stream {
                // A user may have disabled or replaced a destination while this run was active.
                guard !Task.isCancelled,
                      (try? ConfigurationStore(directories: directories).readExisting().notifications[provider]) == settings
                else { return }
                let failure: PushError?
                do {
                    try await channel.send(message)
                    failure = nil
                } catch {
                    failure = Task.isCancelled ? .timeout : error as? PushError ?? .unavailable
                }
                let delivery = PushDelivery(credentialID: settings.credentialID, date: Date(), failure: failure)
                do { try delivery.record(in: directories, provider: provider) }
                catch { Logger(subsystem: "AutoMAA", category: "Push").error("无法保存推送结果") }
                if Task.isCancelled { return }
            }
        }
    }

    deinit { queue.finish() }

    func receive(_ signal: WorkflowSignal) {
        if let message = composer.message(for: signal) { queue.yield(message) }
    }

    func finish() -> Task<Void, Never> {
        queue.finish()
        return worker
    }
}
