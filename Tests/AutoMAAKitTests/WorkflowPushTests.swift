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
        var composer = PushComposer(events: PushEvent.defaults, plan: plan, planNumber: 2, scheduled: true,
                                    servers: [.official, .yoStarJP])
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
        let lines = try markdown(message)
        try #require(lines.count == 3)
        #expect(lines.contains { $0.contains("官服") && $0.contains("公开招募、基建") })
        #expect(lines[1].contains("日服") && lines[1].contains("<font color='red'>请检查游戏更新</font>"))
        #expect(message.footer.contains("定时运行"))
        #expect(lines[0].contains("耗时 1 分钟"))
        #expect(!String(decoding: try JSONEncoder().encode(message), as: UTF8.self).contains("private"))
        var onlyAttention = PushComposer(events: [.attention], plan: plan, planNumber: 1, scheduled: false,
                                         servers: [.official, .yoStarJP])
        _ = onlyAttention.message(for: .started(runID: id, at: now, accountCount: 2))
        #expect(onlyAttention.message(for: signal)?.body == message.body)
        #expect(onlyAttention.message(for: .recruitment(account: 1, highestRarity: 6, count: 1)) == nil)
        let stopped = RunDigest(runID: id, planID: plan.id, report: .init(cancelled: true), finishedAt: now)
        #expect(composer.message(for: .finished(stopped)) == nil)
        let blocked = RunDigest(runID: id, planID: plan.id, report: .init(fatalError: "private"), finishedAt: now)
        let failure = try compose(.init(fatalError: "private"))
        #expect(failure.tone == .failure)
        #expect(try markdown(failure) == ["请在 Mac 的「运行记录」中查看详情。"])
        #expect(onlyAttention.message(for: .finished(blocked)) == nil)
    }

    @Test("one card groups daily tasks and shows only observed battle details and reliable sanity")
    func battleSummary() throws {
        let now = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 1, day: 15, hour: 22)))
        let tasks: [TaskKind] = [.recruit, .infrast, .award]
        let fight = FightResult(status: .completed, stage: "1-7", times: 6, reason: .insufficientSanity, totalDrops: "private")
        var report = WorkflowReport(succeededSteps: 7, totalSteps: 8)
        report.unnecessarySteps = 1
        report.accounts = [
            .init(number: 1, client: .official, resolved: 4, total: 4, completed: tasks,
                  battles: [.init(fight, sensitiveValues: [])], drops: [.init(name: "源岩", quantity: 8)],
                  sanity: .init(current: 10, maximum: 135, observedAt: now.addingTimeInterval(-360))),
            .init(number: 2, client: .yoStarJP, resolved: 4, total: 4, completed: tasks,
                  battles: [.init(.init(status: .unnecessary, reason: .insufficientSanity), sensitiveValues: [])],
                  sanity: .init(current: 28, maximum: 135, observedAt: now, isReliable: false))
        ]
        let message = try compose(report, at: now)
        let lines = try markdown(message)
        try #require(lines.count == 3)
        #expect(lines.filter { $0.contains("公开招募、基建、领取奖励") }.count == 1)
        #expect(lines[0].contains("7/8") && lines[0].contains("1 个无需执行"))
        #expect(lines[1] == "**官服**　1-7 × 6\n源岩 × 8\n⚡ **11 / 135**　明天 10:24 回满")
        #expect(lines[2].contains("**日服**") && lines[2].contains("理智不足") && !lines[2].contains("⚡"))
        #expect(!lines.joined().contains("private"))
        let history = RunReport(report.accounts, at: now)
        #expect(history.accounts.first?.server == ClientKind.official.title)
        #expect(history.accounts.first?.battles == ["1-7 × 6（理智不足）"])
        #expect(RunDigest.Battle(fight, sensitiveValues: ["1-7"]).stage == "作战")
    }

    @Test("server labels survive alert sorting, single-account retries and recruitment notices")
    func serverLabels() throws {
        let plan = AutomationPlan(name: "private")
        var composer = PushComposer(events: PushEvent.defaults, plan: plan, planNumber: 1, scheduled: false,
                                    servers: [.official, .yoStarJP, .official, .bilibili])
        let notice = composer.message(for: .recruitment(account: 3, highestRarity: 6, count: 1))
        #expect(notice?.body == .text("官服 ② · 1 项招募结果待确认\n请在游戏中查看保留的招募位。"))
        var report = WorkflowReport(succeededSteps: 3, failedSteps: 1, totalSteps: 4)
        report.accounts = [
            .init(number: 1, client: .official, resolved: 1, total: 1, completed: [.award]),
            .init(number: 2, client: .yoStarJP, resolved: 1, total: 1, completed: [.award]),
            .init(number: 3, client: .official, total: 1, failures: [.award]),
            .init(number: 4, client: .bilibili, resolved: 1, total: 1, completed: [.award])
        ]
        func render(_ report: WorkflowReport) throws -> [String] {
            let digest = RunDigest(runID: UUID(), planID: plan.id, report: report, finishedAt: Date())
            let message = composer.message(for: .finished(digest))
            return try markdown(#require(message))
        }
        let lines = try render(report)
        try #require(lines.count == 5)
        #expect(lines[1].hasPrefix("**官服 ②**") && lines[1].contains("领取奖励失败"))
        #expect(lines[2].hasPrefix("**官服 ①**"))
        #expect(lines[3].hasPrefix("**日服**"))
        #expect(lines[4].hasPrefix("**B服**"))
        var retry = WorkflowReport(succeededSteps: 1, totalSteps: 1)
        retry.accounts = [.init(number: 3, client: .official, resolved: 1, total: 1, completed: [.award])]
        let retried = try render(retry)
        #expect(retried.first == "**1/1 步骤完成**")
        #expect(retried.last?.hasPrefix("**官服 ②**") == true)
    }

    @Test("only vetted drops and stages reach the Markdown card")
    func markdownSafety() throws {
        let stage = FightResult(status: .completed, stage: "<at id=all></at>", times: 1, totalDrops: "private")
        var report = WorkflowReport(succeededSteps: 1, totalSteps: 1)
        report.accounts = [.init(number: 1, client: .yoStarJP, resolved: 1, total: 1,
                                 battles: [.init(stage, sensitiveValues: [])],
                                 drops: [.init(name: "[点击](https://example.org)", quantity: 1),
                                         .init(name: "<at id=all></at>", quantity: 1),
                                         .init(name: "固源岩", quantity: 3)])]
        let lines = try markdown(compose(report))
        #expect(lines.last == "**日服**　作战 × 1\n固源岩 × 3")
        #expect(!lines.joined().contains("private"))
    }

    @Test("an unrelated alert does not repeat the normal end of a battle, but uncertain results keep their reason")
    func battleReasons() throws {
        let fight = FightResult(status: .completed, stage: "1-7", times: 3, reason: .insufficientSanity)
        let battle = RunDigest.Battle(fight, sensitiveValues: [])
        var report = WorkflowReport(failedSteps: 1, totalSteps: 4)
        report.unconfirmedSteps = 1
        report.accounts = [
            .init(number: 1, client: .official, resolved: 1, total: 2, failures: [.infrast], battles: [battle]),
            .init(number: 2, client: .official, resolved: 1, total: 2, unconfirmed: true, battles: [battle])
        ]
        let lines = try markdown(compose(report))
        try #require(lines.count == 3)
        #expect(lines[1].contains("基建失败") && !lines[1].contains("理智不足"))
        #expect(lines[2].contains("作战待确认") && lines[2].contains("理智不足"))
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
        let lines = try markdown(compose(report))
        #expect(lines.first?.contains("1 个账号此前已处理") == true)
        #expect(lines.contains { $0.contains("官服 ②") && $0.contains("关卡") && $0.contains("待确认") })
        #expect(lines.contains { $0.contains("日服") && $0.contains("未执行") && !$0.contains("完成") })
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
        let lines = try markdown(message)
        let first = try #require(lines.dropFirst().first)
        #expect(first.contains("日服") && first.contains("基建失败") && first.contains("连接"))
        #expect(lines.last?.hasPrefix("另有 ") == true)
        #expect(lines.contains { $0.contains("官服 (21)") })
        let request = PushRequest(provider: "feishu", command: .send(UUID(), message))
        let data = try JSONEncoder().encode(request)
        #expect(data.count <= 16_384)
        let decoded = try JSONDecoder().decode(PushRequest.self, from: data)
        guard case let .send(_, delivered) = decoded.command else {
            Issue.record("Missing message")
            return
        }
        #expect(delivered == message)
    }

    @Test("short reports divide accounts, long reports group them and count omitted rows", arguments: [10, 11, 31])
    func separators(count: Int) throws {
        var report = WorkflowReport(succeededSteps: count, totalSteps: count)
        report.accounts = (1...count).map {
            .init(number: $0, client: .official, resolved: 1, total: 1, completed: [.award])
        }
        let lines = try markdown(compose(report), separators: count == 10 ? 11 : 2)
        #expect(lines.filter { $0.hasPrefix("**官服") }.count == min(30, count))
        #expect(lines.contains("另有 1 个账号，详见运行记录。") == (count == 31))
    }

    private func markdown(_ message: PushMessage, separators: Int? = nil) throws -> [String] {
        let credentials = try FeishuCredentials(["address": "https://open.feishu.cn/open-apis/bot/v2/hook/" + UUID().uuidString,
                                                 "secret": "fixture"])
        let body = try #require(FeishuChannel(credentials: credentials).request(for: message, at: Date()).httpBody)
        #expect(body.count <= 20_000)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let card = try #require(json["card"] as? [String: Any])
        let elements = try #require(card["elements"] as? [[String: Any]])
        #expect(elements.count < 50)
        #expect(elements.last?["tag"] as? String == "note")
        let rules = elements.count { $0["tag"] as? String == "hr" }
        if let separators { #expect(rules == separators) }
        else { #expect(rules > 0) }
        return elements.filter { $0["tag"] as? String == "markdown" }.compactMap { $0["content"] as? String }
    }

    private func compose(_ report: WorkflowReport, at date: Date = Date()) throws -> PushMessage {
        let plan = AutomationPlan(name: "private")
        var composer = PushComposer(events: PushEvent.defaults, plan: plan, planNumber: 1, scheduled: true,
                                    servers: report.accounts.map(\.client))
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
