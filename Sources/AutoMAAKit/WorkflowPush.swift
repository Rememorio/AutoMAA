import Foundation
import OSLog

public enum PushEvent: String, CaseIterable, Codable, Sendable {
    case started, completed, failure, attention, recruitment

    public static let defaults: Set<Self> = [.completed, .failure, .attention, .recruitment]
}

struct PushMessage: Codable, Equatable, Sendable {
    enum Tone: String, Codable { case info, success, warning, failure }
    let tone: Tone
    let title: String
    let lines: [String]
    let footer: String

    static let test = PushMessage(tone: .info, title: "推送测试", lines: ["机器人已收到 AutoMAA 的测试消息。"],
                                  footer: "这是一条测试消息，未启动任何任务。")
}

struct PushComposer {
    let events: Set<PushEvent>
    let source: String
    let schedule: PlanSchedule
    private var startedAt: Date?

    init(events: Set<PushEvent>, plan: AutomationPlan, planNumber: Int, scheduled: Bool) {
        self.events = events
        source = "方案 \(planNumber) · " + (scheduled ? "定时运行" : "手动运行")
        schedule = plan.schedule
    }

    mutating func message(for signal: WorkflowSignal) -> PushMessage? {
        switch signal {
        case let .started(_, at, count):
            startedAt = at
            guard events.contains(.started) else { return nil }
            return .init(tone: .info, title: "开始运行", lines: ["共 \(count) 个账号"],
                         footer: "\(source) · \(time(at))")
        case let .recruitment(account, level, count):
            guard events.contains(.recruitment) else { return nil }
            let title = level.map { "公招发现 \($0)★ 组合" } ?? "公招需要确认"
            return .init(tone: .warning, title: title,
                         lines: ["账号 \(account) · \(count) 项招募结果待确认", "请在游戏中查看保留的招募位。"],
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

        var lines: [String] = []
        if let steps = digest.steps { lines.append(steps.completionDescription) }
        let rows = digest.accounts.enumerated().map { index, account in
            "账号 \(index + 1)　\(account.resolved)/\(account.total) 已处理" + account.detail
        }
        lines.append(contentsOf: rows.prefix(30))
        if rows.count > 30 { lines.append("另有 \(rows.count - 30) 个账号，详见运行记录。") }
        if digest.outcome != .completed {
            lines.append("请在 Mac 的运行记录中查看原因。")
        }
        var footer = source
        if let start = startedAt {
            let seconds = max(0, Int(digest.finishedAt.timeIntervalSince(start)))
            footer += " · 耗时 " + (seconds < 60 ? "\(seconds) 秒" : "\(seconds / 60) 分 \(seconds % 60) 秒")
        }
        if let next = PlanScheduleFormatter.nextRunLabel(schedule, after: digest.finishedAt) {
            footer += " · 下次计划 \(next)"
        }
        return .init(tone: tone, title: title, lines: lines, footer: footer)
    }

    private func time(_ date: Date) -> String {
        date.formatted(.dateTime.hour().minute())
    }
}

private extension RunDigest.Account {
    var detail: String {
        switch attention {
        case .update: " · 请检查游戏更新"
        case .login: " · 请检查登录状态"
        case .maintenance: " · 可能正在维护"
        case .account: " · 请检查账号匹配"
        case .screenCapture: " · 缺少录屏权限"
        case .timeout: " · 执行超时"
        case .client: " · 请检查客户端"
        case nil:
            if unconfirmed { " · 作战待确认" }
            else if failed { " · 有步骤失败" }
            else { "" }
        }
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
        queues = providers.compactMap { provider in
            guard let settings = configuration.notifications[provider], settings.enabled,
                  !settings.events.isEmpty else { return nil }
            let composer = PushComposer(events: settings.events, plan: configuration.plans[index],
                                        planNumber: index + 1, scheduled: scheduled)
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
