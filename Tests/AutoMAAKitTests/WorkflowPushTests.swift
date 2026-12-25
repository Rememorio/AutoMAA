import Foundation
import Testing
@testable import AutoMAAKit

@Suite("Workflow push notifications")
struct WorkflowPushTests {
    @Test("disabled, existing and edited settings round-trip without secrets")
    @MainActor
    func configuration() throws {
        var config = AppConfiguration.defaults
        let legacy = try JSONEncoder().encode(config)
        #expect(!String(decoding: legacy, as: UTF8.self).contains("feishu"))
        config = try JSONDecoder().decode(AppConfiguration.self, from: legacy)
        let dirs = AppDirectories(root: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let runner = dirs.root.appending(path: "not-used")
        let planID = config.plans[0].id
        #expect(WorkflowPush(configuration: config, planID: planID, scheduled: true, directories: dirs, runner: runner) == nil)
        config.notifications[.feishu] = PushSettings(enabled: false, events: [.failure])
        let data = try JSONEncoder().encode(config)
        #expect(try JSONDecoder().decode(AppConfiguration.self, from: data) == config)
        #expect(!String(decoding: data, as: UTF8.self).contains("secret"))
        #expect(WorkflowPush(configuration: config, planID: planID, scheduled: false, directories: dirs, runner: runner) == nil)
        #expect(!FileManager.default.fileExists(atPath: dirs.root.path))
    }

    @Test("each registered channel has a stable identifier and unique form keys")
    func registry() {
        let providers = PushProvider.all
        #expect(Set(providers.map(\.id)).count == providers.count)
        for provider in providers {
            #expect(provider.id.wholeMatch(of: /[a-z][a-z0-9-]*/) != nil)
            #expect(provider.guide.scheme == "https")
            #expect(Set(provider.fields.map(\.id)).count == provider.fields.count)
        }
    }

    @Test("a single redacted digest covers every account, attention overlaps failures only once")
    func digest() throws {
        let plan = AutomationPlan(name: "private-plan")
        let now = Date()
        var composer = PushComposer(events: PushEvent.defaults, plan: plan, planNumber: 2, scheduled: true)
        let id = UUID()
        #expect(composer.message(for: .started(runID: id, at: now, accountCount: 2)) == nil)
        var report = WorkflowReport(succeededSteps: 2, unexecutedSteps: 2, totalSteps: 4,
                                    attentionMessages: ["private-diagnostic"])
        report.accounts = [.init(number: 1, client: .official, resolved: 2, total: 2, completed: [.recruit, .infrast]),
                           .init(number: 2, client: .yoStarJP, total: 2, attention: .update)]
        let signal = WorkflowSignal.finished(.init(runID: id, planID: plan.id, report: report,
                                                   finishedAt: now.addingTimeInterval(61)))
        let result = composer.message(for: signal)
        let message = try #require(result)
        #expect(message.lines.contains { $0.contains("账号 1") && $0.contains("公开招募、基建") })
        #expect(message.lines.contains { $0.contains("账号 2") && $0.contains("游戏更新") })
        #expect(message.footer.contains("定时运行"))
        #expect(message.footer.contains("1 分 1 秒"))
        #expect(!String(decoding: try JSONEncoder().encode(message), as: UTF8.self).contains("private"))
        var onlyAttention = PushComposer(events: [.attention], plan: plan, planNumber: 1, scheduled: false)
        #expect(onlyAttention.message(for: signal)?.lines == message.lines)
        #expect(onlyAttention.message(for: .recruitment(account: 1, highestRarity: 6, count: 1)) == nil)
        let stopped = RunDigest(runID: id, planID: plan.id, report: .init(cancelled: true), finishedAt: now)
        #expect(composer.message(for: .finished(stopped)) == nil)
        let blocked = RunDigest(runID: id, planID: plan.id, report: .init(fatalError: "private"), finishedAt: now)
        #expect(composer.message(for: .finished(blocked))?.tone == .failure)
        #expect(onlyAttention.message(for: .finished(blocked)) == nil)
    }

    @Test("one card groups daily tasks and shows only observed battle details and reliable sanity")
    func battleSummary() throws {
        let now = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 1, day: 15, hour: 22)))
        let tasks: [TaskKind] = [.recruit, .infrast, .award]
        let fight = FightResult(status: .completed, stage: "1-7", times: 6, totalDrops: "private")
        var report = WorkflowReport(succeededSteps: 8, totalSteps: 8)
        report.accounts = [
            .init(number: 1, client: .official, resolved: 4, total: 4, completed: tasks,
                  battles: [.init(fight, sensitiveValues: [])], drops: [.init(name: "源岩", quantity: 8)],
                  sanity: .init(current: 10, maximum: 135, observedAt: now.addingTimeInterval(-360))),
            .init(number: 3, client: .yoStarJP, resolved: 4, total: 4, completed: tasks,
                  battles: [.init(.init(status: .unnecessary, reason: .insufficientSanity), sensitiveValues: [])],
                  sanity: .init(current: 28, maximum: 135, observedAt: now, isReliable: false))
        ]
        let message = try compose(report, at: now)
        #expect(message.lines.filter { $0.contains("公开招募、基建、领取奖励") }.count == 1)
        let first = try #require(message.lines.first { $0.contains("账号 1") })
        #expect(first.contains("1-7 × 6"))
        #expect(first.contains("已识别掉落") && first.contains("源岩 × 8"))
        #expect(first.contains("预计理智 11/135 · 明天 10:24 回满"))
        let second = try #require(message.lines.first { $0.contains("账号 3") })
        #expect(second.contains("日服") && second.contains("理智不足") && !second.contains("预计理智"))
        #expect(!message.lines.joined().contains("private"))
        #expect(RunDigest.Battle(fight, sensitiveValues: ["1-7"]).stage == "作战")
    }

    @Test("a stopped client does not mark undispatched accounts complete or replay earlier results")
    func incomplete() throws {
        var report = WorkflowReport(unexecutedSteps: 1, totalSteps: 3, fatalError: "private")
        report.accounts = [
            .init(number: 1, client: .official, resolved: 1, total: 1),
            .init(number: 2, client: .official, total: 1, unconfirmed: true,
                  battles: [.init(.init(status: .unconfirmed, stage: "1-7", times: 1, reason: .unexpectedStage),
                                  sensitiveValues: [])]),
            .init(number: 3, client: .yoStarJP, total: 1)
        ]
        let lines = try compose(report).lines
        #expect(lines.contains("1 个账号此前已处理"))
        #expect(lines.contains { $0.contains("账号 2") && $0.contains("关卡") && $0.contains("待确认") })
        #expect(lines.contains { $0.contains("账号 3") && $0.contains("未执行") && !$0.contains("完成") })
    }

    @Test("alerts are first and large summaries fit the Runner and Feishu size limits")
    func largeSummary() throws {
        var report = WorkflowReport(succeededSteps: 60, failedSteps: 1, totalSteps: 61)
        report.accounts = (1...60).map {
            .init(number: $0, client: .official, resolved: 1, total: 1, completed: [.award],
                  drops: Array(repeating: .init(name: String(repeating: "素材", count: 12), quantity: 999999), count: 3))
        }
        report.accounts.append(.init(number: 61, client: .yoStarJP, total: 1, failures: [.infrast], attention: .connection))
        let message = try compose(report)
        let first = try #require(message.lines.first { $0.hasPrefix("账号 ") })
        #expect(first.contains("账号 61") && first.contains("基建失败") && first.contains("连接"))
        #expect(message.lines.contains { $0.hasPrefix("另有 ") })
        let request = PushRequest(provider: "feishu", command: .send(UUID(), message))
        #expect(try JSONEncoder().encode(request).count < 16_384)
        let credentials = try FeishuCredentials(["address": "https://open.feishu.cn/open-apis/bot/v2/hook/" + UUID().uuidString])
        let body = try #require(FeishuChannel(credentials: credentials).request(for: message, at: Date()).httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let card = try #require(json["card"] as? [String: Any])
        let elements = try #require(card["elements"] as? [[String: Any]])
        #expect(elements.count == message.lines.count + 2)
    }

    private func compose(_ report: WorkflowReport, at date: Date = Date()) throws -> PushMessage {
        let plan = AutomationPlan(name: "private")
        var composer = PushComposer(events: PushEvent.defaults, plan: plan, planNumber: 1, scheduled: true)
        let digest = RunDigest(runID: UUID(), planID: plan.id, report: report, finishedAt: date)
        let message = composer.message(for: .finished(digest))
        return try #require(message)
    }

    @Test("ordered delivery is independent of system notifications, failures and destination changes")
    @MainActor
    func orderedDelivery() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let dirs = AppDirectories(root: root)
        var config = AppConfiguration.defaults
        let settings = PushSettings(events: Set(PushEvent.allCases))
        config.notifications[.feishu] = settings
        let store = ConfigurationStore(directories: dirs)
        let channel = FakeChannel()
        let other = PushProvider(id: "second", name: "", destination: "", instructions: "",
                                 guide: PushProvider.feishu.guide, fields: []) { _ in FakeChannel() }
        let second = FakeChannel(fails: false)
        let otherSettings = PushSettings(events: [.started], credentialID: settings.credentialID)
        config.notifications[other] = otherSettings
        try store.save(config)
        let saved = try store.readExisting()
        #expect(saved == config)
        func makePush() throws -> WorkflowPush {
            try #require(WorkflowPush(configuration: saved, planID: saved.plans[0].id, scheduled: false,
                                      directories: dirs, providers: [.feishu, other]) { provider, _ in
                provider.id == other.id ? second : channel
            })
        }
        let push = try makePush()
        let id = UUID()
        push.receive(.started(runID: id, at: Date(), accountCount: 1))
        push.receive(.recruitment(account: 1, highestRarity: 6, count: 1))
        push.receive(.finished(.init(runID: id, planID: config.plans[0].id, report: .init(totalSteps: 1), finishedAt: Date())))
        await push.finish()
        #expect(await channel.titles == ["开始运行", "公招发现 6★ 组合", "运行完成"])
        let last = try #require(PushDelivery.last(in: dirs, provider: .feishu, for: settings))
        #expect(last.failure == .timeout)
        #expect(PushDelivery.last(in: dirs, provider: .feishu, for: PushSettings()) == nil)
        #expect(await second.titles == ["开始运行"])
        let success = try #require(PushDelivery.last(in: dirs, provider: other, for: otherSettings))
        #expect(success.failure == nil)
        let pending = try makePush()
        config.notifications[.feishu] = nil
        try store.save(config)
        pending.receive(.started(runID: UUID(), at: Date(), accountCount: 1))
        await pending.finish()
        #expect(await channel.titles.count == 3)
        #expect(await second.titles.count == 2)

        let replaced = try makePush()
        config.notifications[.feishu] = PushSettings(events: [.started])
        config.notifications[other]?.enabled = false
        try store.save(config)
        replaced.receive(.started(runID: UUID(), at: Date(), accountCount: 1))
        await replaced.finish()
        #expect(await channel.titles.count == 3)
        #expect(await second.titles.count == 2)

        let missing = try makePush()
        try FileManager.default.removeItem(at: dirs.configuration)
        missing.receive(.started(runID: UUID(), at: Date(), accountCount: 1))
        await missing.finish()
        #expect(await channel.titles.count == 3)
        #expect(await second.titles.count == 2)
        #expect(!FileManager.default.fileExists(atPath: dirs.configuration.path))
    }
}

private actor FakeChannel: NotificationChannel {
    var titles: [String] = []
    let fails: Bool
    init(fails: Bool = true) { self.fails = fails }

    func send(_ message: PushMessage) async throws {
        titles.append(message.title)
        if fails && titles.count != 2 { throw PushError.timeout }
    }
}
