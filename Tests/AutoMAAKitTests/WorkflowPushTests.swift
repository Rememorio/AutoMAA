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
        report.accounts = [.init(resolved: 2, total: 2), .init(total: 2, attention: .update)]
        let signal = WorkflowSignal.finished(.init(runID: id, planID: plan.id, report: report,
                                                   finishedAt: now.addingTimeInterval(61)))
        let result = composer.message(for: signal)
        let message = try #require(result)
        #expect(message.lines.contains { $0.contains("账号 1") && $0.contains("2/2") })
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
