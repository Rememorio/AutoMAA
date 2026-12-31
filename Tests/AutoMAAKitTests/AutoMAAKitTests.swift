import Foundation
import XCTest
@testable import AutoMAAKit

private extension ClientShutdownPolicy {
    static let immediate = ClientShutdownPolicy(
        maaGracePeriod: 0,
        systemGracePeriod: 0,
        forcedGracePeriod: 0
    )
}

@MainActor
private final class StubClientRuntime: PortProbing, GameProcessControlling {
    var isClientRunning = false
    var isPortOpen = false
    var launches = 0
    let closesOnForce: Bool
    let opensOnWait: Bool
    var runningClientIDs: Set<UUID>?
    private(set) var terminationRequests: [Bool] = []
    private(set) var events: [RunnerEvent] = []

    init(
        closesOnForce: Bool,
        opensOnWait: Bool = false,
        runningClientIDs: Set<UUID>? = nil
    ) {
        self.closesOnForce = closesOnForce
        self.opensOnWait = opensOnWait
        self.runningClientIDs = runningClientIDs
        isPortOpen = runningClientIDs?.isEmpty == false
    }

    func inspect(_ value: String, observeCancellation: Bool) async throws -> PortState {
        isPortOpen ? .listening([testGameInstance.pid]) : .closed
    }

    func instances(for client: ClientConfiguration) -> [GameProcessIdentity] {
        isRunning(client) ? [testGameInstance] : []
    }

    func launch(_ client: ClientConfiguration) async throws -> GameProcessIdentity {
        launches += 1
        isClientRunning = true
        runningClientIDs?.insert(client.id)
        isPortOpen = launches == 1 || opensOnWait
        return testGameInstance
    }

    func isOpen(_ value: String, observeCancellation: Bool) async -> Bool {
        isPortOpen
    }

    func wait(
        forOpen shouldBeOpen: Bool,
        address: String,
        timeout: TimeInterval,
        observeCancellation: Bool
    ) async -> Bool {
        if shouldBeOpen, opensOnWait, !isPortOpen {
            isClientRunning = true
            isPortOpen = true
        }
        return isPortOpen == shouldBeOpen
    }

    func isRunning(_ client: ClientConfiguration) -> Bool {
        runningClientIDs?.contains(client.id) ?? isClientRunning
    }

    func terminate(_ client: ClientConfiguration, instance: GameProcessIdentity, force: Bool) -> Bool {
        terminationRequests.append(force)
        if force, closesOnForce {
            isClientRunning = false
            runningClientIDs?.remove(client.id)
            isPortOpen = false
        }
        return true
    }

    func record(_ event: RunnerEvent) {
        events.append(event)
    }
}

private actor StubCommandRunner: CommandRunning {
    struct Call: Sendable {
        let arguments: [String]
        let command: String
        let timeout: TimeInterval
        let startupScreenshotPolicy: StartupScreenshotPolicy?
        let startupUpdateTimeout: TimeInterval?
    }

    private var startupResults: [CommandResult]
    private var taskResults: [CommandResult]
    private var recordedCalls: [Call] = []

    init(startupResults: [CommandResult] = [], taskResults: [CommandResult] = []) {
        self.startupResults = startupResults
        self.taskResults = taskResults
    }

    func run(
        executable: String,
        arguments: [String],
        environment: [String: String],
        timeout: TimeInterval,
        observeCancellation: Bool,
        startupScreenshotPolicy: StartupScreenshotPolicy?,
        startupUpdateWait: StartupUpdateWait?
    ) async throws -> CommandResult {
        if arguments.first == "run", arguments.dropFirst().first == FightStageInspection.taskName {
            try writeInspectionFixture(.unknown, environment: environment)
            return Self.success
        }
        let command = try fixtureCommand(arguments: arguments, environment: environment)
        recordedCalls.append(Call(arguments: arguments, command: command, timeout: timeout,
                                  startupScreenshotPolicy: startupScreenshotPolicy,
                                  startupUpdateTimeout: startupUpdateWait?.timeout))
        if command == "startup" {
            XCTAssertTrue(arguments.contains("--no-auto-reconnect"))
            let result = startupResults.isEmpty ? Self.success : startupResults.removeFirst()
            if result.startupUpdateWaitExtended { await startupUpdateWait?.onExtension() }
            return result
        }
        XCTAssertFalse(arguments.contains("--no-auto-reconnect"))
        switch command {
        case "dir":
            return CommandResult(
                exitCode: 1,
                standardOutput: "",
                standardError: "fixture has no MAA installation",
                timedOut: false
            )
        case "run":
            let result = taskResults.isEmpty ? Self.success : taskResults.removeFirst()
            try writeFightSettlementFixture(result, environment: environment)
            return result
        default:
            return Self.success
        }
    }

    func calls(for command: String) -> [Call] {
        recordedCalls.filter { $0.command == command }
    }

    private static let success = CommandResult(
        exitCode: 0,
        standardOutput: "",
        standardError: "",
        timedOut: false
    )
}

private actor MaintenanceDeadlineCommandRunner: CommandRunning {
    private(set) var timeLimits: [TimeInterval] = []

    func run(executable: String, arguments: [String], environment: [String: String], timeout: TimeInterval,
             observeCancellation: Bool, startupScreenshotPolicy: StartupScreenshotPolicy?,
             startupUpdateWait: StartupUpdateWait?) async throws -> CommandResult {
        guard arguments.first == "hot-update" else {
            return try await CommandRunner().run(executable: executable, arguments: arguments,
                                                 environment: environment, timeout: timeout,
                                                 observeCancellation: observeCancellation,
                                                 startupScreenshotPolicy: startupScreenshotPolicy,
                                                 startupUpdateWait: startupUpdateWait)
        }
        timeLimits.append(timeout)
        if timeLimits.count == 1 {
            return .init(exitCode: 0, standardOutput: "",
                         standardError: "Failed to update resource repository: Error in the HTTP2 framing layer", timedOut: false)
        }
        return .init(exitCode: 15, standardOutput: "", standardError: "", timedOut: true)
    }
}

final class AutoMAAKitTests: XCTestCase {
    func testFirstLaunchUsesBlankIdentitiesAndTwoEditableRoutineTemplates() {
        let config = AppConfiguration.defaults

        XCTAssertTrue(config.clients.isEmpty)
        XCTAssertEqual(config.plans.count, 2)
        XCTAssertEqual(config.plans[0].name, "轻量日常")
        XCTAssertEqual(config.plans[0].infrast.mode, .queueRotation)
        XCTAssertFalse(config.plans[0].mall.enabled)
        XCTAssertEqual(config.plans[0].schedule.rules.count, 1)
        XCTAssertEqual(config.plans[0].schedule.rules[0].weekdays, ScheduleWeekday.everyDay)
        XCTAssertEqual(config.plans[0].schedule.rules[0].hour, 9)
        XCTAssertEqual(config.plans[0].schedule.rules[0].minute, 0)
        XCTAssertEqual(config.plans[1].name, "完整日常")
        XCTAssertEqual(config.plans[1].infrast.mode, .fullShift)
        XCTAssertEqual(config.plans[1].infrast.threshold, 0.9)
        XCTAssertTrue(config.plans[1].mall.enabled)
        XCTAssertEqual(config.plans[1].schedule.rules.count, 1)
        XCTAssertEqual(config.plans[1].schedule.rules[0].weekdays, ScheduleWeekday.everyDay)
        XCTAssertEqual(config.plans[1].schedule.rules[0].hour, 21)
        XCTAssertEqual(config.plans[1].schedule.rules[0].minute, 0)
        XCTAssertFalse(config.notifications.importantEventsEnabled)
        XCTAssertFalse(config.applicationUpdates.automaticallyDownloadsUpdates)
        XCTAssertFalse(config.maaUpdates.automaticallyUpdatesCoreAndResources)
    }

    func testWeeklyScheduleSummaryAndNextRunAreDeterministic() throws {
        let schedule = PlanSchedule(enabled: true, rules: [
            WeeklyScheduleRule(weekdays: ScheduleWeekday.weekdays, hour: 9),
            WeeklyScheduleRule(weekdays: ScheduleWeekday.weekend, hour: 21),
        ])
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let mondayAtNoon = try XCTUnwrap(calendar.date(from: DateComponents(
            year: 2024,
            month: 1,
            day: 1,
            hour: 12
        )))

        XCTAssertEqual(PlanScheduleFormatter.summary(schedule), "工作日 09:00；周末 21:00")
        XCTAssertEqual(
            PlanScheduleFormatter.nextRunLabel(schedule, after: mondayAtNoon, calendar: calendar),
            "周二 09:00"
        )
        XCTAssertEqual(
            PlanScheduleFormatter.nextRunDate(schedule, after: mondayAtNoon, calendar: calendar),
            calendar.date(from: DateComponents(year: 2024, month: 1, day: 2, hour: 9))
        )
    }

    func testCurrentConfigurationRequiresNotificationSettings() throws {
        let data = try JSONEncoder().encode(populatedConfiguration())
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        payload.removeValue(forKey: "notifications")

        let invalidData = try JSONSerialization.data(withJSONObject: payload)
        XCTAssertThrowsError(try JSONDecoder().decode(AppConfiguration.self, from: invalidData))
    }

    func testCurrentConfigurationRequiresApplicationUpdateSettings() throws {
        var config = populatedConfiguration()
        config.applicationUpdates.automaticallyDownloadsUpdates = true
        let data = try JSONEncoder().encode(config)
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        payload.removeValue(forKey: "applicationUpdates")

        let invalidData = try JSONSerialization.data(withJSONObject: payload)
        XCTAssertThrowsError(try JSONDecoder().decode(AppConfiguration.self, from: invalidData))
    }

    func testCurrentConfigurationRequiresMAAUpdateSettings() throws {
        var config = populatedConfiguration()
        config.maaUpdates.automaticallyUpdatesCoreAndResources = true
        let data = try JSONEncoder().encode(config)
        var payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        payload.removeValue(forKey: "maaUpdates")

        let invalidData = try JSONSerialization.data(withJSONObject: payload)
        XCTAssertThrowsError(try JSONDecoder().decode(AppConfiguration.self, from: invalidData))
    }

    func testAutomaticMAAUpdatePolicyThrottlesAndProtectsUpcomingSchedules() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        XCTAssertTrue(AutomaticMAAUpdatePolicy.canStart(
            enabled: true,
            lastAttempt: nil,
            nextScheduledRun: nil,
            now: now
        ))
        XCTAssertFalse(AutomaticMAAUpdatePolicy.canStart(
            enabled: false,
            lastAttempt: nil,
            nextScheduledRun: nil,
            now: now
        ))
        XCTAssertFalse(AutomaticMAAUpdatePolicy.canStart(
            enabled: true,
            lastAttempt: now.addingTimeInterval(-60 * 60),
            nextScheduledRun: nil,
            now: now
        ))
        XCTAssertFalse(AutomaticMAAUpdatePolicy.canStart(
            enabled: true,
            lastAttempt: nil,
            nextScheduledRun: now.addingTimeInterval(60 * 60),
            now: now
        ))
        XCTAssertTrue(AutomaticMAAUpdatePolicy.canStart(
            enabled: true,
            lastAttempt: now.addingTimeInterval(-AutomaticMAAUpdatePolicy.checkInterval),
            nextScheduledRun: now.addingTimeInterval(2 * 60 * 60),
            now: now
        ))
    }

    func testMAAMaintenanceStoreRoundTripsInIsolatedDirectory() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MAAMaintenanceStore(directories: AppDirectories(root: root))
        let state = MAAMaintenanceState(lastCoreUpdateAttempt: Date(timeIntervalSince1970: 1_700_000_000))

        try store.save(state)

        XCTAssertEqual(store.load(), state)
    }

    func testDisplayNamesTrimWhitespaceAndProvideContextualFallbacks() {
        let account = AccountConfiguration(name: "  主账号  ")
        let unnamedAccount = AccountConfiguration(name: " \n ")
        let client = ClientConfiguration(
            name: "  工作日官服  ",
            kind: .official,
            appPath: "",
            profileName: "test",
            accounts: []
        )
        let unnamedClient = ClientConfiguration(
            name: "",
            kind: .yoStarJP,
            appPath: "",
            profileName: "test-jp",
            accounts: []
        )
        let plan = AutomationPlan(name: "  睡前日常  ")
        let unnamedPlan = AutomationPlan(name: "")

        XCTAssertEqual(account.displayName, "主账号")
        XCTAssertEqual(unnamedAccount.displayName, "未命名账号")
        XCTAssertEqual(client.displayName, "工作日官服")
        XCTAssertEqual(unnamedClient.displayName, "日服")
        XCTAssertEqual(plan.displayName, "睡前日常")
        XCTAssertEqual(unnamedPlan.displayName, "未命名方案")
    }

    func testRenamingKeepsStableIdentifiersAndPlanMembership() throws {
        let accountID = UUID()
        let clientID = UUID()
        let planID = UUID()
        let account = AccountConfiguration(id: accountID, name: "旧账号")
        let client = ClientConfiguration(
            id: clientID,
            name: "旧客户端",
            kind: .official,
            appPath: "",
            profileName: "test",
            accounts: [account]
        )
        var plan = AutomationPlan(
            id: planID,
            name: "旧方案",
            includesAllEnabledAccounts: false,
            accountIDs: [accountID]
        )
        var configuration = AppConfiguration(clients: [client], plans: [plan])

        configuration.clients[0].name = "工作日官服"
        configuration.clients[0].accounts[0].name = "主账号"
        configuration.plans[0].name = "睡前日常"
        plan = configuration.plans[0]

        let data = try JSONEncoder().encode(configuration)
        let decoded = try JSONDecoder().decode(AppConfiguration.self, from: data)

        XCTAssertEqual(decoded.clients[0].id, clientID)
        XCTAssertEqual(decoded.clients[0].accounts[0].id, accountID)
        XCTAssertEqual(decoded.plans[0].id, planID)
        XCTAssertTrue(decoded.plans[0].includes(decoded.clients[0].accounts[0]))
        XCTAssertEqual(decoded.clients[0].displayName, "工作日官服")
        XCTAssertEqual(decoded.clients[0].accounts[0].displayName, "主账号")
        XCTAssertEqual(decoded.plans[0].displayName, "睡前日常")
    }

    func testSupportedClientMappings() {
        XCTAssertEqual(ClientKind.allCases.map(\.title), [
            "简中服 · 官服", "简中服 · Bilibili", "繁中服", "国际服", "日服", "韩服",
        ])
        XCTAssertEqual(ClientKind.allCases.map(\.maaClientType), [
            "Official", "Bilibili", "Txwy", "YoStarEN", "YoStarJP", "YoStarKR",
        ])
        XCTAssertEqual(ClientKind.allCases.map(\.supportsAccountSwitching), [
            true, true, true, false, false, true,
        ])
        XCTAssertEqual(ClientKind.txwy.maaTaskClientType, "txwy")
        XCTAssertEqual(ClientKind.yoStarEN.serverCode, "US")
        XCTAssertEqual(ClientKind.official.maaAccountSelector(from: " 1234 "), "1234")
        XCTAssertEqual(ClientKind.yoStarKR.maaAccountSelector(from: " 01@gmail "), "01@gmail")
        XCTAssertNil(ClientKind.yoStarJP.maaAccountSelector(from: "private-fragment"))
    }

    @MainActor
    func testGameProcessMatchingFollowsPlayCoverExecutableSymlinks() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let actualBundle = root.appending(path: "Applications/dev.automaa.tests.game.app", directoryHint: .isDirectory)
        let linkedBundle = root.appending(path: "Games/Test Game.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: actualBundle, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: linkedBundle, withIntermediateDirectories: true)

        let executable = actualBundle.appending(path: "TestGame")
        XCTAssertTrue(FileManager.default.createFile(atPath: executable.path, contents: Data()))
        let info: [String: Any] = [
            "CFBundleExecutable": "TestGame",
            "CFBundleIdentifier": "dev.automaa.tests.game",
            "CFBundlePackageType": "APPL",
        ]
        let infoData = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try infoData.write(to: actualBundle.appending(path: "Info.plist"))
        try FileManager.default.createSymbolicLink(
            at: linkedBundle.appending(path: "Info.plist"),
            withDestinationURL: actualBundle.appending(path: "Info.plist")
        )
        try FileManager.default.createSymbolicLink(
            at: linkedBundle.appending(path: "TestGame"),
            withDestinationURL: executable
        )

        let client = ClientConfiguration(
            name: "测试客户端",
            kind: .official,
            appPath: linkedBundle.path,
            profileName: "test",
            bundleIdentifier: "dev.automaa.tests.game",
            accounts: [AccountConfiguration(name: "测试账号")]
        )

        XCTAssertTrue(GameProcessController.matchesApplication(
            client,
            bundleURL: actualBundle,
            executableURL: executable
        ))
        XCTAssertFalse(GameProcessController.matchesApplication(
            client,
            bundleURL: root.appending(path: "Applications/other.app"),
            executableURL: root.appending(path: "Applications/other.app/Other")
        ))
    }

    @MainActor
    func testConfirmedFallbackShutdownIsReportedAsSuccess() async throws {
        let (report, runtime) = try await runShutdownScenario(
            closesOnForce: true,
            address: "127.0.0.1:65490",
            clientName: "测试客户端"
        )

        XCTAssertTrue(report.isSuccess)
        XCTAssertEqual(runtime.terminationRequests, [false, true])
        let closingEvents = runtime.events.filter { $0.phase == .closing }
        let completion = try XCTUnwrap(closingEvents.last)
        XCTAssertEqual(completion.log.level, .success)
        XCTAssertEqual(completion.message, "客户端「测试客户端」已关闭，MaaTools 连接已释放")
        XCTAssertTrue(completion.log.details?.hasPrefix("客户端未响应常规退出请求，已由 macOS 完成进程清理。") == true)
        XCTAssertTrue(completion.log.details?.contains("退出方式：macOS 强制清理") == true)
        XCTAssertFalse(closingEvents.contains { $0.log.level == .warning })
    }

    @MainActor
    func testSharedPortOwnedByAnotherConfiguredClientStopsWithoutClosingEitherClient() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let officialApp = root.appending(path: "Applications/Official.app", directoryHint: .isDirectory)
        let japaneseApp = root.appending(path: "Applications/Japanese.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: officialApp, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: japaneseApp, withIntermediateDirectories: true)
        let address = "127.0.0.1:65492"
        let official = ClientConfiguration(
            name: "官服测试",
            kind: .official,
            appPath: officialApp.path,
            address: address,
            profileName: "official-conflict-test",
            bundleIdentifier: "dev.automaa.tests.official-conflict",
            accounts: [AccountConfiguration(name: "官服账号")]
        )
        let japanese = ClientConfiguration(
            name: "日服测试",
            kind: .yoStarJP,
            appPath: japaneseApp.path,
            address: address,
            profileName: "japanese-conflict-test",
            bundleIdentifier: "dev.automaa.tests.japanese-conflict",
            accounts: [AccountConfiguration(name: "日服账号")]
        )
        var plan = AutomationPlan.lightRoutine
        plan.policy.hotUpdateBeforeRun = false
        let configuration = AppConfiguration(
            cliPath: "/usr/bin/true",
            clients: [official, japanese],
            plans: [plan]
        )
        let runtime = StubClientRuntime(
            closesOnForce: true,
            runningClientIDs: [japanese.id]
        )
        let runner = WorkflowRunner(
            directories: AppDirectories(root: root),
            portProbe: runtime,
            gameController: runtime,
            shutdownPolicy: .immediate,
            eventSink: runtime.record
        )

        let report = await runner.run(configuration, planID: plan.id, request: .newRound)

        let message = "客户端「日服测试」仍在运行并占用 MaaTools 端口 \(address)。为避免连接错误客户端，请关闭该客户端及其他 MAA 后重新运行"
        XCTAssertEqual(report.fatalError, message)
        XCTAssertEqual(report.succeededSteps, 0)
        XCTAssertTrue(runtime.terminationRequests.isEmpty)
        XCTAssertTrue(runtime.events.contains {
            $0.phase == .failed && $0.message.contains(message) && $0.log.level == .error
                && $0.log.startBlocker == .clientUsingPort
        })
    }

    func testUnknownPortOwnerProvidesActionableSafetyGuidance() {
        XCTAssertEqual(
            RuntimeError.portOccupied("127.0.0.1:65493").localizedDescription,
            "MaaTools 端口 127.0.0.1:65493 已被未知程序占用。为避免连接错误客户端，请关闭相关游戏和 MAA 后重新运行"
        )
    }

    @MainActor
    func testShutdownStillFailsWhenProcessOrPortCannotBeReleased() async throws {
        let (report, runtime) = try await runShutdownScenario(
            closesOnForce: false,
            address: "127.0.0.1:65491",
            clientName: "无法关闭的客户端"
        )

        XCTAssertEqual(runtime.terminationRequests, [false, true])
        XCTAssertEqual(report.fatalError, "客户端关闭后端口 127.0.0.1:65491 仍未释放")
        XCTAssertTrue(runtime.events.contains { $0.phase == .failed && $0.log.level == .error })
    }

    @MainActor
    private func runShutdownScenario(
        closesOnForce: Bool,
        address: String,
        clientName: String
    ) async throws -> (WorkflowReport, StubClientRuntime) {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appending(path: "Applications/Test Game.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let account = AccountConfiguration(name: "测试账号")
        let client = ClientConfiguration(
            name: clientName,
            kind: .official,
            appPath: app.path,
            address: address,
            profileName: "shutdown-test",
            bundleIdentifier: "dev.automaa.tests.shutdown",
            accounts: [account]
        )
        var plan = AutomationPlan.lightRoutine
        plan.policy.hotUpdateBeforeRun = false
        plan.fight.enabled = false
        let configuration = AppConfiguration(cliPath: "/usr/bin/true", clients: [client], plans: [plan])
        let runtime = StubClientRuntime(closesOnForce: closesOnForce)
        let runner = WorkflowRunner(
            directories: AppDirectories(root: root),
            portProbe: runtime,
            gameController: runtime,
            shutdownPolicy: .immediate,
            eventSink: runtime.record
        )

        let report = await runner.run(configuration, planID: plan.id, request: .newRound)
        return (report, runtime)
    }

    func testFightStagePresetsMatchCurrentMAANavigationProtocol() {
        XCTAssertEqual(FightStagePreset.allCases.map(\.rawValue), [
            "", "1-7", "CE-6", "LS-6", "AP-5", "CA-5", "SK-5", "Annihilation",
            "Chernobog@Annihilation", "LungmenOutskirts@Annihilation",
            "LungmenDowntown@Annihilation", "OF-1", "OF-F3",
        ])
    }

    func testTaskSettingsUseOneExplicitConfigurationProtocol() throws {
        let data = try JSONEncoder().encode(FightConfiguration())
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual(json["settingsMode"] as? String, "custom")
        XCTAssertEqual(json["stageStrategy"] as? String, "gameCurrentOrLast")
        XCTAssertEqual(Set(json.keys), ["drGrandet", "enabled", "settingsMode", "stage", "stageStrategy", "weeklyAnnihilation", "fallbackStage"])

        let incomplete = Data(#"{"enabled":true,"stage":"","drGrandet":false}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(FightConfiguration.self, from: incomplete))
    }

    func testCurrentFightConfigurationRequiresStageStrategy() {
        let incomplete = Data(#"{"enabled":true,"settingsMode":"custom","stage":"","drGrandet":false}"#.utf8)

        XCTAssertThrowsError(try JSONDecoder().decode(FightConfiguration.self, from: incomplete))
        XCTAssertEqual(AppConfiguration.currentSchemaVersion, 7)
    }

    func testPlanScopesAccountsDynamically() {
        let first = AccountConfiguration(name: "A")
        let second = AccountConfiguration(name: "B", enabled: false)
        var plan = AutomationPlan.lightRoutine

        XCTAssertTrue(plan.includes(first))
        XCTAssertFalse(plan.includes(second))

        plan.includesAllEnabledAccounts = false
        XCTAssertFalse(plan.includes(first))
        plan.accountIDs.insert(first.id)
        XCTAssertTrue(plan.includes(first))
    }

    func testGeneratedFightUsesPlanParameters() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        var config = populatedConfiguration()
        config.plans[0].fight.stageStrategy = .fixed
        config.plans[0].fight.stage = FightStagePreset.annihilation.rawValue
        config.plans[0].fight.medicine = 3
        config.plans[0].fight.medicineExpireDays = 2
        config.plans[0].fight.stone = 0
        config.plans[0].fight.times = 5
        config.plans[0].fight.drGrandet = true
        let writer = MAAConfigurationWriter(directories: directories)

        try writer.prepare(config)

        let params = try generatedParams(.fight, plan: config.plans[0], client: config.clients[0], account: config.clients[0].accounts[0], writer: writer, root: root)
        XCTAssertEqual(params["stage"] as? String, "Annihilation")
        XCTAssertEqual(params["medicine"] as? Int, 3)
        XCTAssertEqual(params["medicine_expire_days"] as? Int, 2)
        XCTAssertNil(params["expiring_medicine"])
        XCTAssertEqual(params["stone"] as? Int, 0)
        XCTAssertEqual(params["times"] as? Int, 5)
        XCTAssertEqual(params["DrGrandet"] as? Bool, true)
        XCTAssertNil(params["series"])
    }

    func testRememberedRegularStageAlwaysUsesEachAccountsExplicitTarget() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        var config = populatedConfiguration()
        config.plans[0].fight.stageStrategy = .rememberedRegular
        let plan = config.plans[0]
        let firstClient = config.clients[0]
        let firstAccount = firstClient.accounts[0]
        let secondClient = config.clients[1]
        let secondAccount = secondClient.accounts[0]
        var memory = FightStageMemory()
        memory.remember("AT-4", clientID: firstClient.id, accountID: firstAccount.id)
        memory.remember("EA-3", clientID: secondClient.id, accountID: secondAccount.id)
        let writer = MAAConfigurationWriter(directories: directories)

        try writer.prepare(config, fightStageMemory: memory)

        XCTAssertEqual(
            try generatedParams(.fight, plan: plan, client: firstClient, account: firstAccount, writer: writer, root: root)["stage"] as? String,
            "AT-4"
        )
        XCTAssertEqual(
            try generatedParams(.fight, plan: plan, client: secondClient, account: secondAccount, writer: writer, root: root)["stage"] as? String,
            "EA-3"
        )

        memory.markRecoveryRequired(clientID: firstClient.id, accountID: firstAccount.id)
        memory.markRecoveryRequired(clientID: secondClient.id, accountID: secondAccount.id)
        try writer.prepare(config, fightStageMemory: memory)
        XCTAssertEqual(
            try generatedParams(.fight, plan: plan, client: firstClient, account: firstAccount, writer: writer, root: root)["stage"] as? String,
            "AT-4"
        )
        XCTAssertEqual(
            try generatedParams(.fight, plan: plan, client: secondClient, account: secondAccount, writer: writer, root: root)["stage"] as? String,
            "EA-3"
        )

        let missingMemory = FightStageMemory(entries: [FightStageMemoryEntry(
            clientID: firstClient.id,
            accountID: firstAccount.id,
            recoveryRequiredAt: Date()
        )])
        try writer.prepare(config, fightStageMemory: missingMemory)
        let missingFirstName = writer.taskName(
            planID: plan.id,
            clientID: firstClient.id,
            accountID: firstAccount.id,
            task: .fight
        )
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: root.appending(path: "MAA/tasks/\(missingFirstName).json").path
        ))
        let missingSecondName = writer.taskName(planID: plan.id, clientID: secondClient.id, accountID: secondAccount.id, task: .fight)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "MAA/tasks/\(missingSecondName).json").path))
    }

    func testMissingRegularMemoryWarnsBeforeRuntimeInspection() {
        var config = populatedConfiguration()
        config.cliPath = "/usr/bin/true"
        config.plans[0].fight.stageStrategy = .rememberedRegular
        let plan = config.plans[0]
        let firstClient = config.clients[0]
        let firstAccount = firstClient.accounts[0]
        var memory = FightStageMemory()
        memory.remember("AT-4", clientID: firstClient.id, accountID: firstAccount.id)

        let problems = ConfigurationValidator.readinessProblems(
            in: config,
            planID: plan.id,
            fightStageMemory: memory
        )

        XCTAssertTrue(problems.contains { $0.id.contains(config.clients[1].accounts[0].id.uuidString) })

        memory.markRecoveryRequired(clientID: firstClient.id, accountID: firstAccount.id)
        memory.markRecoveryRequired(
            clientID: config.clients[1].id,
            accountID: config.clients[1].accounts[0].id
        )
        let recoveryProblems = ConfigurationValidator.readinessProblems(
            in: config,
            planID: plan.id,
            fightStageMemory: memory
        )

        XCTAssertFalse(recoveryProblems.contains { $0.id.contains(firstAccount.id.uuidString) })
        XCTAssertTrue(recoveryProblems.contains {
            $0.severity == .warning
                && $0.id.contains(config.clients[1].accounts[0].id.uuidString)
                && $0.message.contains("常规关卡记录")
        })

        config.plans[0].fight.fallbackStage = "1-7"
        let withFallback = ConfigurationValidator.readinessProblems(in: config, planID: plan.id, fightStageMemory: memory)
        XCTAssertFalse(withFallback.contains { $0.id.contains("fight-memory") })
    }

    func testFightStageMemoryStoresOnlySuccessfulRegularStages() {
        XCTAssertEqual(FightStagePolicy.regularStage(from: " AT-4 ", times: 3), "AT-4")
        XCTAssertNil(FightStagePolicy.regularStage(from: "AT-4", times: 0))
        XCTAssertNil(FightStagePolicy.regularStage(from: "Annihilation", times: 1))
        XCTAssertNil(FightStagePolicy.regularStage(from: "Chernobog@Annihilation", times: 1))
    }

    func testFightStageMemoryTracksAnnihilationRecoveryAsAStateTransition() {
        let clientID = UUID()
        let accountID = UUID()
        var memory = FightStageMemory()
        memory.remember("AT-4", clientID: clientID, accountID: accountID)
        XCTAssertTrue(memory.recordSuccessfulFight(
            FightResult(status: .completed, times: 1, kind: .annihilation),
            clientID: clientID,
            accountID: accountID
        ))
        XCTAssertTrue(memory.requiresRecovery(clientID: clientID, accountID: accountID))
        XCTAssertEqual(memory.stage(clientID: clientID, accountID: accountID), "AT-4")

        XCTAssertTrue(memory.recordSuccessfulFight(
            FightResult(status: .completed, stage: "Unexpected map label", times: 1, kind: .annihilation),
            clientID: clientID,
            accountID: accountID
        ))
        XCTAssertTrue(memory.requiresRecovery(clientID: clientID, accountID: accountID))
        XCTAssertEqual(memory.stage(clientID: clientID, accountID: accountID), "AT-4")

        XCTAssertTrue(memory.recordSuccessfulFight(
            FightResult(status: .completed, stage: "1-7", times: 1, kind: .regular),
            clientID: clientID,
            accountID: accountID
        ))
        XCTAssertFalse(memory.requiresRecovery(clientID: clientID, accountID: accountID))
        XCTAssertEqual(memory.stage(clientID: clientID, accountID: accountID), "1-7")

        XCTAssertFalse(memory.recordSuccessfulFight(
            FightResult(status: .unnecessary, stage: "Annihilation", times: 0, kind: .annihilation),
            clientID: clientID,
            accountID: accountID
        ))
        XCTAssertFalse(memory.requiresRecovery(clientID: clientID, accountID: accountID))
        XCTAssertEqual(memory.stage(clientID: clientID, accountID: accountID), "1-7")
    }

    func testFightStageResolutionHasOneSourceOfTruth() {
        let clientID = UUID()
        let accountID = UUID()
        var configuration = FightConfiguration()
        var memory = FightStageMemory()

        XCTAssertEqual(
            FightStagePolicy.resolve(configuration, memory: memory, clientID: clientID, accountID: accountID),
            .value("")
        )

        configuration.stageStrategy = .rememberedRegular
        XCTAssertEqual(
            FightStagePolicy.resolve(configuration, memory: memory, clientID: clientID, accountID: accountID),
            .unavailable
        )

        memory.remember("AT-4", clientID: clientID, accountID: accountID)
        XCTAssertEqual(
            FightStagePolicy.resolve(configuration, memory: memory, clientID: clientID, accountID: accountID),
            .value("AT-4")
        )

        memory.markRecoveryRequired(clientID: clientID, accountID: accountID)
        XCTAssertEqual(
            FightStagePolicy.resolve(configuration, memory: memory, clientID: clientID, accountID: accountID),
            .value("AT-4")
        )

        configuration.usesCustomSettings = false
        XCTAssertEqual(
            FightStagePolicy.resolve(configuration, memory: memory, clientID: clientID, accountID: accountID),
            .omitted
        )
    }

    func testFightStageMemoryStoreRoundTripsAndRejectsInvalidEntries() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = FightStageMemoryStore(directories: AppDirectories(root: root))
        let clientID = UUID()
        let accountID = UUID()
        var memory = FightStageMemory()
        memory.remember(
            "AT-4",
            clientID: clientID,
            accountID: accountID,
            at: Date(timeIntervalSince1970: 1_700_000_000)
        )

        try store.save(memory)

        XCTAssertEqual(try store.load(), memory)
        XCTAssertThrowsError(try store.save(FightStageMemory(entries: [
            FightStageMemoryEntry(clientID: clientID, accountID: accountID, stage: "Annihilation"),
        ])))
    }

    func testFightStageMemoryStoreMigratesSchemaOneEntries() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        try directories.prepare()
        let clientID = UUID()
        let accountID = UUID()
        let legacy = """
        {
          "entries": [{
            "accountID": "\(accountID.uuidString)",
            "clientID": "\(clientID.uuidString)",
            "stage": "AT-4",
            "updatedAt": "2023-11-14T22:13:20Z"
          }],
          "schemaVersion": 1
        }
        """
        try Data(legacy.utf8).write(to: directories.fightStageMemory)

        let memory = try FightStageMemoryStore(directories: directories).load()

        XCTAssertEqual(memory.schemaVersion, FightStageMemory.currentSchemaVersion)
        XCTAssertEqual(memory.stage(clientID: clientID, accountID: accountID), "AT-4")
        XCTAssertFalse(memory.requiresRecovery(clientID: clientID, accountID: accountID))
    }

    func testDisablingCustomSettingsUsesMAADefaultsWithoutErasingPlanValues() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        var config = populatedConfiguration()
        config.plans[0].fight.stageStrategy = .fixed
        config.plans[0].fight.stage = "1-7"
        config.plans[0].fight.medicine = 3
        config.plans[0].fight.usesCustomSettings = false
        config.plans[0].recruit.usesCustomSettings = false
        config.plans[0].infrast.usesCustomSettings = false
        config.plans[0].mall.usesCustomSettings = false
        config.plans[0].award.usesCustomSettings = false
        let writer = MAAConfigurationWriter(directories: directories)

        try writer.prepare(config)

        let plan = config.plans[0]
        let client = config.clients[0]
        let account = client.accounts[0]
        let fight = try generatedParams(.fight, plan: plan, client: client, account: account, writer: writer, root: root)
        XCTAssertNil(fight["stage"])
        XCTAssertNil(fight["medicine"])
        XCTAssertEqual(config.plans[0].fight.stage, "1-7")
        XCTAssertEqual(config.plans[0].fight.medicine, 3)

        let infrast = try generatedParams(.infrast, plan: plan, client: client, account: account, writer: writer, root: root)
        XCTAssertEqual(infrast["mode"] as? Int, 0)
        XCTAssertEqual(infrast["facility"] as? [String],
                       ["Mfg", "Trade", "Control", "Power", "Reception", "Office", "Dorm", "Training"])
        XCTAssertEqual(infrast["threshold"] as? Double, 0.3)

        let mall = try generatedParams(.mall, plan: plan, client: client, account: account, writer: writer, root: root)
        XCTAssertEqual(mall["visit_friends"] as? Bool, true)
        XCTAssertEqual(mall["buy_first"] as? [String], ["招聘许可", "龙门币"])
    }

    func testLightAndCompleteRoutinesGenerateDifferentInfrastModes() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        let config = populatedConfiguration()
        let writer = MAAConfigurationWriter(directories: directories)

        try writer.prepare(config)

        let client = config.clients[0]
        let account = client.accounts[0]
        let light = try generatedParams(.infrast, plan: config.plans[0], client: client, account: account, writer: writer, root: root)
        let complete = try generatedParams(.infrast, plan: config.plans[1], client: client, account: account, writer: writer, root: root)
        XCTAssertEqual(light["mode"] as? Int, 20_000)
        XCTAssertEqual(light["drones"] as? String, "Money")
        XCTAssertEqual(light["facility"] as? [String], ["Mfg", "Trade", "Reception"])
        XCTAssertNil(light["threshold"])
        XCTAssertNil(light["dorm_notstationed_enabled"])
        XCTAssertNil(light["filename"])
        XCTAssertEqual(complete["mode"] as? Int, 0)
        XCTAssertEqual(complete["facility"] as? [String],
                       ["Mfg", "Trade", "Control", "Power", "Reception", "Office", "Dorm", "Training"])
        XCTAssertEqual(complete["threshold"] as? Double, 0.9)
    }

    func testRotationUsesOnlySupportedFacilitiesAndKeepsTheStoredSelection() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let writer = MAAConfigurationWriter(directories: AppDirectories(root: root))
        var config = populatedConfiguration()
        config.plans[0].infrast.facilities = [.training, .dorm, .processing, .office, .reception, .power, .control]
        config.plans[0].infrast.drones = .money
        config.plans[0].infrast.receptionSendClue = false
        config.plans[0].infrast.dormTrust = true
        let stored = try JSONEncoder().encode(config.plans[0].infrast)
        let decoded = try JSONDecoder().decode(InfrastConfiguration.self, from: stored)
        XCTAssertEqual(decoded.facilities, config.plans[0].infrast.facilities)
        XCTAssertEqual(decoded.mode.rawValue, 20_000)
        XCTAssertEqual(decoded.effectiveDrones, .notUse)
        try writer.prepare(config)
        let client = config.clients[0]
        let params = try generatedParams(.infrast, plan: config.plans[0], client: client,
                                         account: client.accounts[0], writer: writer, root: root)
        XCTAssertEqual(params["facility"] as? [String], ["Training", "Reception"])
        XCTAssertEqual(params["reception_send_clue"] as? Bool, false)
        XCTAssertEqual(params["continue_training"] as? Bool, true)
        XCTAssertNil(params["drones"])
        XCTAssertNil(params["dorm_trust_enabled"])
        config.plans[0].infrast.facilities = [.dorm]
        try writer.prepare(config)
        let rotation = try generatedParams(.infrast, plan: config.plans[0], client: client,
                                           account: client.accounts[0], writer: writer, root: root)
        XCTAssertEqual(rotation["mode"] as? Int, 20_000)
        XCTAssertEqual(rotation["facility"] as? [String], [])
    }

    func testExistingProcessingOnlySelectionStillAllowsOtherTasksToRun() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var config = populatedConfiguration()
        config.plans[0].infrast.mode = .fullShift
        config.plans[0].infrast.facilities = [.processing]
        let writer = MAAConfigurationWriter(directories: AppDirectories(root: root))
        try writer.prepare(config)
        let client = config.clients[0]
        let params = try generatedParams(.infrast, plan: config.plans[0], client: client,
                                         account: client.accounts[0], writer: writer, root: root)
        XCTAssertEqual(params["facility"] as? [String], [])
        config.plans[0].infrast.mode = .customSchedule
        XCTAssertEqual(config.plans[0].infrast.effectiveFacilities, [.processing])
    }

    func testAnyValidShiftMoodIsAcceptedAndUnusedRotationThresholdIsIgnored() {
        var config = populatedConfiguration()
        config.plans[0].infrast.threshold = 1.2
        for threshold in [0.0, 0.3, 0.9, 1.0] {
            config.plans[1].infrast.threshold = threshold
            XCTAssertFalse(ConfigurationValidator.structuralProblems(in: config).contains { $0.id.contains("threshold") })
        }
    }

    func testReadinessKeepsStructuralErrorsFromOtherPlans() {
        var config = populatedConfiguration()
        let selectedPlanID = config.plans[0].id
        let otherPlanID = config.plans[1].id
        config.plans[1].infrast.threshold = -0.1
        let problems = ConfigurationValidator.readinessProblems(in: config, planID: selectedPlanID)
        let blocker = problems.first { $0.id.contains("infrast-threshold") }

        XCTAssertEqual(blocker?.severity, .error)
        XCTAssertEqual(blocker?.scope, .plan(otherPlanID))
    }

    func testMallParametersMatchCurrentMAAProtocol() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        var config = populatedConfiguration()
        config.plans[1].mall.creditFight = true
        config.plans[1].mall.formationIndex = 2
        let writer = MAAConfigurationWriter(directories: directories)

        try writer.prepare(config)

        let params = try generatedParams(.mall, plan: config.plans[1], client: config.clients[0], account: config.clients[0].accounts[0], writer: writer, root: root)
        XCTAssertEqual(params["visit_friends"] as? Bool, true)
        XCTAssertEqual(params["shopping"] as? Bool, true)
        XCTAssertEqual(params["buy_first"] as? [String], ["招聘许可", "龙门币"])
        XCTAssertEqual(params["blacklist"] as? [String], ["加急许可", "家具零件"])
        XCTAssertEqual(params["credit_fight"] as? Bool, true)
        XCTAssertEqual(params["formation_index"] as? Int, 2)
    }

    func testRecruitUsesCurrentPreserveTagsProtocol() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        var config = populatedConfiguration()
        config.plans[0].recruit.firstTags = ["高级资深干员"]
        config.plans[0].recruit.extraTagsMode = .moreHighRarity
        config.plans[0].recruit.preserveTags = ["支援机械", "资深干员"]
        let writer = MAAConfigurationWriter(directories: directories)

        try writer.prepare(config)

        let params = try generatedParams(
            .recruit,
            plan: config.plans[0],
            client: config.clients[0],
            account: config.clients[0].accounts[0],
            writer: writer,
            root: root
        )
        XCTAssertEqual(params["first_tags"] as? [String], ["高级资深干员"])
        XCTAssertEqual(params["extra_tags_mode"] as? Int, 2)
        XCTAssertEqual(params["preserve_tags"] as? [String], ["支援机械", "资深干员"])
        XCTAssertNil(params["skip_robot"])
    }

    func testRecruitSelectsSixStarTagsWheneverItCanConfirmSixStars() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var config = populatedConfiguration()
        let writer = MAAConfigurationWriter(directories: AppDirectories(root: root))
        for (custom, sixStars) in [(true, true), (true, false), (false, true)] {
            config.plans[0].recruit.usesCustomSettings = custom
            config.plans[0].recruit.autoConfirm6 = sixStars
            try writer.prepare(config)
            let params = try generatedParams(
                .recruit, plan: config.plans[0], client: config.clients[0],
                account: config.clients[0].accounts[0], writer: writer, root: root
            )
            let select = try XCTUnwrap(params["select"] as? [Int])
            let confirm = try XCTUnwrap(params["confirm"] as? [Int])
            XCTAssertEqual(select.contains(6), custom && sixStars)
            XCTAssertEqual(confirm.contains(6), custom && sixStars)
        }
    }

    func testRecruitOmitsIneffectiveExpediteLimitInBothParameterModes() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var config = populatedConfiguration()
        let writer = MAAConfigurationWriter(directories: AppDirectories(root: root))
        for custom in [false, true] {
            config.plans[0].recruit.usesCustomSettings = custom
            config.plans[0].recruit.expedite = true
            try writer.prepare(config)
            let params = try generatedParams(
                .recruit, plan: config.plans[0], client: config.clients[0],
                account: config.clients[0].accounts[0], writer: writer, root: root
            )
            XCTAssertNil(params["expedite_times"])
            XCTAssertNil(params["skip_robot"])
            XCTAssertEqual(params["expedite"] as? Bool, custom)
            XCTAssertNotNil(params["times"])
        }
    }

    func testCustomInfrastScheduleUsesModeAndFile() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        var config = populatedConfiguration()
        config.plans[0].infrast.mode = .customSchedule
        config.plans[0].infrast.customSchedulePath = "/tmp/automaa-test-schedule.json"
        config.plans[0].infrast.customSchedulePlanIndex = 3
        let writer = MAAConfigurationWriter(directories: directories)

        try writer.prepare(config)

        let params = try generatedParams(
            .infrast,
            plan: config.plans[0],
            client: config.clients[0],
            account: config.clients[0].accounts[0],
            writer: writer,
            root: root
        )
        XCTAssertEqual(params["mode"] as? Int, 10_000)
        XCTAssertEqual(params["filename"] as? String, "/tmp/automaa-test-schedule.json")
        XCTAssertEqual(params["plan_index"] as? Int, 3)
        XCTAssertNil(params["drones"])
        XCTAssertEqual(params["threshold"] as? Double, config.plans[0].infrast.threshold)
    }

    func testCustomShiftMustStillExistInTheSelectedFileAtPreflight() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appending(path: "schedule.json")
        var config = populatedConfiguration()
        config.plans[0].infrast.mode = .customSchedule
        config.plans[0].infrast.customSchedulePath = file.path
        config.plans[0].infrast.customSchedulePlanIndex = 1
        func scheduleIssue() -> String? {
            ConfigurationValidator.readinessProblems(in: config, planID: config.plans[0].id)
                .first { $0.id.hasPrefix("plan-custom-infrast") }?.id
        }
        XCTAssertEqual(scheduleIssue(), "plan-custom-infrast-invalid")
        try Data(#"{"plans":[{"rooms":{}},{"rooms":{}}]}"#.utf8).write(to: file, options: .atomic)
        XCTAssertNil(scheduleIssue())
        try Data(#"{"plans":[{"rooms":{}}]}"#.utf8).write(to: file, options: .atomic)
        XCTAssertEqual(scheduleIssue(), "plan-custom-infrast-invalid")
        try Data("{}".utf8).write(to: file, options: .atomic)
        XCTAssertEqual(scheduleIssue(), "plan-custom-infrast-invalid")
        config.plans[0].infrast.mode = .queueRotation
        XCTAssertNil(scheduleIssue())
    }

    func testGeneratedTasksAreScopedByPlan() throws {
        let config = populatedConfiguration()
        let writer = MAAConfigurationWriter(directories: AppDirectories(root: temporaryRoot()))
        let client = config.clients[0]
        let account = client.accounts[0]

        let light = writer.taskName(planID: config.plans[0].id, clientID: client.id, accountID: account.id, task: .fight)
        let complete = writer.taskName(planID: config.plans[1].id, clientID: client.id, accountID: account.id, task: .fight)

        XCTAssertNotEqual(light, complete)
    }

    func testLaunchAgentTargetsExactlyOnePlanAndWeeklySchedule() throws {
        let root = temporaryRoot()
        var plan = AutomationPlan.completeRoutine
        plan.schedule = PlanSchedule(enabled: true, rules: [
            WeeklyScheduleRule(weekdays: [.monday, .saturday], hour: 9, minute: 15),
            WeeklyScheduleRule(weekdays: [.sunday], hour: 21, minute: 35),
        ])
        let manager = LaunchAgentManager(
            directories: AppDirectories(root: root), launchAgentsDirectory: root.appending(path: "Agents"),
            systemIntegrationEnabled: false, applicationBundleIdentifier: "dev.automaa.tests.host"
        )
        let runnerURL = root.appending(path: "Fixture.app/Contents/MacOS/AutoMAARunner")

        let payload = manager.propertyList(runnerURL: runnerURL, plan: plan)

        XCTAssertEqual(payload["Label"] as? String, manager.label(planID: plan.id))
        XCTAssertEqual(payload["AssociatedBundleIdentifiers"] as? [String], ["dev.automaa.tests.host"])
        XCTAssertEqual(payload["ProgramArguments"] as? [String], [
            runnerURL.path, "--plan", plan.id.uuidString.lowercased(),
        ])
        XCTAssertEqual(
            payload["EnvironmentVariables"] as? [String: String],
            ["AUTOMAA_RUNNER_IDENTITY": "development"]
        )
        let intervals = try XCTUnwrap(payload["StartCalendarInterval"] as? [[String: Int]])
        XCTAssertEqual(intervals, [
            ["Weekday": 1, "Hour": 9, "Minute": 15],
            ["Weekday": 6, "Hour": 9, "Minute": 15],
            ["Weekday": 0, "Hour": 21, "Minute": 35],
        ])
    }

    func testLaunchAgentInspectionUsesInjectedDirectory() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let launchAgents = root.appending(path: "LaunchAgents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: launchAgents, withIntermediateDirectories: true)
        var plan = AutomationPlan.lightRoutine
        plan.schedule = PlanSchedule(enabled: true, hour: 8, minute: 15)
        let manager = LaunchAgentManager(
            directories: AppDirectories(root: root),
            launchAgentsDirectory: launchAgents
        )
        let runnerURL = root.appending(path: "AutoMAARunner")
        let data = try PropertyListSerialization.data(
            fromPropertyList: manager.propertyList(runnerURL: runnerURL, plan: plan),
            format: .xml,
            options: 0
        )
        try data.write(to: manager.plistURL(planID: plan.id), options: .atomic)

        XCTAssertEqual(manager.installedPlanIDs, Set([plan.id]))
        XCTAssertTrue(manager.isCurrent(runnerURL: runnerURL, plan: plan))
        XCTAssertFalse(manager.isCurrent(runnerURL: root.appending(path: "MovedRunner"), plan: plan))
        plan.schedule.rules[0].minute = 16
        XCTAssertFalse(manager.isCurrent(runnerURL: runnerURL, plan: plan))
    }

    func testLaunchAgentSynchronizationRejectsDuplicateTimesBeforeWritingFiles() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let launchAgents = root.appending(path: "LaunchAgents", directoryHint: .isDirectory)
        var light = AutomationPlan.lightRoutine
        light.schedule.enabled = true
        var complete = AutomationPlan.completeRoutine
        complete.schedule = light.schedule
        let manager = LaunchAgentManager(
            directories: AppDirectories(root: root),
            launchAgentsDirectory: launchAgents,
            systemIntegrationEnabled: false
        )

        do {
            try await manager.synchronize(
                runnerURL: root.appending(path: "AutoMAARunner"),
                plans: [light, complete]
            )
            XCTFail("Expected duplicate schedule rejection")
        } catch let error as LaunchAgentError {
            XCTAssertEqual(error, .duplicateSchedule(
                first: "轻量日常",
                second: "完整日常",
                slot: WeeklyScheduleSlot(weekday: .monday, hour: 9, minute: 0)
            ))
        }
        XCTAssertTrue(manager.installedPlanIDs.isEmpty)
    }

    func testLaunchAgentAllowsSameTimeOnDifferentWeekdays() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let launchAgents = root.appending(path: "LaunchAgents", directoryHint: .isDirectory)
        var light = AutomationPlan.lightRoutine
        light.schedule = PlanSchedule(enabled: true, rules: [
            WeeklyScheduleRule(weekdays: [.monday], hour: 9),
        ])
        var complete = AutomationPlan.completeRoutine
        complete.schedule = PlanSchedule(enabled: true, rules: [
            WeeklyScheduleRule(weekdays: [.sunday], hour: 9),
        ])
        let manager = LaunchAgentManager(
            directories: AppDirectories(root: root),
            launchAgentsDirectory: launchAgents,
            systemIntegrationEnabled: false
        )

        try await manager.synchronize(
            runnerURL: root.appending(path: "AutoMAARunner"),
            plans: [light, complete]
        )

        XCTAssertEqual(manager.installedPlanIDs, Set([light.id, complete.id]))
    }

    func testWeeklyOrchestrationDryRunCreatesOnlyExpectedTemporaryAgents() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let launchAgents = root.appending(path: "LaunchAgents", directoryHint: .isDirectory)
        var routine = AutomationPlan.completeRoutine
        routine.name = "正常计划"
        routine.schedule = PlanSchedule(enabled: true, rules: [
            WeeklyScheduleRule(
                weekdays: [.monday, .tuesday, .wednesday, .thursday, .friday, .saturday],
                hour: 9
            ),
            WeeklyScheduleRule(weekdays: [.sunday], hour: 21),
        ])
        var annihilation = AutomationPlan.lightRoutine
        annihilation.name = "周日剿灭"
        annihilation.fight.stageStrategy = .fixed
        annihilation.fight.stage = FightStagePreset.annihilation.rawValue
        annihilation.schedule = PlanSchedule(enabled: true, rules: [
            WeeklyScheduleRule(weekdays: [.sunday], hour: 9),
        ])
        let manager = LaunchAgentManager(
            directories: AppDirectories(root: root),
            launchAgentsDirectory: launchAgents,
            systemIntegrationEnabled: false
        )

        try await manager.synchronize(
            runnerURL: URL(filePath: "/usr/bin/true"),
            plans: [routine, annihilation]
        )

        XCTAssertEqual(manager.installedPlanIDs, Set([routine.id, annihilation.id]))
        XCTAssertEqual(manager.installedSlots(planID: routine.id), Set(routine.schedule.slots))
        XCTAssertEqual(manager.installedSlots(planID: annihilation.id), Set(annihilation.schedule.slots))
        XCTAssertEqual(annihilation.fight.stage, "Annihilation")
        let files = try FileManager.default.contentsOfDirectory(at: launchAgents, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 2)
        let resolvedDirectory = launchAgents.resolvingSymlinksInPath().standardizedFileURL
        XCTAssertTrue(files.allSatisfy {
            $0.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL == resolvedDirectory
        })
    }

    func testLaunchAgentAcceptsMultipleTimesForOnePlanAndRejectsDuplicateSlots() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let launchAgents = root.appending(path: "LaunchAgents", directoryHint: .isDirectory)
        var plan = AutomationPlan.lightRoutine
        plan.schedule = PlanSchedule(enabled: true, rules: [
            WeeklyScheduleRule(weekdays: [.sunday], hour: 9),
            WeeklyScheduleRule(weekdays: [.sunday], hour: 21),
        ])
        let manager = LaunchAgentManager(
            directories: AppDirectories(root: root),
            launchAgentsDirectory: launchAgents,
            systemIntegrationEnabled: false
        )

        try await manager.synchronize(runnerURL: root.appending(path: "AutoMAARunner"), plans: [plan])
        XCTAssertEqual(manager.installedSlots(planID: plan.id), [
            WeeklyScheduleSlot(weekday: .sunday, hour: 9, minute: 0),
            WeeklyScheduleSlot(weekday: .sunday, hour: 21, minute: 0),
        ])
        plan.schedule.rules[1].hour = 9
        do {
            try await manager.synchronize(
                runnerURL: root.appending(path: "AutoMAARunner"),
                plans: [plan]
            )
            XCTFail("Expected duplicate slot rejection")
        } catch {
            XCTAssertEqual(
                error as? LaunchAgentError,
                .invalidSchedule(plan: "轻量日常", problem: .duplicateSlot(.init(weekday: .sunday, hour: 9, minute: 0)))
            )
        }
        XCTAssertEqual(manager.installedSlots(planID: plan.id)?.count, 2)
    }

    func testLaunchAgentSynchronizationCanRunWithoutSystemIntegration() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let launchAgents = root.appending(path: "LaunchAgents", directoryHint: .isDirectory)
        var plan = AutomationPlan.lightRoutine
        plan.schedule.enabled = true
        let manager = LaunchAgentManager(
            directories: AppDirectories(root: root),
            launchAgentsDirectory: launchAgents,
            systemIntegrationEnabled: false
        )
        let runnerURL = root.appending(path: "AutoMAARunner")

        try await manager.synchronize(runnerURL: runnerURL, plans: [plan])
        XCTAssertTrue(manager.isInstalled(planID: plan.id))

        plan.schedule.enabled = false
        try await manager.synchronize(runnerURL: runnerURL, plans: [plan])
        XCTAssertFalse(manager.isInstalled(planID: plan.id))
    }

    func testSystemLaunchAgentRejectsRunnerInTemporaryDirectoryBeforeWritingFiles() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let launchAgents = root.appending(path: "LaunchAgents", directoryHint: .isDirectory)
        var plan = AutomationPlan.lightRoutine
        plan.schedule.enabled = true
        let manager = LaunchAgentManager(
            directories: AppDirectories(root: root),
            launchAgentsDirectory: launchAgents,
            systemIntegrationEnabled: true
        )
        try FileManager.default.createDirectory(at: launchAgents, withIntermediateDirectories: true)
        let existingData = Data("existing production schedule".utf8)
        try existingData.write(to: manager.plistURL(planID: plan.id))
        let runnerURL = FileManager.default.temporaryDirectory
            .appending(path: "automaa-qa-\(UUID().uuidString)/AutoMAA.app/Contents/MacOS/AutoMAARunner")

        do {
            try await manager.synchronize(runnerURL: runnerURL, plans: [plan])
            XCTFail("Expected transient runner rejection")
        } catch {
            XCTAssertEqual(error as? LaunchAgentError, .transientRunner)
        }
        XCTAssertEqual(try Data(contentsOf: manager.plistURL(planID: plan.id)), existingData)
    }

    func testLaunchAgentRunnerIdentityChangeInvalidatesInstalledSchedule() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let launchAgents = root.appending(path: "LaunchAgents", directoryHint: .isDirectory)
        var plan = AutomationPlan.lightRoutine
        plan.schedule.enabled = true
        let runnerURL = root.appending(path: "AutoMAARunner")
        let oldManager = LaunchAgentManager(
            directories: AppDirectories(root: root),
            launchAgentsDirectory: launchAgents,
            systemIntegrationEnabled: false,
            runnerIdentity: "0.7.4-build-1"
        )

        try await oldManager.synchronize(runnerURL: runnerURL, plans: [plan])

        let updatedManager = LaunchAgentManager(
            directories: AppDirectories(root: root),
            launchAgentsDirectory: launchAgents,
            systemIntegrationEnabled: false,
            runnerIdentity: "0.7.5-build-2"
        )
        XCTAssertFalse(updatedManager.isCurrent(runnerURL: runnerURL, plan: plan))

        try await updatedManager.synchronize(runnerURL: runnerURL, plans: [plan])

        XCTAssertTrue(updatedManager.isCurrent(runnerURL: runnerURL, plan: plan))
    }

    func testGeneratedTasksSelectServerResources() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let config = populatedConfiguration()
        let writer = MAAConfigurationWriter(directories: AppDirectories(root: root))

        try writer.prepare(config)

        let first = try String(contentsOf: root.appending(path: "MAA/profiles/client-1.toml"), encoding: .utf8)
        let second = try String(contentsOf: root.appending(path: "MAA/profiles/client-2.toml"), encoding: .utf8)
        XCTAssertTrue(first.contains("preset = \"PlayCover\""))
        XCTAssertFalse(first.contains("global_resource"))
        XCTAssertFalse(second.contains("global_resource"))

        for (client, expectedClientType) in zip(config.clients, ["Official", "YoStarJP"]) {
            for plan in config.plans {
                for account in client.accounts {
                    for task in TaskKind.allCases {
                        let name = writer.taskName(
                            planID: plan.id,
                            clientID: client.id,
                            accountID: account.id,
                            task: task
                        )
                        let data = try Data(contentsOf: root.appending(path: "MAA/tasks/\(name).json"))
                        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                        XCTAssertEqual(payload["client_type"] as? String, expectedClientType)
                    }
                }
            }
        }
    }

    func testGeneratedProfileEscapesTOMLControlCharacters() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var config = populatedConfiguration()
        config.clients[0].address = "127.0.0.1:61234\n[resource]\nglobal_resource = \"Injected\"\u{1B}"

        try MAAConfigurationWriter(directories: AppDirectories(root: root)).prepare(config)

        let profile = try String(contentsOf: root.appending(path: "MAA/profiles/client-1.toml"), encoding: .utf8)
        XCTAssertTrue(profile.contains(#"address = "127.0.0.1:61234\n[resource]\nglobal_resource = \"Injected\"\u001B""#))
        XCTAssertEqual(profile.components(separatedBy: "\n[resource]\n").count, 1)
    }

    func testRemovedPlansCleanUpGeneratedFiles() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        let writer = MAAConfigurationWriter(directories: directories)
        var config = populatedConfiguration()
        let plan = config.plans[1]
        let client = config.clients[0]
        let account = client.accounts[0]
        let removedTask = writer.taskName(planID: plan.id, clientID: client.id, accountID: account.id, task: .mall)
        try writer.prepare(config)

        config.plans.removeLast()
        try writer.prepare(config)

        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "MAA/tasks/\(removedTask).json").path))
    }

    func testDuplicateProfileNamesAreRejectedBeforeGeneratingFiles() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var config = populatedConfiguration()
        let writer = MAAConfigurationWriter(directories: AppDirectories(root: root))
        for duplicate in ["client-1", "CLIENT 1"] {
            config.clients[1].profileName = duplicate
            XCTAssertThrowsError(try writer.prepare(config)) { error in
                XCTAssertEqual(error.localizedDescription, "每个客户端需要使用不同的 MAA Profile 名称")
            }
        }
    }

    func testProfileCaseChangeKeepsTheNewAddress() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let writer = MAAConfigurationWriter(directories: AppDirectories(root: root))
        var config = populatedConfiguration()
        config.clients[0].address = "127.0.0.1:61490"
        try writer.prepare(config)
        config.clients[0].profileName = "Client-1"
        config.clients[0].address = "127.0.0.1:61491"
        try writer.prepare(config)
        let profile = try String(contentsOf: root.appending(path: "MAA/profiles/Client-1.toml"), encoding: .utf8)
        XCTAssertTrue(profile.contains("address = \"127.0.0.1:61491\""))
    }

    func testConfigurationRoundTrip() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ConfigurationStore(directories: AppDirectories(root: root))
        var config = populatedConfiguration()
        config.clients[0].accounts[0].accountSelector = "unique-fragment"
        config.plans[0].infrast.drones = .combatRecord
        config.plans[1].schedule.enabled = true

        try store.save(config)

        XCTAssertEqual(try store.load(), config)
    }

    func testPreviousSchemaRequiresExplicitBackupAndReset() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        try directories.prepare()
        var payload = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(populatedConfiguration())) as? [String: Any]
        )
        payload["schemaVersion"] = 5
        var plans = try XCTUnwrap(payload["plans"] as? [[String: Any]])
        plans[0]["schedule"] = ["enabled": true, "hour": 7, "minute": 45]
        plans[1]["schedule"] = ["enabled": false, "hour": 21, "minute": 10]
        payload["plans"] = plans
        try JSONSerialization.data(withJSONObject: payload).write(to: directories.configuration)

        let store = ConfigurationStore(directories: directories)
        XCTAssertThrowsError(try store.load()) { error in
            XCTAssertEqual(error as? ConfigurationStoreError, .unsupportedSchema(5))
        }
        let recovery = try store.backupAndReset()

        XCTAssertEqual(recovery.configuration.schemaVersion, AppConfiguration.currentSchemaVersion)
        XCTAssertTrue(recovery.configuration.clients.isEmpty)
        XCTAssertEqual(recovery.configuration.plans.count, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: recovery.backupURL.path))
        let backup = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: recovery.backupURL)) as? [String: Any]
        )
        XCTAssertEqual(backup["schemaVersion"] as? Int, 5)
        XCTAssertEqual(try store.load(), recovery.configuration)
    }

    func testApplicationConfigurationLoadOwnsBackupAndResetRecovery() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        try directories.prepare()
        var payload = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(populatedConfiguration())) as? [String: Any]
        )
        payload["schemaVersion"] = 5
        try JSONSerialization.data(withJSONObject: payload).write(to: directories.configuration)

        let result = ConfigurationStore(directories: directories).loadForApplication()

        XCTAssertEqual(result.configuration.schemaVersion, AppConfiguration.currentSchemaVersion)
        XCTAssertTrue(result.configuration.clients.isEmpty)
        XCTAssertEqual(result.configuration.plans.map(\.name), ["轻量日常", "完整日常"])
        XCTAssertTrue(result.startupNotice?.contains("配置协议不兼容") == true)
        XCTAssertEqual(
            try ConfigurationStore(directories: directories).load(),
            result.configuration
        )
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).contains {
            $0.hasPrefix("config-schema-v5.backup")
        })
    }

    func testCurrentSchemaRejectsLegacyDailyScheduleShape() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        try directories.prepare()
        var payload = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(populatedConfiguration())) as? [String: Any]
        )
        var plans = try XCTUnwrap(payload["plans"] as? [[String: Any]])
        plans[0]["schedule"] = ["enabled": true, "hour": 7, "minute": 45]
        payload["plans"] = plans
        try JSONSerialization.data(withJSONObject: payload).write(to: directories.configuration)

        XCTAssertThrowsError(try ConfigurationStore(directories: directories).load())
    }

    func testPortAddressParsing() throws {
        let address = try PortAddress("127.0.0.1:61234")
        XCTAssertEqual(address.host, "127.0.0.1")
        XCTAssertEqual(address.port, "61234")
        let ipv6 = try PortAddress(" [::1]:61234 ")
        XCTAssertEqual(ipv6.host, "::1")
        XCTAssertEqual(ipv6.port, "61234")
        XCTAssertThrowsError(try PortAddress("127.0.0.1"))
        XCTAssertThrowsError(try PortAddress(":61234"))
        XCTAssertThrowsError(try PortAddress("127.0.0.1:0"))
        XCTAssertThrowsError(try PortAddress("127.0.0.1:65536"))
    }

    func testSensitiveDataRedactorMasksConfiguredSelectorsAndIdentifiers() {
        let output = "account user@example.com phone 12345678901 selector ABC-1234 path /Users/private-user/Applications/Game.app"
        let redacted = SensitiveDataRedactor.redact(output, sensitiveValues: ["abc-1234"])

        XCTAssertFalse(redacted.contains("user@example.com"))
        XCTAssertFalse(redacted.contains("12345678901"))
        XCTAssertFalse(redacted.contains("ABC-1234"))
        XCTAssertFalse(redacted.contains("private-user"))
        XCTAssertTrue(redacted.contains("[已隐藏邮箱]"))
        XCTAssertTrue(redacted.contains("[用户目录]/Applications/Game.app"))
    }

    func testActivityHistoryGroupsRunsAndKeepsLegacyEntriesReadable() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let firstRunID = UUID()
        let secondRunID = UUID()
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        let entries = [
            LogEntry(timestamp: base, level: .info, message: "旧记录"),
            LogEntry(
                timestamp: base.addingTimeInterval(100),
                level: .info,
                message: "开始第一轮",
                runID: firstRunID,
                phase: .preparing,
                progress: 0
            ),
            LogEntry(
                timestamp: base.addingTimeInterval(120),
                level: .success,
                message: "第一轮完成",
                runID: firstRunID,
                phase: .completed,
                progress: 1,
                task: .award
            ),
            LogEntry(
                timestamp: base.addingTimeInterval(200),
                level: .error,
                message: "第二轮失败",
                runID: secondRunID,
                phase: .failed,
                progress: 0.5
            ),
        ]

        let sessions = ActivityHistory.sessions(from: entries, calendar: calendar)

        XCTAssertEqual(sessions.count, 3)
        XCTAssertEqual(sessions[0].runID, secondRunID)
        XCTAssertEqual(sessions[0].errorCount, 1)
        XCTAssertEqual(sessions[1].runID, firstRunID)
        XCTAssertEqual(sessions[1].entries.map(\.message), ["开始第一轮", "第一轮完成"])
        XCTAssertEqual(sessions[1].completedTaskCount, 1)
        XCTAssertNil(sessions[2].runID)
        XCTAssertEqual(sessions[2].entries.count, 1)
        XCTAssertEqual(sessions[2].entries.first?.message, "旧记录")
    }

    func testHistoryStoreDecodesEntriesWrittenBeforeActivitySessions() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        try directories.prepare()
        let id = UUID()
        let json = """
        [{
          "id": "\(id.uuidString)",
          "timestamp": "2026-08-02T08:00:00Z",
          "level": "success",
          "message": "旧版运行完成"
        }]
        """
        try Data(json.utf8).write(to: directories.history)

        let loaded = HistoryStore(directories: directories).load()
        XCTAssertEqual(loaded.count, 1)
        let entry = try XCTUnwrap(loaded.first)

        XCTAssertEqual(entry.id, id)
        XCTAssertEqual(entry.message, "旧版运行完成")
        XCTAssertNil(entry.runID)
        XCTAssertNil(entry.phase)
        XCTAssertNil(entry.details)
    }

    func testAppendingToUndecodableHistoryPreservesTheOriginalFile() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        let store = HistoryStore(directories: directories)
        XCTAssertTrue(try store.readEntries().isEmpty)
        let first = LogEntry(level: .success, message: "已完成")
        let second = LogEntry(level: .warning, message: "有提醒")
        try store.append(first)
        try store.append(second)
        let valid = try Data(contentsOf: directories.history)
        var records = try XCTUnwrap(JSONSerialization.jsonObject(with: valid) as? [[String: Any]])
        records[1]["level"] = "unknown"
        let damaged = try JSONSerialization.data(withJSONObject: records)
        try damaged.write(to: directories.history, options: .atomic)

        let next = LogEntry(level: .info, message: "下一次运行")
        XCTAssertThrowsError(try store.readEntries())
        XCTAssertThrowsError(try store.append(next))
        XCTAssertEqual(try Data(contentsOf: directories.history), damaged)

        try valid.write(to: directories.history, options: .atomic)
        try store.append(next)
        XCTAssertEqual(try store.readEntries().map(\.id), [first.id, second.id, next.id])
    }

    @MainActor
    func testRunnerReportsHistoryWriteFailureOnceAndStillPublishesLiveEvents() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        try directories.prepare()
        let damaged = Data("invalid".utf8)
        try damaged.write(to: directories.history)
        let runtime = StubClientRuntime(closesOnForce: true)
        let runner = WorkflowRunner(directories: directories, portProbe: runtime, gameController: runtime,
                                    shutdownPolicy: .immediate, commandRunner: StubCommandRunner(),
                                    eventSink: runtime.record)
        _ = await runner.hotUpdate(cliPath: "/usr/bin/true")
        XCTAssertGreaterThan(runtime.events.count, 1)
        XCTAssertEqual(runtime.events.compactMap(\.historyWriteError).count, 1)
        XCTAssertEqual(runtime.events.last?.phase, .failed)
        XCTAssertEqual(try Data(contentsOf: directories.history), damaged)
    }

    func testDiagnosticLogStoreRedactsOutputAndKeepsItOutsideActivityHistory() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        let store = DiagnosticLogStore(directories: directories)
        let runID = UUID()
        store.begin(runID: runID)
        store.append(
            CommandResult(
                exitCode: 1,
                standardOutput: "selector private-fragment",
                standardError: "user@example.com 13800138000",
                timedOut: false
            ),
            command: "/Users/private-user/Applications/Game.app",
            runID: runID,
            sensitiveValues: ["private-fragment"]
        )

        let contents = try String(contentsOf: store.url(for: runID), encoding: .utf8)

        XCTAssertTrue(contents.contains("[用户目录]/Applications/Game.app · exit 1"))
        XCTAssertFalse(contents.contains("private-fragment"))
        XCTAssertFalse(contents.contains("private-user"))
        XCTAssertFalse(contents.contains("user@example.com"))
        XCTAssertFalse(contents.contains("13800138000"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directories.history.path))
    }

    @MainActor
    func testNotificationCenterWithoutApplicationBundleDegradesSafely() async throws {
        let center = ImportantNotificationCenter(canUseSystemCenter: false)
        let current = await center.authorizationState()
        let requested = try await center.requestAuthorization()
        let delivery = await center.postTestNotification()

        XCTAssertEqual(current, .denied)
        XCTAssertEqual(requested, .denied)
        XCTAssertEqual(delivery, .unavailable)
    }

    @MainActor
    func testWorkflowEventsShareOneRunIdentityAndStructuredPhase() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var plan = AutomationPlan.lightRoutine
        plan.policy.hotUpdateBeforeRun = false
        let client = missingClient(
            name: "缺失的测试客户端",
            path: "/Applications/Definitely-Missing-Activity-Test.app",
            port: 65528
        )
        let config = AppConfiguration(cliPath: "/usr/bin/true", clients: [client], plans: [plan])
        let directories = AppDirectories(root: root)

        _ = await WorkflowRunner(directories: directories).run(config, planID: plan.id, request: .newRound)
        let entries = HistoryStore(directories: directories).load()

        XCTAssertFalse(entries.isEmpty)
        XCTAssertEqual(Set(entries.compactMap(\.runID)).count, 1)
        XCTAssertTrue(entries.allSatisfy { $0.runID != nil && $0.phase != nil && $0.progress != nil })
        XCTAssertEqual(ActivityHistory.sessions(from: entries).count, 1)
    }

    func testWorkflowProgressDoesNotMoveBackwardAcrossContextEvents() {
        var progress = MonotonicProgress()

        XCTAssertEqual(progress.advance(to: -1), 0)
        XCTAssertEqual(progress.advance(to: 0.4), 0.4)
        XCTAssertEqual(progress.advance(to: 0), 0.4)
        XCTAssertEqual(progress.advance(to: 0.75), 0.75)
        XCTAssertEqual(progress.advance(to: 2), 1)
        XCTAssertEqual(progress.advance(to: .nan), 1)

        progress.reset()
        XCTAssertEqual(progress.value, 0)
    }

    @MainActor
    func testCoreUpdateUsesTheSameActivityAndDiagnosticPipeline() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        try directories.prepare()
        let installation = try makeFakeMAAInstallation(at: root)
        let cli = root.appending(path: "maa-cli")
        try writeFakeMAACLI(at: cli, installation: installation, body: """
        if [ "$1" = "update" ]; then
          printf '%s' '{"version":"v1.2.3","details":{"assets":[{"name":"MAA-v1.2.3-macos-runtime-universal.zip","size":1000}]}}' > "$MAA_CACHE_DIR/core-manifest-stable.json"
          /bin/dd if=/dev/zero of="$MAA_CACHE_DIR/MAA-v1.2.3-macos-runtime-universal.zip.partial" bs=250 count=1
          /bin/sleep 0.6
          printf '%s\\n' "$@" > "$MAA_CONFIG_DIR/update-arguments.txt"
          printf '%s\\n' "updated core" > "$MAA_DATA_DIR/lib/libMaaCore.dylib"
          printf '%s\\n' "updated base resource" > "$MAA_DATA_DIR/resource/version.json"
          printf '%s\\n' "Already up to date."
        fi
        """)

        var downloads: [DownloadProgress] = []
        var lastProgress: UpdateProgress?
        let succeeded = await WorkflowRunner(
            directories: directories,
            resourceProbeExecutable: installation.probe,
            updateProgressSink: { update in
                lastProgress = update
                if let download = update?.download { downloads.append(download) }
            }
        ).updateCore(cliPath: cli.path)
        let entries = HistoryStore(directories: directories).load()
        let runID = try XCTUnwrap(entries.first?.runID)
        let arguments = try String(contentsOf: directories.maaConfig.appending(path: "update-arguments.txt"), encoding: .utf8)

        XCTAssertTrue(succeeded)
        XCTAssertTrue(downloads.contains { $0.fractionCompleted == 0.25 })
        XCTAssertNil(lastProgress)
        XCTAssertEqual(arguments, "update\nstable\n--test-time\n10\n--batch\n")
        XCTAssertEqual(entries.map(\.phase), [.updating, .updating, .updating, .updating, .updating, .updating, .completed])
        XCTAssertTrue(entries.allSatisfy { $0.runID == runID })
        XCTAssertEqual(entries.last?.message, "MAA 引擎已更新，识别数据已通过校验")
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: DiagnosticLogStore(directories: directories).url(for: runID).path
        ))
        XCTAssertEqual(
            try String(contentsOf: installation.library.appending(path: "libMaaCore.dylib"), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
            "updated core"
        )
        XCTAssertEqual(
            try String(contentsOf: installation.resource.appending(path: "version.json"), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
            "updated base resource"
        )
    }

    @MainActor
    func testInterruptedCoreUpdateReusesDownloadsWithoutActivatingFailedCandidates() async throws {
        for cancelled in [true, false] {
            let root = temporaryRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            let directories = AppDirectories(root: root)
            try directories.prepare()
            let installation = try makeFakeMAAInstallation(at: root)
            let cli = root.appending(path: "maa-cli")
            let ready = directories.maaConfig.appending(path: "download-ready")
            try writeFakeMAACLI(at: cli, installation: installation, body: """
            if [ "$1" = "update" ]; then
              archive="$MAA_CACHE_DIR/MAA-v1.2.3-macos-runtime-universal.zip"
              printf '%s' '{"version":"v1.2.3","details":{"assets":[{"name":"MAA-v1.2.3-macos-runtime-universal.zip","size":100,"browser_download_url":"https://download.invalid/core.zip"}]}}' > "$MAA_CACHE_DIR/core-manifest-stable.json"
              if [ ! -f "$MAA_CONFIG_DIR/download-ready" ]; then
                /bin/dd if=/dev/zero of="$archive\(cancelled ? ".partial" : "")" bs=\(cancelled ? 25 : 100) count=1 2>/dev/null
                printf '%s' 'unverified core' > "$MAA_DATA_DIR/lib/libMaaCore.dylib"
                /usr/bin/touch "$MAA_CONFIG_DIR/download-ready"
                \(cancelled ? "/bin/sleep 30" : "printf '%s' 'failed to update resource repository'; exit 0")
              else
                /usr/bin/wc -c < "$archive\(cancelled ? ".partial" : "")" > "$MAA_CONFIG_DIR/reused-bytes"
                printf '%s' 'updated core' > "$MAA_DATA_DIR/lib/libMaaCore.dylib"
              fi
            fi
            """)
            let runtime = StubClientRuntime(closesOnForce: true)
            func runner() -> WorkflowRunner {
                WorkflowRunner(directories: directories, portProbe: runtime, gameController: runtime,
                               shutdownPolicy: .immediate, resourceProbeExecutable: installation.probe,
                               coreReleaseManifestFetcher: DownloadManifestFetcher())
            }
            let first = Task { await runner().updateCore(cliPath: cli.path) }
            if cancelled {
                let limit = ContinuousClock.now.advanced(by: .seconds(5))
                while !FileManager.default.fileExists(atPath: ready.path), ContinuousClock.now < limit {
                    try await Task.sleep(for: .milliseconds(10))
                }
                XCTAssertTrue(FileManager.default.fileExists(atPath: ready.path))
                first.cancel()
            }
            let firstSucceeded = await first.value
            XCTAssertFalse(firstSucceeded)
            XCTAssertEqual(try String(contentsOf: installation.library.appending(path: "libMaaCore.dylib"), encoding: .utf8), "fake MaaCore")
            XCTAssertTrue(HistoryStore(directories: directories).load().last?.details?.contains("已保留") == true)
            XCTAssertFalse(ProcessLock.isHeld(at: directories.lock))
            let secondSucceeded = await runner().updateCore(cliPath: cli.path)
            XCTAssertTrue(secondSucceeded)
            let reused = try String(contentsOf: directories.maaConfig.appending(path: "reused-bytes"), encoding: .utf8)
            XCTAssertEqual(Int(reused.trimmingCharacters(in: .whitespacesAndNewlines)), cancelled ? 25 : 100)
            XCTAssertEqual(try String(contentsOf: installation.library.appending(path: "libMaaCore.dylib"), encoding: .utf8), "updated core")
            XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: installation.data.path).contains {
                $0.hasPrefix(".automaa-update-")
            })
        }
    }

    private struct DownloadManifestFetcher: MAACoreReleaseManifestFetching {
        func manifest(at url: URL) async throws -> MAACoreReleaseManifest {
            .init(version: "v1.2.3", details: .init(assets: [
                .init(name: "MAA-v1.2.3-macos-runtime-universal.zip", size: 100,
                      browserDownloadURL: "https://download.invalid/core.zip", mirrors: [])
            ]))
        }
    }

    private struct WaitingManifestFetcher: MAACoreReleaseManifestFetching {
        let marker: URL

        func manifest(at url: URL) async throws -> MAACoreReleaseManifest {
            try Data().write(to: marker)
            try await Task.sleep(for: .seconds(30))
            throw URLError(.timedOut)
        }
    }

    @MainActor
    func testCancelledCacheRevalidationNeverFinalizesTheUnverifiedCopy() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        try directories.prepare()
        let installation = try makeFakeMAAInstallation(at: root)
        let paths = MAAInstallationPaths(data: installation.data, cache: installation.cache, library: installation.library,
                                         resource: installation.resource, hotUpdate: installation.hotUpdate)
        let source = try MAACoreReleaseManifestEndpoint.url(channel: .stable, configurationData: nil)
        let archive = "MAA-v1.2.3-macos-runtime-universal.zip"
        let original: URL
        do {
            let cache = try MAADownloadCache(paths: paths, manifestURL: source, channel: .stable)
            original = cache.directory
            try Data("""
            {"version":"v1.2.3","details":{"assets":[{"name":"\(archive)","size":100,"browser_download_url":"https://download.invalid/core.zip"}]}}
            """.utf8).write(to: cache.manifestFile)
            try Data(repeating: 1, count: 100).write(to: original.appending(path: archive))
            try await cache.finish()
        }
        let originalDigest = try Data(contentsOf: original.appending(path: "integrity.json"))
        let cli = root.appending(path: "maa-cli")
        try writeFakeMAACLI(at: cli, installation: installation, body: "exit 1")
        let runtime = StubClientRuntime(closesOnForce: true)
        let marker = root.appending(path: "checking-source")
        let task = Task {
            await WorkflowRunner(directories: directories, portProbe: runtime, gameController: runtime,
                                 shutdownPolicy: .immediate, resourceProbeExecutable: installation.probe,
                                 coreReleaseManifestFetcher: WaitingManifestFetcher(marker: marker)).updateCore(cliPath: cli.path)
        }
        defer { task.cancel() }
        let limit = ContinuousClock.now + .seconds(5)
        while !FileManager.default.fileExists(atPath: marker.path), ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
        let attempts = try FileManager.default.contentsOfDirectory(at: original.deletingLastPathComponent(),
                                                                  includingPropertiesForKeys: nil)
        let unverified = try XCTUnwrap(attempts.first { $0.lastPathComponent != original.lastPathComponent
            && FileManager.default.fileExists(atPath: $0.appending(path: archive).path) })
        try Data(repeating: 2, count: 100).write(to: unverified.appending(path: archive))
        task.cancel()
        let succeeded = await task.value
        XCTAssertFalse(succeeded)
        XCTAssertEqual(HistoryStore(directories: directories).load().last?.phase, .cancelled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: unverified.path))
        XCTAssertEqual(try Data(contentsOf: original.appending(path: "integrity.json")), originalDigest)
        XCTAssertEqual(try Data(contentsOf: original.appending(path: archive)), Data(repeating: 1, count: 100))
        XCTAssertFalse(ProcessLock.isHeld(at: directories.lock))
    }

    @MainActor
    func testCoreProbeTimeoutKeepsDownloadForValidationOnRetry() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        try directories.prepare()
        let installation = try makeFakeMAAInstallation(at: root)
        try FileManager.default.createDirectory(at: installation.resource.appending(path: "global/YoStarJP/resource"),
                                                withIntermediateDirectories: true)
        let cli = root.appending(path: "maa-cli")
        try writeFakeMAACLI(at: cli, installation: installation, body: """
        if [ "$1" = "update" ]; then
          archive="$MAA_CACHE_DIR/MAA-v1.2.3-macos-runtime-universal.zip"
          if [ ! -f "$archive" ]; then
            printf '%s' '{"version":"v1.2.3","details":{"assets":[{"name":"MAA-v1.2.3-macos-runtime-universal.zip","size":100,"browser_download_url":"https://download.invalid/core.zip"}]}}' > "$MAA_CACHE_DIR/core-manifest-stable.json"
            /bin/dd if=/dev/zero of="$archive" bs=100 count=1 2>/dev/null
            echo download >> "$MAA_CONFIG_DIR/downloads"
          fi
          printf '%s' 'candidate' > "$MAA_DATA_DIR/lib/libMaaCore.dylib"
        fi
        """)
        let runtime = StubClientRuntime(closesOnForce: true)
        func runner(timeout: TimeInterval) -> WorkflowRunner {
            WorkflowRunner(directories: directories, portProbe: runtime, gameController: runtime, shutdownPolicy: .immediate,
                           resourceProbeExecutable: installation.probe, resourceProbeTimeout: timeout,
                           coreReleaseManifestFetcher: DownloadManifestFetcher())
        }
        try Data("#!/bin/sh\nexec /bin/sleep 30\n".utf8).write(to: installation.probe)
        let first = await runner(timeout: 0.1).updateCore(cliPath: cli.path)
        XCTAssertFalse(first)
        let entry = HistoryStore(directories: directories).load().last
        XCTAssertTrue(entry?.details?.contains("资源校验超时") == true)
        XCTAssertTrue(entry?.details?.contains("已保留完整引擎包") == true)
        XCTAssertEqual(try String(contentsOf: installation.library.appending(path: "libMaaCore.dylib"), encoding: .utf8), "fake MaaCore")

        let probes = root.appending(path: "probes")
        try Data("#!/bin/sh\nshift 2\necho \"$*\" >> '\(probes.path)'\n".utf8).write(to: installation.probe)
        let second = await runner(timeout: 30).updateCore(cliPath: cli.path)
        XCTAssertTrue(second)
        XCTAssertEqual(try String(contentsOf: directories.maaConfig.appending(path: "downloads"), encoding: .utf8), "download\n")
        let combinations = try String(contentsOf: probes, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(combinations.count, 2)
        XCTAssertEqual(combinations.filter { $0.contains("global/YoStarJP") }.count, 1)
    }

    @MainActor
    func testStalledCoreDownloadRetriesOnceWithoutAProgressConsumer() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        try directories.prepare()
        let installation = try makeFakeMAAInstallation(at: root)
        let cli = root.appending(path: "maa-cli")
        try writeFakeMAACLI(at: cli, installation: installation, body: """
        if [ "$1" = "update" ]; then
          printf '%s' '{"version":"v1.2.3","details":{"assets":[{"name":"MAA-v1.2.3-macos-runtime-universal.zip","size":100,"browser_download_url":"https://download.invalid/core.zip"}]}}' > "$MAA_CACHE_DIR/core-manifest-stable.json"
          archive="$MAA_CACHE_DIR/MAA-v1.2.3-macos-runtime-universal.zip.partial"
          if [ ! -f "$archive" ]; then /bin/dd if=/dev/zero bs=25 count=1 of="$archive" 2>/dev/null; fi
          printf '%s\\n' 'attempt' >> "$MAA_CONFIG_DIR/download-attempts"
          /bin/sleep 30
        fi
        """)
        let runtime = StubClientRuntime(closesOnForce: true)
        let succeeded = await WorkflowRunner(
            directories: directories, portProbe: runtime, gameController: runtime,
            shutdownPolicy: .immediate, maintenanceRetryDelay: .zero,
            maintenanceDownloadStallTimeout: 0.05,
            resourceProbeExecutable: installation.probe
        ).updateCore(cliPath: cli.path)
        XCTAssertFalse(succeeded)
        let attempts = try String(contentsOf: directories.maaConfig.appending(path: "download-attempts"), encoding: .utf8)
        XCTAssertEqual(attempts, "attempt\nattempt\n")
        let entries = HistoryStore(directories: directories).load()
        XCTAssertEqual(entries.filter { $0.message.contains("自动重试") }.count, 1)
        XCTAssertEqual(entries.last?.phase, .failed)
        XCTAssertTrue(entries.last?.details?.contains("没有新增数据") == true)
        XCTAssertTrue(entries.last?.message.contains("已保留") == true)
        XCTAssertEqual(try String(contentsOf: installation.library.appending(path: "libMaaCore.dylib"), encoding: .utf8), "fake MaaCore")
        XCTAssertFalse(ProcessLock.isHeld(at: directories.lock))
        XCTAssertFalse(ProcessLock.isHeld(at: installation.cache.appending(path: ".automaa-downloads/.lock")))
    }

    @MainActor
    func testStableCoreUpdateDefersWhenInstalledPrereleaseIsNewer() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        try directories.prepare()
        let installation = try makeFakeMAAInstallation(at: root)
        let cli = root.appending(path: "maa-cli")
        try writeFakeMAACLI(
            at: cli,
            installation: installation,
            coreVersion: "v6.17.0-beta.6",
            body: """
            if [ "$1" = "update" ]; then
              /usr/bin/touch "$MAA_CONFIG_DIR/unexpected-update"
            fi
            """
        )
        let fetcher = StubMAACoreReleaseManifestFetcher(
            version: "v6.16.8",
            transientFailures: 1
        )
        let runtime = StubClientRuntime(closesOnForce: true)

        let succeeded = await WorkflowRunner(
            directories: directories,
            portProbe: runtime,
            gameController: runtime,
            shutdownPolicy: .immediate,
            maintenanceRetryDelay: .zero,
            coreReleaseManifestFetcher: fetcher
        ).updateCore(cliPath: cli.path)
        let entries = HistoryStore(directories: directories).load()

        XCTAssertTrue(succeeded)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: directories.maaConfig.appending(path: "unexpected-update").path
        ))
        XCTAssertEqual(entries.map(\.phase), [.updating, .updating, .completed])
        XCTAssertTrue(entries.contains { $0.message.contains("临时网络问题") })
        XCTAssertEqual(entries.last?.level, .success)
        XCTAssertTrue(entries.last?.message.contains("重试后确认") == true)
        XCTAssertTrue(entries.last?.message.contains("v6.16.8") == true)
        XCTAssertTrue(entries.last?.message.contains("v6.17.0-beta.6") == true)
        let requestedURLs = await fetcher.requestedURLs()
        XCTAssertEqual(requestedURLs, Array(
            repeating: URL(string: "https://api.maa.plus/MaaAssistantArknights/api/version/stable.json")!,
            count: 2
        ))
    }

    @MainActor
    func testStableCoreUpdateProceedsWhenStableHasPassedInstalledPrerelease() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        try directories.prepare()
        let installation = try makeFakeMAAInstallation(at: root)
        let cli = root.appending(path: "maa-cli")
        try writeFakeMAACLI(
            at: cli,
            installation: installation,
            coreVersion: "v6.17.0-beta.6",
            body: """
            if [ "$1" = "update" ]; then
              printf '%s\\n' "$@" > "$MAA_CONFIG_DIR/update-arguments.txt"
            fi
            """
        )
        let fetcher = StubMAACoreReleaseManifestFetcher(version: "v6.17.0")
        let runtime = StubClientRuntime(closesOnForce: true)

        let succeeded = await WorkflowRunner(
            directories: directories,
            portProbe: runtime,
            gameController: runtime,
            shutdownPolicy: .immediate,
            resourceProbeExecutable: installation.probe,
            coreReleaseManifestFetcher: fetcher
        ).updateCore(cliPath: cli.path)
        let arguments = try String(
            contentsOf: directories.maaConfig.appending(path: "update-arguments.txt"),
            encoding: .utf8
        )

        XCTAssertTrue(succeeded)
        XCTAssertEqual(arguments, "update\nstable\n--test-time\n10\n--batch\n")
        let requestedURLs = await fetcher.requestedURLs()
        XCTAssertEqual(requestedURLs.count, 1)
    }

    @MainActor
    func testStableCoreUpdatePreflightUsesTheConfiguredManifestAPI() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        try directories.prepare()
        let installation = try makeFakeMAAInstallation(at: root)
        try Data("[core]\napi_url = \"https://mirror.example/versions/\"\n".utf8).write(
            to: directories.maaConfig.appending(path: "cli.toml")
        )
        let cli = root.appending(path: "maa-cli")
        try writeFakeMAACLI(
            at: cli,
            installation: installation,
            coreVersion: "v6.17.0-beta.6",
            body: """
            if [ "$1" = "convert" ]; then
              printf '%s\\n' '{"core":{"api_url":"https://mirror.example/versions/"}}'
              exit 0
            fi
            """
        )
        let fetcher = StubMAACoreReleaseManifestFetcher(version: "v6.16.8")
        let runtime = StubClientRuntime(closesOnForce: true)

        let succeeded = await WorkflowRunner(
            directories: directories,
            portProbe: runtime,
            gameController: runtime,
            shutdownPolicy: .immediate,
            coreReleaseManifestFetcher: fetcher
        ).updateCore(cliPath: cli.path)
        let requestedURLs = await fetcher.requestedURLs()

        XCTAssertTrue(succeeded)
        XCTAssertEqual(requestedURLs, [
            URL(string: "https://mirror.example/versions/stable.json")!,
        ])
    }

    func testMAASemanticVersionOrdersPrereleasesBeforeTheMatchingStableVersion() throws {
        let olderStable = try XCTUnwrap(MAASemanticVersion("v6.16.8"))
        let beta = try XCTUnwrap(MAASemanticVersion("6.17.0-beta.6"))
        let laterBeta = try XCTUnwrap(MAASemanticVersion("6.17.0-beta.10"))
        let stable = try XCTUnwrap(MAASemanticVersion("6.17.0"))

        XCTAssertLessThan(olderStable, beta)
        XCTAssertLessThan(beta, laterBeta)
        XCTAssertLessThan(laterBeta, stable)
        XCTAssertTrue(beta.isPrerelease)
        XCTAssertFalse(stable.isPrerelease)
    }

    @MainActor
    func testMaintenanceUpdateRetriesOneTransientNetworkFailure() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        try directories.prepare()
        let installation = try makeFakeMAAInstallation(at: root)
        let cli = root.appending(path: "maa-cli")
        try writeFakeMAACLI(at: cli, installation: installation, body: """
        attempts="$MAA_CONFIG_DIR/update-attempts.txt"
        count=0
        if [ -f "$attempts" ]; then
          count="$(/bin/cat "$attempts")"
        fi
        count=$((count + 1))
        printf '%s\\n' "$count" > "$attempts"
        if [ "$count" -eq 1 ]; then
          printf '%s\\n' "fatal: Failed to connect to github.com: Couldn't connect to server" >&2
          exit 1
        fi
        printf '%s\\n' "updated core" > "$MAA_DATA_DIR/lib/libMaaCore.dylib"
        """)
        let runtime = StubClientRuntime(closesOnForce: true)
        let runner = WorkflowRunner(
            directories: directories,
            portProbe: runtime,
            gameController: runtime,
            shutdownPolicy: .immediate,
            maintenanceRetryDelay: .zero,
            resourceProbeExecutable: installation.probe,
            eventSink: runtime.record
        )

        let succeeded = await runner.updateCore(cliPath: cli.path)
        let attempts = try String(
            contentsOf: directories.maaConfig.appending(path: "update-attempts.txt"),
            encoding: .utf8
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        let entries = HistoryStore(directories: directories).load()

        XCTAssertTrue(succeeded)
        XCTAssertEqual(attempts, "2")
        XCTAssertEqual(entries.map(\.phase), [.updating, .updating, .updating, .updating, .updating, .updating, .updating, .completed])
        XCTAssertEqual(entries[1].level, .info)
        XCTAssertTrue(entries.contains { $0.message.contains("临时网络问题") })
        XCTAssertEqual(entries.last?.message, "MAA 引擎重试后已更新，识别数据已通过校验")
    }

    @MainActor
    func testBetaCoreUpdateRequiresAnExplicitChannel() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        try directories.prepare()
        let installation = try makeFakeMAAInstallation(at: root)
        let cli = root.appending(path: "maa-cli")
        try writeFakeMAACLI(at: cli, installation: installation, body: """
        if [ "$1" = "update" ]; then
          printf '%s\\n' "$@" > "$MAA_CONFIG_DIR/update-arguments.txt"
          printf '%s\\n' "updated core" > "$MAA_DATA_DIR/lib/libMaaCore.dylib"
        fi
        """)

        let succeeded = await WorkflowRunner(
            directories: directories,
            resourceProbeExecutable: installation.probe
        ).updateCore(
            cliPath: cli.path,
            channel: .beta
        )
        let arguments = try String(
            contentsOf: directories.maaConfig.appending(path: "update-arguments.txt"),
            encoding: .utf8
        )
        let entries = HistoryStore(directories: directories).load()

        XCTAssertTrue(succeeded)
        XCTAssertEqual(arguments, "update\nbeta\n--test-time\n10\n--batch\n")
        XCTAssertEqual(entries.last?.message, "MAA Beta 引擎已更新，识别数据已通过校验")
    }

    @MainActor
    func testCoreUpdateReportsAlreadyCurrentWithoutClaimingItChanged() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        try directories.prepare()
        let installation = try makeFakeMAAInstallation(at: root)
        let cli = root.appending(path: "maa-cli")
        try writeFakeMAACLI(at: cli, installation: installation, body: """
        if [ "$1" = "update" ]; then
          printf '%s\\n' "Already up to date."
        fi
        """)
        let runner = WorkflowRunner(
            directories: directories,
            resourceProbeExecutable: installation.probe
        )

        let stableSucceeded = await runner.updateCore(cliPath: cli.path)
        let betaSucceeded = await runner.updateCore(cliPath: cli.path, channel: .beta)

        let messages = HistoryStore(directories: directories).load()
            .filter { $0.phase == .completed }
            .map(\.message)
        XCTAssertTrue(stableSucceeded)
        XCTAssertTrue(betaSucceeded)
        XCTAssertEqual(messages, [
            "MAA 引擎未变，识别数据已同步并通过校验",
            "MAA Beta 引擎未变，识别数据已同步并通过校验",
        ])
    }

    func testResourceProbeRejectsAnUnreadableCoreWithoutInspectingResourceJSON() {
        XCTAssertThrowsError(try MAACoreResourceProbe.validate(
            libraryURL: URL(filePath: "/tmp/automaa-tests-missing-libMaaCore.dylib"),
            userDirectory: temporaryRoot(),
            resourceRoots: [temporaryRoot()]
        )) { error in
            XCTAssertTrue(error.localizedDescription.contains("动态库不存在"))
        }
    }

    func testComponentReplacementRestoresEarlierTargetsWhenCommitFails() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let firstSource = root.appending(path: "first-candidate")
        let firstTarget = root.appending(path: "first-current")
        let secondSource = root.appending(path: "second-candidate")
        let blockedParent = root.appending(path: "not-a-directory")
        try Data("new".utf8).write(to: firstSource)
        try Data("old".utf8).write(to: firstTarget)
        try Data("candidate".utf8).write(to: secondSource)
        try Data("blocker".utf8).write(to: blockedParent)

        XCTAssertThrowsError(try FileReplacementTransaction.commit([
            .init(source: firstSource, target: firstTarget),
            .init(source: secondSource, target: blockedParent.appending(path: "target")),
        ]))

        XCTAssertEqual(try String(contentsOf: firstTarget, encoding: .utf8), "old")
    }

    @MainActor
    func testStableCoreUpdateReportsAnIncompatibleHotUpdate() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        try directories.prepare()
        let installation = try makeFakeMAAInstallation(at: root)
        let cli = root.appending(path: "maa-cli")
        try writeFakeMAACLI(at: cli, installation: installation, body: """
        if [ "$1" = "update" ]; then
          /usr/bin/touch "$MAA_DATA_DIR/MaaResource/resource/incompatible"
        fi
        """)

        let succeeded = await WorkflowRunner(
            directories: directories,
            resourceProbeExecutable: installation.probe
        ).updateCore(cliPath: cli.path)
        let entries = HistoryStore(directories: directories).load()

        XCTAssertFalse(succeeded)
        XCTAssertEqual(entries.map(\.phase), [.updating, .updating, .updating, .updating, .failed])
        XCTAssertTrue(entries.last?.message.contains("稳定通道") == true)
        XCTAssertTrue(entries.last?.details?.contains("更新 Beta") == true)
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: installation.hotUpdate.appending(path: "resource/incompatible").path
        ))
    }

    @MainActor
    func testHotUpdateReportsIncompatibilityWithoutChangingTheResourceAgain() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        try directories.prepare()
        let installation = try makeFakeMAAInstallation(at: root)
        let original = try Data(contentsOf: installation.hotUpdate.appending(path: "resource/version.json"))
        let cli = root.appending(path: "maa-cli")
        try writeFakeMAACLI(at: cli, installation: installation, body: """
        if [ "$1" = "hot-update" ]; then
          /usr/bin/touch "$MAA_DATA_DIR/MaaResource/resource/incompatible"
        fi
        """)

        let succeeded = await WorkflowRunner(
            directories: directories,
            resourceProbeExecutable: installation.probe
        ).hotUpdate(cliPath: cli.path)
        let entries = HistoryStore(directories: directories).load()

        XCTAssertFalse(succeeded)
        XCTAssertEqual(entries.map(\.phase), [.updating, .updating, .updating, .updating, .failed])
        XCTAssertTrue(entries.last?.details?.contains("候选组件没有启用") == true)
        XCTAssertEqual(
            try Data(contentsOf: installation.hotUpdate.appending(path: "resource/version.json")),
            original
        )
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: installation.hotUpdate.appending(path: "resource/incompatible").path
        ))
    }

    @MainActor
    func testHotUpdateActivatesAValidatedCandidate() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        try directories.prepare()
        let installation = try makeFakeMAAInstallation(at: root)
        let cli = root.appending(path: "maa-cli")
        try writeFakeMAACLI(at: cli, installation: installation, body: """
        if [ "$1" = "hot-update" ]; then
          printf '%s\\n' "validated candidate" > "$MAA_DATA_DIR/MaaResource/resource/version.json"
        fi
        """)

        let succeeded = await WorkflowRunner(
            directories: directories,
            resourceProbeExecutable: installation.probe
        ).hotUpdate(cliPath: cli.path)

        XCTAssertTrue(succeeded)
        XCTAssertEqual(
            try String(
                contentsOf: installation.hotUpdate.appending(path: "resource/version.json"),
                encoding: .utf8
            ).trimmingCharacters(in: .whitespacesAndNewlines),
            "validated candidate"
        )
    }

    @MainActor
    func testResourceUpdateHistoryRecordsOnlyActivatedRevisions() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        try directories.prepare()
        let installation = try makeFakeMAAInstallation(at: root)
        let git = installation.hotUpdate.appending(path: ".git")
        try FileManager.default.createDirectory(at: git, withIntermediateDirectories: true)
        let old = String(repeating: "a", count: 40), new = String(repeating: "b", count: 40)
        try Data(old.utf8).write(to: git.appending(path: "HEAD"))
        try Data("[remote \"origin\"]\nurl = https://github.com/example/resources.git\n".utf8)
            .write(to: git.appending(path: "config"))
        let cli = root.appending(path: "maa-cli")
        try writeFakeMAACLI(at: cli, installation: installation, body: """
        if [ "$1" = "hot-update" ]; then
          printf '%s' '\(new)' > "$MAA_DATA_DIR/MaaResource/.git/HEAD"
        fi
        """)
        let succeeded = await WorkflowRunner(directories: directories, resourceProbeExecutable: installation.probe)
            .hotUpdate(cliPath: cli.path)
        XCTAssertTrue(succeeded)
        let information = HistoryStore(directories: directories).load().compactMap(\.updateInformation)
        XCTAssertEqual(information.count, 2)
        XCTAssertEqual(information[0].before.recognitionData.revision, old)
        XCTAssertNil(information[0].after)
        XCTAssertEqual(information[1].after?.recognitionData.revision, new)
        XCTAssertEqual(information[0].id, information[1].id)
        XCTAssertNotNil(information[1].resourceComparisonURL)
        XCTAssertEqual(try String(contentsOf: git.appending(path: "HEAD"), encoding: .utf8), new)
    }

    @MainActor
    func testCancellationDuringResourceValidationDoesNotActivateOrReportIncompatibility() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        try directories.prepare()
        let installation = try makeFakeMAAInstallation(at: root)
        let marker = root.appending(path: "probe-started")
        try Data("""
        #!/bin/sh
        /usr/bin/touch "\(marker.path)"
        /bin/sleep 30
        """.utf8).write(to: installation.probe)
        let cli = root.appending(path: "maa-cli")
        try writeFakeMAACLI(at: cli, installation: installation, body: """
        printf '%s' 'candidate' > "$MAA_DATA_DIR/MaaResource/resource/version.json"
        """)
        let task = Task {
            await WorkflowRunner(directories: directories, resourceProbeExecutable: installation.probe)
                .hotUpdate(cliPath: cli.path)
        }
        for _ in 0..<400 {
            if FileManager.default.fileExists(atPath: marker.path) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
        task.cancel()
        let succeeded = await task.value
        XCTAssertFalse(succeeded)
        let entries = HistoryStore(directories: directories).load()
        XCTAssertEqual(entries.last?.phase, .cancelled)
        XCTAssertFalse(entries.contains { $0.phase == .failed || $0.message.contains("不兼容") })
        XCTAssertTrue(entries.compactMap(\.updateInformation).allSatisfy { $0.after == nil })
        XCTAssertEqual(try String(contentsOf: installation.hotUpdate.appending(path: "resource/version.json"), encoding: .utf8), "hot")
        XCTAssertFalse(ProcessLock.isHeld(at: directories.lock))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: installation.data.path).contains {
            $0.hasPrefix(".automaa-update-")
        })
    }

    @MainActor
    func testResourceRetrySharesOneDeadlineAndLeavesInstallationUnchanged() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        try directories.prepare()
        let installation = try makeFakeMAAInstallation(at: root)
        let cli = root.appending(path: "maa-cli")
        try writeFakeMAACLI(at: cli, installation: installation, body: "exit 0")
        let runtime = StubClientRuntime(closesOnForce: true)
        let commands = MaintenanceDeadlineCommandRunner()
        let runner = WorkflowRunner(
            directories: directories,
            portProbe: runtime,
            gameController: runtime,
            shutdownPolicy: .immediate,
            commandRunner: commands,
            maintenanceRetryDelay: .milliseconds(50),
            resourceProbeExecutable: installation.probe
        )
        let succeeded = await runner.hotUpdate(cliPath: cli.path)
        XCTAssertFalse(succeeded)
        let limits = await commands.timeLimits
        XCTAssertEqual(limits.count, 2)
        XCTAssertLessThan(limits[0], MAAUpdateContext.manual.timeout(for: .resources))
        XCTAssertGreaterThan(limits[0], 19 * 60)
        XCTAssertLessThan(limits[1], limits[0] - 0.04)
        let entries = HistoryStore(directories: directories).load()
        XCTAssertEqual(entries.filter { $0.message.contains("自动重试") }.count, 1)
        XCTAssertEqual(entries.last?.phase, .failed)
        XCTAssertTrue(entries.last?.details?.contains("上限（含重试）") == true)
        XCTAssertEqual(try String(contentsOf: installation.hotUpdate.appending(path: "resource/version.json"), encoding: .utf8), "hot")
        XCTAssertFalse(ProcessLock.isHeld(at: directories.lock))
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: installation.data.path).contains {
            $0.hasPrefix(".automaa-update-")
        })
    }

    func testUpdateDeadlineCancelsSlowWork() async throws {
        do {
            let _: Bool = try await UpdateDeadline(timeout: 0.05).perform(operation: "测试更新") {
                try await Task.sleep(for: .seconds(30))
                return true
            }
            XCTFail("更新应到期退出")
        } catch let error as UpdateTimeoutError {
            XCTAssertEqual(error.operation, "测试更新")
        }
    }

    @MainActor
    func testCancellingPreRunResourceUpdateNeverStartsAClientOrWritesCheckpoints() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        try directories.prepare()
        let installation = try makeFakeMAAInstallation(at: root)
        let marker = directories.maaConfig.appending(path: "download-started")
        let cli = root.appending(path: "maa-cli")
        try writeFakeMAACLI(at: cli, installation: installation, body: """
        /usr/bin/touch "\(marker.path)"
        /bin/sleep 30
        """)
        var plan = AutomationPlan.lightRoutine
        plan.policy.hotUpdateBeforeRun = true
        let client = missingClient(name: "测试客户端", path: root.appending(path: "Missing.app").path, port: 65526)
        let configuration = AppConfiguration(cliPath: cli.path, clients: [client], plans: [plan])
        let runtime = StubClientRuntime(closesOnForce: true)
        let runner = WorkflowRunner(directories: directories, portProbe: runtime, gameController: runtime,
                                    shutdownPolicy: .immediate, resourceProbeExecutable: installation.probe,
                                    eventSink: runtime.record)
        let task = Task { await runner.run(configuration, planID: plan.id, request: .newRound) }
        for _ in 0..<400 {
            if FileManager.default.fileExists(atPath: marker.path) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
        task.cancel()
        let report = await task.value
        XCTAssertTrue(report.cancelled)
        XCTAssertNil(report.fatalError)
        XCTAssertEqual(report.runSummary?.completedSteps, 0)
        XCTAssertEqual(report.unexecutedSteps, report.totalSteps)
        XCTAssertFalse(runtime.events.contains { $0.phase == .launching || $0.phase == .failed })
        XCTAssertEqual(runtime.events.last?.phase, .cancelled)
        XCTAssertFalse(ProcessLock.isHeld(at: directories.lock))
    }

    func testCommandTimeoutIsDistinctFromCancellation() async throws {
        let result = try await CommandRunner().run(executable: "/bin/sleep", arguments: ["30"], timeout: 0.05)
        XCTAssertTrue(result.timedOut)
        XCTAssertFalse(result.cancelled)
        XCTAssertNotEqual(result.exitCode, 0)
    }

    func testCancelledCommandDoesNotLaunchAndStopsItsChildProcesses() async throws {
        let root = temporaryRoot()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let marker = root.appending(path: "child-pid")
        let task = Task {
            try await CommandRunner().run(
                executable: "/bin/sh",
                arguments: ["-c", "sleep 30 & echo $! > '\(marker.path)'; wait"],
                timeout: 30
            )
        }
        for _ in 0..<300 {
            if FileManager.default.fileExists(atPath: marker.path) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let child = try XCTUnwrap(Int32(String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        task.cancel()
        let result = try await task.value
        XCTAssertTrue(result.cancelled)
        XCTAssertFalse(result.timedOut)
        XCTAssertEqual(kill(child, 0), -1)

        let neverLaunched = root.appending(path: "unexpected-launch")
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await CommandRunner().run(executable: "/usr/bin/touch", arguments: [neverLaunched.path])
        }
        do {
            _ = try await cancelled.value
            XCTFail("取消任务不应启动命令")
        } catch is CancellationError { }
        XCTAssertFalse(FileManager.default.fileExists(atPath: neverLaunched.path))
    }

    @MainActor
    func testIncompatibleHotUpdateStopsBeforeOpeningAnyClient() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        try directories.prepare()
        let installation = try makeFakeMAAInstallation(at: root)
        try Data().write(to: installation.hotUpdate.appending(path: "resource/incompatible"))
        let cli = root.appending(path: "maa-cli")
        try writeFakeMAACLI(at: cli, installation: installation, body: "exit 0")
        var plan = AutomationPlan.lightRoutine
        plan.policy.hotUpdateBeforeRun = false
        let client = missingClient(
            name: "不应启动的测试客户端",
            path: "/Applications/Definitely-Missing-Compatibility-Test.app",
            port: 65527
        )
        let configuration = AppConfiguration(cliPath: cli.path, clients: [client], plans: [plan])
        let runtime = StubClientRuntime(closesOnForce: true)
        let runner = WorkflowRunner(
            directories: directories,
            portProbe: runtime,
            gameController: runtime,
            shutdownPolicy: .immediate,
            resourceProbeExecutable: installation.probe,
            eventSink: runtime.record
        )

        let report = await runner.run(configuration, planID: plan.id, request: .newRound)

        XCTAssertTrue(report.fatalError?.contains("MaaCore 无法完整加载") == true)
        XCTAssertEqual(report.unexecutedSteps, report.totalSteps)
        XCTAssertFalse(runtime.events.contains { $0.phase == .launching })
        XCTAssertTrue(runtime.terminationRequests.isEmpty)
    }

    func testMaintenanceRetryClassifierRejectsNonNetworkFailuresAndCancellation() {
        XCTAssertTrue(MAAMaintenanceFailureClassifier.isTransientNetworkFailure(.init(
            exitCode: 1,
            standardOutput: "",
            standardError: "Could not resolve host: github.com",
            timedOut: false
        )))
        XCTAssertFalse(MAAMaintenanceFailureClassifier.isTransientNetworkFailure(.init(
            exitCode: 1,
            standardOutput: "",
            standardError: "checksum mismatch",
            timedOut: false
        )))
        XCTAssertFalse(MAAMaintenanceFailureClassifier.isTransientNetworkFailure(.init(
            exitCode: 1,
            standardOutput: "",
            standardError: "Failed to connect",
            timedOut: false,
            cancelled: true
        )))
    }

    func testMaintenanceRetriesHTTP2TransportFailuresWithoutRetryingValidationErrors() {
        for error in ["Error in the HTTP2 framing layer", "HTTP/2 stream 3 was not closed cleanly: INTERNAL_ERROR (err 2)",
                      "HTTP2 stream was reset"] {
            XCTAssertTrue(MAAMaintenanceFailureClassifier.isTransientNetworkFailure(.init(
                exitCode: 1, standardOutput: "", standardError: error, timedOut: false
            )), error)
            for result in [
                CommandResult(exitCode: 0, standardOutput: "", standardError: error, timedOut: false),
                CommandResult(exitCode: 1, standardOutput: "", standardError: error, timedOut: true),
                CommandResult(exitCode: 1, standardOutput: "", standardError: error, timedOut: false, cancelled: true),
            ] {
                XCTAssertFalse(MAAMaintenanceFailureClassifier.isTransientNetworkFailure(result))
            }
        }
        XCTAssertFalse(MAAMaintenanceFailureClassifier.isTransientNetworkFailure(.init(
            exitCode: 1, standardOutput: "HTTP/2 stream completed successfully", standardError: "checksum mismatch", timedOut: false
        )))
    }

    @MainActor
    func testCoreUpdateDoesNotRaceWithAWorkflowLock() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        try directories.prepare()
        var lock: ProcessLock? = try ProcessLock(url: directories.lock)
        XCTAssertNotNil(lock)

        let succeeded = await WorkflowRunner(directories: directories).updateCore(cliPath: "/usr/bin/true")
        let entries = HistoryStore(directories: directories).load()

        XCTAssertFalse(succeeded)
        XCTAssertEqual(entries.map(\.phase), [.failed])
        XCTAssertTrue(entries[0].message.contains("已有一个 AutoMAA 流程正在运行"))
        lock = nil
        XCTAssertFalse(ProcessLock.isHeld(at: directories.lock))
    }

    func testStructuralValidationRejectsDamagedStepOrderAndInvalidSeries() {
        var config = populatedConfiguration()
        config.plans[0].stepOrder = [.fight, .fight]
        config.plans[0].fight.series = 11

        let messages = ConfigurationValidator.structuralProblems(in: config).map(\.message)

        XCTAssertTrue(messages.contains { $0.contains("步骤顺序已损坏") })
        XCTAssertTrue(messages.contains { $0.contains("连战次数") })
    }

    func testStructuralValidationRejectsWrongSchemaForEveryEntryPoint() {
        var config = populatedConfiguration()
        config.schemaVersion = AppConfiguration.currentSchemaVersion - 1

        let problems = ConfigurationValidator.structuralProblems(in: config)

        XCTAssertEqual(problems.first { $0.id == "schema-version" }?.severity, .error)
        XCTAssertTrue(problems.first { $0.id == "schema-version" }?.message.contains("不兼容") == true)
    }

    func testDormantCustomValuesDoNotBlockRecommendedOrDisabledTasks() {
        var config = populatedConfiguration()
        config.plans[0].fight.series = 11
        config.plans[0].fight.usesCustomSettings = false
        config.plans[0].infrast.facilities = []
        config.plans[0].infrast.enabled = false
        config.plans[0].mall.formationIndex = 99
        config.plans[0].mall.enabled = false

        let problems = ConfigurationValidator.structuralProblems(in: config)

        XCTAssertFalse(problems.contains { $0.id.contains("fight-series") })
        XCTAssertFalse(problems.contains { $0.id.contains("infrast-facilities") })
        XCTAssertFalse(problems.contains { $0.id.contains("mall-formation") })
    }

    func testCommandRunnerReturnsAfterSuccessfulExit() async throws {
        let startedAt = Date()
        let result = try await CommandRunner().run(executable: "/usr/bin/true", timeout: 5)

        XCTAssertEqual(result.exitCode, 0)
        XCTAssertFalse(result.timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(startedAt), 2)
    }

    func testCommandRunnerStopsCancelledProcess() async throws {
        let startedAt = Date()
        let task = Task {
            try await CommandRunner().run(executable: "/bin/sleep", arguments: ["10"], timeout: 20)
        }

        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        let result = try await task.value

        XCTAssertTrue(result.cancelled)
        XCTAssertFalse(result.timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(startedAt), 3)
    }

    func testStartupFailureClassifierRecognizesForcedUpdate() {
        let result = StartupFailureClassifier.diagnose(output: "Client version mismatch. Update required.", hasAccountSelector: false)
        XCTAssertEqual(result.scope, .client)
        XCTAssertTrue(result.guidance.contains("更新游戏包体"))
    }

    func testStartupFailureClassifierRecognizesGameDataDownload() {
        let result = StartupFailureClassifier.diagnose(output: "执行超时：游戏仍在下载资源", hasAccountSelector: false)
        XCTAssertEqual(result.scope, .client)
        XCTAssertTrue(result.guidance.contains("下载或解压更新数据"))
        XCTAssertFalse(result.guidance.contains("跳过"))
    }

    func testStartupFailureClassifierRecognizesScreenshotConnectionFailure() {
        let result = StartupFailureClassifier.diagnose(output: "ScreencapFailed", hasAccountSelector: true)

        XCTAssertEqual(result.scope, .client)
        XCTAssertTrue(result.guidance.contains("MaaTools 连接异常"))
    }

    func testStartupFailureClassifierRecognizesGameOffline() {
        let output = "GameOffline: Auto reconnect disabled, stopping"
        let result = StartupFailureClassifier.diagnose(output: output, hasAccountSelector: false)

        XCTAssertTrue(StartupFailureClassifier.isGameOffline(output))
        XCTAssertEqual(result.scope, .client)
        XCTAssertTrue(result.guidance.contains("重启客户端后仍未恢复"))
        XCTAssertTrue(result.guidance.contains("检查网络和代理"))
        XCTAssertTrue(result.guidance.contains("维护"))
        XCTAssertTrue(result.guidance.contains("登录"))
    }

    func testStartupCommandOutcomeRejectsGameOfflineDespiteZeroExitCode() {
        let result = CommandResult(
            exitCode: 0,
            standardOutput: "",
            standardError: "GameOffline: Auto reconnect disabled, stopping",
            timedOut: false
        )

        XCTAssertEqual(
            StartupFailureClassifier.commandOutcome(result: result, output: result.combinedOutput),
            .connectionLost
        )
    }

    func testStartupCommandOutcomeRequiresCleanSuccessfulResult() {
        XCTAssertEqual(
            StartupFailureClassifier.commandOutcome(
                result: .init(exitCode: 0, standardOutput: "startup complete", standardError: "", timedOut: false),
                output: "startup complete"
            ),
            .ready
        )
        XCTAssertEqual(
            StartupFailureClassifier.commandOutcome(
                result: .init(exitCode: 0, standardOutput: "", standardError: "MaaCore returned an error", timedOut: false),
                output: "MaaCore returned an error"
            ),
            .coreInitializationFailed
        )
        XCTAssertEqual(
            StartupFailureClassifier.commandOutcome(
                result: .init(exitCode: 1, standardOutput: "", standardError: "unknown failure", timedOut: false),
                output: "unknown failure"
            ),
            .failed
        )
    }

    func testFailedScreenshotCaptureRequiresConnectionRecovery() {
        for output in ["ScreencapFailed", "Screencap failed"] {
            let result = CommandResult(exitCode: 1, standardOutput: "", standardError: output, timedOut: false)
            XCTAssertEqual(StartupFailureClassifier.commandOutcome(result: result, output: output), .connectionLost)
        }
    }

    func testRecoveredScreenshotWarningDoesNotRestartSuccessfulStartup() {
        let output = "ScreencapFailed\n[StartUp] Completed"
        let result = CommandResult(exitCode: 0, standardOutput: output, standardError: "", timedOut: false)
        XCTAssertEqual(StartupFailureClassifier.commandOutcome(result: result, output: output), .ready)
    }

    func testStartupFailureClassifierRecognizesMAACoreInitializationFailure() {
        let output = "Error: MaaCore returned an error, check its log for details"
        let result = StartupFailureClassifier.diagnose(output: output, hasAccountSelector: false)

        XCTAssertTrue(StartupFailureClassifier.isMAACoreInitializationFailure(output))
        XCTAssertEqual(result.scope, .client)
        XCTAssertTrue(result.guidance.contains("更新 MAA"))
        XCTAssertTrue(result.guidance.contains("不应反复运行客户端"))
    }

    func testWorkflowReportRequiresAttentionIsNotSuccess() {
        XCTAssertFalse(WorkflowReport(attentionMessages: ["请手动更新游戏"]).isSuccess)
        XCTAssertFalse(WorkflowReport(cancelled: true).isSuccess)
    }

    func testWorkflowReportNoticeDoesNotTurnCompletedRunIntoFailure() {
        let notice = WorkflowNotice(message: "公招发现 6★ 组合")

        XCTAssertTrue(WorkflowReport(notices: [notice]).isSuccess)
    }

    func testImportantNotificationComposerKeepsAlertsRareAndPrivate() {
        XCTAssertNil(WorkflowNotificationComposer.notification(for: WorkflowReport()))
        XCTAssertNil(WorkflowNotificationComposer.notification(for: WorkflowReport(cancelled: true)))

        let recruit = WorkflowReport(notices: [WorkflowNotice(
            message: "账号「测试账号」：公招发现 6★ 组合，请前往游戏确认",
            details: "识别标签：高级资深干员、输出",
            kind: .highRarityRecruit(level: 6)
        )])
        let recruitNotification = WorkflowNotificationComposer.notification(for: recruit)

        XCTAssertEqual(recruitNotification?.title, "公开招募发现 6★ 组合")
        XCTAssertFalse(recruitNotification?.body.contains("测试账号") == true)
        XCTAssertFalse(recruitNotification?.body.contains("高级资深干员") == true)

        let failed = WorkflowNotificationComposer.notification(for: WorkflowReport(failedSteps: 2))
        XCTAssertEqual(failed?.title, "自动化流程有步骤失败")
        XCTAssertEqual(failed?.body, "有 2 个步骤未完成，可在运行记录查看原因。")
    }

    func testImportantNotificationComposerDoesNotRepeatDeliveredRecruitNotice() {
        let notice = WorkflowNotice(
            message: "公招发现 6★ 组合",
            kind: .highRarityRecruit(level: 6)
        )
        let completed = WorkflowReport(
            notices: [notice],
            pendingNotificationNotices: []
        )
        let failed = WorkflowReport(
            failedSteps: 1,
            notices: [notice],
            pendingNotificationNotices: []
        )

        XCTAssertNil(WorkflowNotificationComposer.notification(for: completed))
        XCTAssertEqual(
            WorkflowNotificationComposer.notification(for: failed)?.title,
            "自动化流程有步骤失败"
        )
    }

    @MainActor
    func testWorkflowDeliversRecruitNoticeBeforeFinalReport() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appending(path: "Applications/Test Game.app", directoryHint: .isDirectory)
        let bin = root.appending(path: "bin", directoryHint: .isDirectory)
        let cli = bin.appending(path: "fake-maa")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = """
        #!/bin/zsh
        if [[ "$1" == "run" && "${2##*-}" == "recruit" ]]; then
          printf '%s\\n' \
            'Detected tags:' \
            '1. ★★★★★★ 高级资深干员, 远程位, 输出, 生存, 狙击干员' \
            '2. ★★★★★ 资深干员, 支援机械, 治疗, 输出, 近战位'
        fi
        """
        try Data(script.utf8).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)

        let account = AccountConfiguration(name: "测试账号", accountSelector: "fixture-selector")
        let client = ClientConfiguration(
            name: "测试客户端",
            kind: .official,
            appPath: app.path,
            address: "127.0.0.1:65494",
            profileName: "notification-test",
            bundleIdentifier: "dev.automaa.tests.notification",
            accounts: [account]
        )
        var plan = AutomationPlan.lightRoutine
        plan.fight.enabled = false
        plan.infrast.enabled = false
        plan.mall.enabled = false
        plan.award.enabled = false
        plan.recruit.autoConfirm5 = true
        plan.recruit.preserveTags = ["支援机械"]
        plan.policy.hotUpdateBeforeRun = false
        plan.policy.maxRetries = 0
        let configuration = AppConfiguration(cliPath: cli.path, clients: [client], plans: [plan])
        let runtime = StubClientRuntime(closesOnForce: true)
        var delivered: [[WorkflowNotice]] = []
        let runner = WorkflowRunner(
            directories: AppDirectories(root: root),
            portProbe: runtime,
            gameController: runtime,
            shutdownPolicy: .immediate,
            noticeSink: { notices, _ in
                delivered.append(notices)
                return .delivered
            },
            eventSink: runtime.record
        )

        var signals: [WorkflowSignal] = []
        let report = await runner.run(configuration, planID: plan.id, request: .newRound, signal: { signals.append($0) })

        XCTAssertTrue(report.isSuccess, report.fatalError ?? report.attentionMessages.joined(separator: " / "))
        XCTAssertEqual(signals.count, 3)
        guard signals.count == 3, case let .started(id, _, 1) = signals[0],
              case .recruitment(1, 6, 2) = signals[1],
              case let .finished(digest) = signals[2] else { return XCTFail("Missing ordered workflow signals") }
        XCTAssertEqual(digest.runID, id)
        XCTAssertEqual(digest.planID, plan.id)
        XCTAssertEqual(digest.outcome, .completed)
        XCTAssertEqual(digest.accounts, [.init(number: 1, client: .official, resolved: 1, total: 1, completed: [.recruit])])
        XCTAssertEqual(delivered, [report.notices])
        XCTAssertEqual(report.notices.map(\.kind), [.highRarityRecruit(level: 6), .highRarityRecruit(level: 5)])
        let entries = try HistoryStore(directories: AppDirectories(root: root)).readEntries()
        XCTAssertEqual(entries.compactMap(\.recruitRarity), [6, 5])
        XCTAssertEqual(report.notices.first?.message, "账号「测试账号」：公招发现 6★ 组合，请前往游戏确认")
        let preserved = try XCTUnwrap(report.notices.last)
        XCTAssertEqual(
            preserved.message,
            "账号「测试账号」：公招发现 5★ 组合，同时命中保留标签「支援机械」，已跳过该槽位，请前往游戏确认"
        )
        XCTAssertEqual(preserved.details, "识别标签：资深干员、支援机械、治疗、输出、近战位")
        XCTAssertTrue(runtime.events.contains { $0.log.level == .warning && $0.log.message == preserved.message })
        XCTAssertEqual(WorkflowNotificationComposer.notification(for: report.notices)?.title, "公开招募发现 6★ 组合")
        let notification = WorkflowNotificationComposer.notification(for: [preserved])
        XCTAssertEqual(notification?.title, "公开招募发现 5★ 组合")
        XCTAssertFalse(notification?.body.contains("支援机械") == true)
        XCTAssertTrue(report.pendingNotificationNotices.isEmpty)
        XCTAssertNil(WorkflowNotificationComposer.notification(for: report))
    }

    func testImportantNotificationComposerCombinesRecruitAndWorkflowAttention() {
        let report = WorkflowReport(
            attentionMessages: ["客户端需要更新"],
            notices: [WorkflowNotice(message: "公招命中保留标签", kind: .preservedRecruitTag)]
        )

        let notification = WorkflowNotificationComposer.notification(for: report)

        XCTAssertEqual(notification?.title, "公开招募需要确认")
        XCTAssertTrue(notification?.body.contains("1 项稀有或保留标签结果") == true)
        XCTAssertTrue(notification?.body.contains("另有情况需要手动处理") == true)
        XCTAssertFalse(notification?.body.contains("客户端需要更新") == true)
    }

    @MainActor
    func testHandledRecruitmentIsRecordedWithoutAttentionOrNotifications() async throws {
        for action in ["Recruited", "Refreshed"] {
            let root = temporaryRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            let app = root.appending(path: "Test Game.app", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
            let account = AccountConfiguration(name: "测试账号", accountSelector: "fixture-selector")
            let client = ClientConfiguration(
                name: "测试客户端", kind: .official, appPath: app.path,
                address: "127.0.0.1:65494", profileName: "recruitment-result-test",
                bundleIdentifier: "dev.automaa.tests.recruitment-result", accounts: [account]
            )
            var plan = AutomationPlan.lightRoutine
            plan.fight.enabled = false
            plan.infrast.enabled = false
            plan.mall.enabled = false
            plan.award.enabled = false
            plan.recruit.settingsMode = .custom
            plan.recruit.autoConfirm5 = false
            plan.policy.hotUpdateBeforeRun = false
            let configuration = AppConfiguration(cliPath: "/usr/bin/true", clients: [client], plans: [plan])
            let commands = StubCommandRunner(taskResults: [.init(
                exitCode: 0,
                standardOutput: "Detected tags:\n1. ★★★★★ 资深干员, 输出, \(action)\n",
                standardError: "RecruitingTips: 资深干员\nRecruitResult: ★★★★★ 资深干员, 输出",
                timedOut: false
            )])
            let runtime = StubClientRuntime(closesOnForce: true)
            var delivered: [WorkflowNotice] = []
            let directories = AppDirectories(root: root)
            let runner = WorkflowRunner(
                directories: directories, portProbe: runtime, gameController: runtime,
                shutdownPolicy: .immediate, commandRunner: commands,
                noticeSink: { notices, _ in
                    delivered.append(contentsOf: notices)
                    return .delivered
                }, eventSink: runtime.record
            )

            let report = await runner.run(configuration, planID: plan.id, request: .newRound)

            XCTAssertTrue(report.isSuccess, report.fatalError ?? "")
            XCTAssertEqual(report.succeededSteps, 1)
            XCTAssertTrue(report.notices.isEmpty)
            XCTAssertTrue(report.pendingNotificationNotices.isEmpty)
            XCTAssertTrue(delivered.isEmpty)
            XCTAssertNil(WorkflowNotificationComposer.notification(for: report))
            XCTAssertEqual(ExecutionStateStore(directories: directories).loadSnapshot().completedSteps.count, 1)
            let logs = HistoryStore(directories: directories).load()
            XCTAssertTrue(logs.contains {
                $0.level == .info && $0.task == .recruit && $0.message.contains("5★")
                    && $0.details == "识别标签：资深干员、输出"
            })
            XCTAssertFalse(logs.contains { $0.level == .warning || $0.message.contains("需要确认") })
        }
    }

    func testActivityWarningCountDoesNotCountCompletionSummaryTwice() {
        let runID = UUID()
        let session = ActivitySession(
            id: "run-\(runID.uuidString)",
            runID: runID,
            entries: [
                LogEntry(level: .warning, message: "公招发现 6★ 组合", runID: runID, phase: .runningTask),
                LogEntry(level: .warning, message: "流程完成，有 1 项需要确认", runID: runID, phase: .completed),
            ]
        )

        XCTAssertEqual(session.warningCount, 1)
    }

    func testActivitySessionExposesStructuredPartialCompletion() {
        let runID = UUID()
        let summary = WorkflowRunSummary(completedSteps: 8, failedSteps: 0, unexecutedSteps: 4, totalSteps: 12)
        let session = ActivitySession(
            id: "run-\(runID.uuidString)",
            runID: runID,
            entries: [
                LogEntry(
                    level: .warning,
                    message: "流程部分完成",
                    runID: runID,
                    phase: .completed,
                    progress: 1,
                    runSummary: summary
                ),
            ]
        )

        XCTAssertEqual(session.runSummary, summary)
        XCTAssertEqual(session.completedTaskCount, 8)
        XCTAssertEqual(session.unexecutedTaskCount, 4)
        XCTAssertTrue(session.runSummary?.isPartial == true)
    }

    func testMAAOutputNoticeParserElevatesHighRarityRecruitResultWithoutDuplicateTip() {
        let output = """
        [2026-08-03 09:00:00.000][INFO] RecruitingTips: 高级资深干员
        [2026-08-03 09:00:00.100][INFO] RecruitResult: ★★★★★★ 高级资深干员, 远程位, 输出, 生存, 狙击干员
        """

        XCTAssertEqual(
            MAAOutputNoticeParser.recruitmentNotices(in: output, preservedTags: ["支援机械"]),
            [.highRarity(
                level: 6,
                tags: ["高级资深干员", "远程位", "输出", "生存", "狙击干员"]
            )]
        )
    }

    func testMAAOutputNoticeParserElevatesFiveStarDetectedTagsSummary() {
        let output = """
        Summary
        ----------------------------------------
        [公开招募] 21:34:23 - 21:35:07 (44s) Completed
        Detected tags:
        1. ★★★★★ 牽制, エリート, ロボット, 先鋒タイプ, 減速
        2. ★★★ 重装タイプ, 初期, COST回復, 前衛タイプ, 範囲攻撃, Refreshed
        Recruited 1 times
        Refreshed 1 times
        """

        XCTAssertEqual(
            MAAOutputNoticeParser.recruitmentNotices(in: output, preservedTags: []),
            [.highRarity(
                level: 5,
                tags: ["牽制", "エリート", "ロボット", "先鋒タイプ", "減速"]
            )]
        )
    }

    func testHighRarityPreservedTagOnlyExplainsUnresolvedResultsOfSuccessfulTasks() {
        let output = """
        RecruitingTips: 高级资深干员
        RecruitResult: ★★★★★★ 高级资深干员, 输出
        Detected tags:
        1. ★★★★★★ 高级资深干员, 输出
        """
        let tags = ["高级资深干员", "输出"]
        let preserved = ["输出"]
        XCTAssertEqual(MAAOutputNoticeParser.recruitmentNotices(in: output, preservedTags: preserved), [
            .highRarity(level: 6, tags: tags, preservedTag: "输出"),
        ])
        XCTAssertEqual(MAAOutputNoticeParser.recruitmentOutput(
            in: output, preservedTags: preserved, taskSucceeded: false
        ).notices, [.highRarity(level: 6, tags: tags)])
        for action in ["Recruited", "Refreshed"] {
            let result = MAAOutputNoticeParser.recruitmentOutput(
                in: output + ", \(action)", preservedTags: preserved
            )
            XCTAssertTrue(result.notices.isEmpty)
            XCTAssertEqual(result.handled.count, 1)
        }
    }

    func testRecruitmentNoticesIgnoreConfirmedRecruitmentAndRefresh() {
        for action in ["Recruited", "Refreshed", "recruited", "REFRESHED"] {
            let output = """
            RecruitingTips: 资深干员
            RecruitResult: ★★★★★ 资深干员, 输出
            RecruitResult: ★ 支援机械, 治疗
            Detected tags:
            1. ★★★★★ 资深干员, 输出, \(action)
            2. ★ 支援机械, 治疗, \(action)
            """
            XCTAssertTrue(MAAOutputNoticeParser.recruitmentNotices(
                in: output, preservedTags: ["支援机械"]
            ).isEmpty, action)
        }
    }

    func testRecruitmentNoticesKeepUnresolvedMatchingResultsAndIncompleteEvidence() {
        let output = """
        RecruitResult: ★★★★★ 资深干员, 输出
        RecruitResult: ★★★★★ 资深干员, 输出
        RecruitResult: ★★★★★★ 高级资深干员, 生存
        Detected tags:
        1. ★★★★★ 资深干员, 输出, Recruited
        2. ★★★★★ 资深干员, 输出
        Recruited 1 times
        """
        XCTAssertEqual(MAAOutputNoticeParser.recruitmentNotices(in: output, preservedTags: []), [
            .highRarity(level: 5, tags: ["资深干员", "输出"]),
            .highRarity(level: 6, tags: ["高级资深干员", "生存"]),
        ])
        let incomplete = """
        RecruitResult: ★★★★★ 资深干员, 输出
        RecruitResult: ★★★★★ 资深干员, 输出
        Detected tags:
        1. ★★★★★ 资深干员, 输出, Recruited
        """
        XCTAssertEqual(MAAOutputNoticeParser.recruitmentNotices(in: incomplete, preservedTags: []), [
            .highRarity(level: 5, tags: ["资深干员", "输出"]),
        ])
    }

    func testRecruitmentNoticesDoNotInferHandlingFromTotalsOrUnknownActions() {
        for suffix in ["", ", Unknown", ", Recruited extra"] {
            let output = """
            Detected tags:
            1. ★★★★★ 资深干员, 输出\(suffix)
            Recruited 2 times
            """
            XCTAssertEqual(MAAOutputNoticeParser.recruitmentNotices(in: output, preservedTags: []).count, 1)
        }
    }

    func testFailedRecruitmentKeepsHighRarityAndSpecialTipsWithoutInferringSlotActions() {
        let detail = "RecruitResult: ★ 支援机械, 治疗"
        let summary = "2. ★ 支援机械, 治疗"
        for (details, slot) in [(detail, ""), ("", summary), (detail, summary),
                                ("", "\(summary), Recruited"), ("", "\(summary), Refreshed")] {
            let parsed = MAAOutputNoticeParser.recruitmentOutput(
                in: """
                RecruitingTips: 高级资深干员
                \(details)
                Detected tags:
                1. ★★★★★ 资深干员, 输出, Recruited
                \(slot)
                """,
                preservedTags: ["支援机械"], taskSucceeded: false
            )
            XCTAssertTrue(parsed.handled.isEmpty, slot)
            XCTAssertEqual(parsed.notices, [
                .highRarity(level: 5, tags: ["资深干员", "输出"]),
                .specialTag("高级资深干员"),
            ], slot)
        }
    }

    @MainActor
    func testFailedRecruitmentDoesNotCarrySkippedSlotWarningsIntoSuccessfulRetry() async throws {
        for timedOut in [false, true] {
            let commands = StubCommandRunner(taskResults: [
                CommandResult(exitCode: timedOut ? 0 : 1, standardOutput: "RecruitResult: ★ 支援机械, 治疗",
                              standardError: "", timedOut: timedOut),
                CommandResult(exitCode: 0, standardOutput: "Detected tags:\n1. ★★★ 输出, 治疗, Recruited",
                              standardError: "", timedOut: false),
            ])
            let (report, runtime) = try await runTaskTimeoutScenario(tasks: [.recruit], commandRunner: commands)
            let attempts = await commands.calls(for: "run")
            XCTAssertEqual(attempts.count, 2)
            XCTAssertTrue(report.isSuccess)
            XCTAssertTrue(report.notices.isEmpty)
            XCTAssertTrue(report.pendingNotificationNotices.isEmpty)
            XCTAssertFalse(runtime.events.contains { $0.message.contains("已跳过该槽位") })
        }
    }

    func testRecruitmentSummaryReconcilesReorderedTagsAndOutputStreams() {
        let output = """
        Detected tags:
        1. ★★★★★ 输出, 资深干员, Recruited
        2. ★★★★★★ 高级资深干员, 生存
        Recruited 1 times
        RecruitingTips: 资深干员
        RecruitResult: ★★★★★ 资深干员, 输出
        RecruitResult: ★★★★★★ 高级资深干员, 生存
        """
        XCTAssertEqual(MAAOutputNoticeParser.recruitmentNotices(in: output, preservedTags: []), [
            .highRarity(level: 6, tags: ["高级资深干员", "生存"]),
        ])
    }

    func testMAAOutputNoticeParserElevatesSixStarDetectedTagsSummary() {
        let output = """
        Detected tags:
        1. ★★★★★★ 高级资深干员, 远程位, 输出, 生存, 狙击干员
        2. ★ 支援机械, 近战位, 费用回复, 治疗, 先锋干员, Refreshed
        Refreshed 1 times
        """

        XCTAssertEqual(
            MAAOutputNoticeParser.recruitmentNotices(in: output, preservedTags: ["支援机械"]),
            [
                .highRarity(
                    level: 6,
                    tags: ["高级资深干员", "远程位", "输出", "生存", "狙击干员"]
                ),
            ]
        )
    }

    func testMAAOutputNoticeParserDeduplicatesDetailedAndSummarizedResult() {
        let output = """
        RecruitResult: ★★★★★★ 高级资深干员, 远程位, 输出, 生存, 狙击干员
        Detected tags:
        1. ★★★★★★ 高级资深干员, 远程位, 输出, 生存, 狙击干员
        """

        XCTAssertEqual(
            MAAOutputNoticeParser.recruitmentNotices(in: output, preservedTags: []),
            [.highRarity(
                level: 6,
                tags: ["高级资深干员", "远程位", "输出", "生存", "狙击干员"]
            )]
        )
    }

    func testMAAOutputNoticeParserElevatesConfiguredPreservedTag() {
        let output = "\u{001B}[32mRecruitResult: ★ 支援机械, 近战位, 费用回复, 治疗, 先锋干员\u{001B}[0m"

        XCTAssertEqual(
            MAAOutputNoticeParser.recruitmentNotices(in: output, preservedTags: [" 支援机械 "]),
            [.preservedTag(
                tag: "支援机械",
                tags: ["支援机械", "近战位", "费用回复", "治疗", "先锋干员"]
            )]
        )
    }

    func testMAAOutputNoticeParserKeepsSpecialTipWhenNoResultIsAvailable() {
        let output = "[INFO] RecruitingTips: 资深干员"

        XCTAssertEqual(
            MAAOutputNoticeParser.recruitmentNotices(in: output, preservedTags: []),
            [.specialTag("资深干员")]
        )
    }

    func testMAAOutputNoticeParserIgnoresOrdinaryAndMalformedRecruitLines() {
        let output = """
        RecruitResult: ★★★ 近战位, 输出, 生存, 防护, 重装干员
        RecruitResult: ★★★★★★★ invalid
        RecruitingTips:
        """

        XCTAssertTrue(MAAOutputNoticeParser.recruitmentNotices(in: output, preservedTags: []).isEmpty)
    }

    func testMAAOutputSummaryParserReadsFightStageCountAndLocalizedDrops() {
        let output = """
        Summary
        ----------------------------------------
        [理智作战] 09:01:09 - 09:06:23 (5m 14s) Completed
        \u{001B}[32mFight TO-5 2 times, drops:\u{001B}[0m
        1. 沿途的点滴 × 120, 装置 × 7, 酮凝集 × 4, 龙门币 × 1440
        2. 沿途的点滴 × 36, 装置 × 3, 龙门币 × 432
        total drops: 沿途的点滴 × 156, 装置 × 10, 酮凝集 × 4, 龙门币 × 1872
        """

        XCTAssertEqual(
            MAAOutputSummaryParser.fightSummary(in: output),
            MAAFightSummary(
                stage: "TO-5",
                times: 2,
                totalDrops: "沿途的点滴 × 156, 装置 × 10, 酮凝集 × 4, 龙门币 × 1872"
            )
        )
    }

    func testMAAOutputSummaryParserPreservesOtherLocalesAndAllowsMissingDrops() {
        XCTAssertEqual(
            MAAOutputSummaryParser.fightSummary(in: """
            Fight AP-5 4 times, drops:
            total drops: 購買資格証 × 84, 龍門幣 × 1440
            """),
            MAAFightSummary(stage: "AP-5", times: 4, totalDrops: "購買資格証 × 84, 龍門幣 × 1440")
        )
        XCTAssertEqual(
            MAAOutputSummaryParser.fightSummary(in: "Fight Annihilation 0 times"),
            MAAFightSummary(stage: "Annihilation", times: 0, totalDrops: nil)
        )
    }

    func testMAAOutputSummaryParserReadsSanityConsumptionWithAndWithoutDrops() {
        for consumption in [
            ", used 2 medicine",
            ", used 2 medicine (1 expiring)",
            ", used 1 medicine (1 expiring)",
            ", used 1 stone",
            ", used 2 medicine, used 1 stone",
            ", used 2 medicine (1 expiring), used 1 stone",
        ] {
            for drops in [String?.none, "源岩 × 6, 龍門幣 × 720"] {
                let header = "\u{001B}[32mFight 1-7 3 times\(consumption)\(drops == nil ? "" : ", drops:")\u{001B}[0m"
                let output = header + (drops.map { "\ntotal drops: \($0)" } ?? "")
                XCTAssertEqual(
                    MAAOutputSummaryParser.fightSummary(in: output),
                    MAAFightSummary(stage: "1-7", times: 3, totalDrops: drops),
                    output
                )
            }
        }
    }

    func testMAAOutputSummaryParserIgnoresMalformedOrUnrelatedOutput() {
        XCTAssertNil(MAAOutputSummaryParser.fightSummary(in: "Fight TO-5 twice, drops:"))
        XCTAssertNil(MAAOutputSummaryParser.fightSummary(in: "total drops: 龙门币 × 1440"))
        XCTAssertNil(MAAOutputSummaryParser.fightSummary(in: "BeforeFight TO-5 2 times, drops:"))
        for consumption in [
            ", used medicine",
            ", used -1 medicine",
            ", used two medicine",
            ", used 1 medicine (expiring)",
            ", used 1 medicine (1 expiring",
            ", used 1 stone, used 1 medicine",
            ", used 1 medicine, used 1 medicine",
            ", used 1 unknown",
            ", used 1 stone trailing text",
        ] {
            let output = "Fight 1-7 3 times\(consumption), drops:\ntotal drops: 源岩 × 6"
            XCTAssertNil(MAAOutputSummaryParser.fightSummary(in: output), output)
        }
    }

    @MainActor
    func testWorkflowCompletionRecordsFightSummaryAndTotalDropsWithSanityConsumption() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appending(path: "Applications/Test Game.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let cli = root.appending(path: "maa-cli")
        let script = """
        #!/bin/sh
        if [ "$1" = "run" ] && [ "${2##*-}" = "fight" ]; then
          mkdir -p "$MAA_STATE_DIR/debug"
          printf '%s\\n' \
            'Assistant::append_callback | SubTaskStart {"taskchain":"Fight","subtask":"ProcessTask","details":{"task":"EndOfAction"}}' \
            'Assistant::append_callback | SubTaskExtraInfo {"taskchain":"Fight","what":"StageDrops","details":{"stage":{"stageCode":"TO-5"},"cur_times":2,"drops":[]}}' \
            'Assistant::append_callback | SubTaskCompleted {"taskchain":"Fight","subtask":"ProcessTask","details":{"task":"EndOfAction"}}' > "$MAA_STATE_DIR/debug/asst.log"
          printf '%s\\n' \
            'Fight TO-5 2 times, used 2 medicine (1 expiring), used 1 stone, drops:' \
            'total drops: 沿途的点滴 × 156, 装置 × 10, 酮凝集 × 4, 龙门币 × 1872'
        fi
        """
        try Data(script.utf8).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)

        let account = AccountConfiguration(name: "测试账号")
        let client = ClientConfiguration(
            name: "测试客户端",
            kind: .official,
            appPath: app.path,
            address: "127.0.0.1:65492",
            profileName: "fight-summary",
            bundleIdentifier: "dev.automaa.tests.fight-summary",
            accounts: [account]
        )
        var plan = AutomationPlan.lightRoutine
        plan.recruit.enabled = false
        plan.infrast.enabled = false
        plan.mall.enabled = false
        plan.award.enabled = false
        plan.policy.hotUpdateBeforeRun = false
        plan.policy.maxRetries = 0
        let configuration = AppConfiguration(cliPath: cli.path, clients: [client], plans: [plan])
        let runtime = StubClientRuntime(closesOnForce: true)
        let runner = WorkflowRunner(
            directories: AppDirectories(root: root),
            portProbe: runtime,
            gameController: runtime,
            shutdownPolicy: .immediate,
            eventSink: runtime.record
        )

        let report = await runner.run(configuration, planID: plan.id, request: .newRound)
        let completion = try XCTUnwrap(runtime.events.first {
            $0.log.task == .fight && $0.log.level == .success && $0.message.contains("已完成")
        })

        XCTAssertTrue(report.isSuccess)
        XCTAssertEqual(completion.message, "账号「测试账号」：理智作战已完成（TO-5 × 2）")
        XCTAssertEqual(
            completion.log.details,
            "总掉落：沿途的点滴 × 156, 装置 × 10, 酮凝集 × 4, 龙门币 × 1872"
        )
        XCTAssertEqual(
            completion.log.fightResult?.totalDrops,
            "沿途的点滴 × 156, 装置 × 10, 酮凝集 × 4, 龙门币 × 1872"
        )
        let savedCompletion = try XCTUnwrap(
            HistoryStore(directories: AppDirectories(root: root)).load()
                .first { $0.id == completion.log.id }
        )
        XCTAssertEqual(savedCompletion.fightResult, completion.log.fightResult)
        XCTAssertEqual(savedCompletion.details, completion.log.details)
        XCTAssertEqual(
            try FightStageMemoryStore(directories: AppDirectories(root: root))
                .load()
                .stage(clientID: client.id, accountID: account.id),
            "TO-5"
        )
    }

    @MainActor
    func testWorkflowRestoresRegularStageOnceAfterSuccessfulAnnihilation() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        let app = root.appending(path: "Applications/Test Game.app", directoryHint: .isDirectory)
        try createTestApplication(at: app)
        let account = AccountConfiguration(name: "测试账号")
        let client = ClientConfiguration(
            name: "测试客户端",
            kind: .official,
            appPath: app.path,
            address: "127.0.0.1:65493",
            profileName: "fight-recovery",
            bundleIdentifier: "dev.automaa.tests.retry-game",
            accounts: [account]
        )
        var plan = AutomationPlan.lightRoutine
        plan.fight.stageStrategy = .fixed
        plan.fight.stage = FightStagePreset.annihilation.rawValue
        plan.recruit.enabled = false
        plan.infrast.enabled = false
        plan.mall.enabled = false
        plan.award.enabled = false
        plan.policy.hotUpdateBeforeRun = false
        plan.policy.maxRetries = 0
        var memory = FightStageMemory()
        memory.remember("AT-4", clientID: client.id, accountID: account.id)
        try FightStageMemoryStore(directories: directories).save(memory)
        let runtime = StubClientRuntime(closesOnForce: true)
        let annihilationRunner = WorkflowRunner(
            directories: directories,
            portProbe: runtime,
            gameController: runtime,
            shutdownPolicy: .immediate,
            commandRunner: StubCommandRunner(taskResults: [
                CommandResult(exitCode: 0, standardOutput: "Fight Annihilation 1 times", standardError: "", timedOut: false),
            ]),
            eventSink: runtime.record
        )
        var configuration = AppConfiguration(
            cliPath: "/usr/bin/true",
            clients: [client],
            plans: [plan]
        )

        let annihilationReport = await annihilationRunner.run(
            configuration,
            planID: plan.id,
            request: .newRound
        )
        let pendingMemory = try FightStageMemoryStore(directories: directories).load()

        XCTAssertTrue(
            annihilationReport.isSuccess,
            annihilationReport.fatalError ?? annihilationReport.attentionMessages.joined(separator: " | ")
        )
        XCTAssertTrue(pendingMemory.requiresRecovery(clientID: client.id, accountID: account.id))
        XCTAssertEqual(pendingMemory.stage(clientID: client.id, accountID: account.id), "AT-4")

        plan.fight.stageStrategy = .rememberedRegular
        configuration.plans = [plan]
        runtime.isClientRunning = false
        runtime.isPortOpen = false
        runtime.launches = 0
        let regularRunner = WorkflowRunner(
            directories: directories,
            portProbe: runtime,
            gameController: runtime,
            shutdownPolicy: .immediate,
            commandRunner: StubCommandRunner(taskResults: [
                CommandResult(
                    exitCode: 0,
                    standardOutput: "Fight AT-4 1 times",
                    standardError: "",
                    timedOut: false
                ),
            ]),
            eventSink: runtime.record
        )

        let regularReport = await regularRunner.run(configuration, planID: plan.id, request: .newRound)
        let restoredMemory = try FightStageMemoryStore(directories: directories).load()

        XCTAssertTrue(
            regularReport.isSuccess,
            regularReport.fatalError ?? regularReport.attentionMessages.joined(separator: " | ")
        )
        XCTAssertFalse(restoredMemory.requiresRecovery(clientID: client.id, accountID: account.id))
        XCTAssertEqual(restoredMemory.stage(clientID: client.id, accountID: account.id), "AT-4")
    }

    func testRecommendedTaskTimeoutsIgnoreRetainedCustomParameters() {
        let policy = MAACommandTimeoutPolicy.standard
        var plan = AutomationPlan.lightRoutine
        plan.recruit.usesCustomSettings = false
        plan.infrast.usesCustomSettings = false
        for retainedTimes in [Int.min, 0, 12, Int.max] {
            plan.recruit.times = retainedTimes
            XCTAssertEqual(policy.taskTimeout(for: .recruit, plan: plan), 420)
        }
        for retainedMode in [InfrastMode.queueRotation, .customSchedule] {
            plan.infrast.mode = retainedMode
            XCTAssertEqual(policy.taskTimeout(for: .infrast, plan: plan), 1_800)
        }
    }

    func testStepRetryLimitIsValidatedBeforeRunningThePlan() {
        var config = AppConfiguration(cliPath: "/usr/bin/true", clients: [])
        let planID = config.plans[0].id
        for retries in [Int.min, -1, 0, 1, 3, 4, Int.max] {
            config.plans[0].policy.maxRetries = retries
            let problem = ConfigurationValidator.readinessProblems(in: config, planID: planID)
                .first { $0.id == "plan-\(planID.uuidString.lowercased())-max-retries" }
            XCTAssertEqual(problem?.severity, (0...3).contains(retries) ? nil : .error)
        }
    }

    func testWorkflowTimeoutPolicyMatchesTaskWorkload() {
        let policy = MAACommandTimeoutPolicy.standard
        var plan = AutomationPlan.lightRoutine

        plan.recruit.times = 2
        XCTAssertEqual(policy.taskTimeout(for: .recruit, plan: plan), 300)
        plan.recruit.times = 12
        XCTAssertEqual(policy.taskTimeout(for: .recruit, plan: plan), 900)
        plan.infrast.mode = .queueRotation
        XCTAssertEqual(policy.taskTimeout(for: .infrast, plan: plan), 900)
        plan.infrast.mode = .fullShift
        XCTAssertEqual(policy.taskTimeout(for: .infrast, plan: plan), 1_800)
        plan.infrast.mode = .customSchedule
        XCTAssertEqual(policy.taskTimeout(for: .infrast, plan: plan), 3_600)
        XCTAssertEqual(policy.taskTimeout(for: .fight, plan: plan), 7_200)
        XCTAssertEqual(policy.taskTimeout(for: .mall, plan: plan), 600)
        XCTAssertEqual(policy.taskTimeout(for: .award, plan: plan), 300)
    }

    @MainActor
    func testTaskTimeoutRestartsClientOnceAndRetriesTheSameTask() async throws {
        let commandRunner = StubCommandRunner(taskResults: [
            CommandResult(exitCode: 9, standardOutput: "", standardError: "", timedOut: true),
            CommandResult(exitCode: 0, standardOutput: "", standardError: "", timedOut: false),
        ])
        let (report, runtime) = try await runTaskTimeoutScenario(
            tasks: [.mall],
            commandRunner: commandRunner
        )
        let taskCalls = await commandRunner.calls(for: "run")

        XCTAssertTrue(report.isSuccess)
        XCTAssertEqual(taskCalls.count, 2)
        XCTAssertEqual(taskCalls.map(\.timeout), [600, 600])
        XCTAssertEqual(runtime.events.count {
            $0.log.level == .info
                && $0.log.task == .mall
                && $0.message.contains("信用与购物执行超时，正在重启客户端")
        }, 1)
        XCTAssertTrue(runtime.events.contains {
            $0.log.level == .success
                && $0.message == "账号「测试账号」：信用与购物重试后已完成"
        })
    }

    @MainActor
    func testRepeatedTaskTimeoutSkipsTheRestOfTheClient() async throws {
        let timeout = CommandResult(
            exitCode: 9,
            standardOutput: "",
            standardError: "stalled on an unknown page",
            timedOut: true
        )
        let commandRunner = StubCommandRunner(taskResults: [timeout, timeout])
        let (report, runtime) = try await runTaskTimeoutScenario(
            tasks: [.recruit, .infrast, .award],
            commandRunner: commandRunner
        )
        let taskCalls = await commandRunner.calls(for: "run")

        XCTAssertFalse(report.isSuccess)
        XCTAssertEqual(report.failedSteps, 1)
        XCTAssertEqual(report.skippedSteps, 2)
        XCTAssertEqual(report.unexecutedSteps, 2)
        XCTAssertEqual(taskCalls.count, 2)
        XCTAssertEqual(runtime.events.count {
            $0.log.level == .info && $0.message.contains("执行超时，正在重启客户端")
        }, 1)
        XCTAssertFalse(runtime.events.contains { $0.log.task == .infrast || $0.log.task == .award })
        XCTAssertEqual(report.attentionMessages.count, 1)
        XCTAssertTrue(report.attentionMessages[0].contains("公开招募执行超时"))
        XCTAssertTrue(report.attentionMessages[0].contains("客户端自动重启后仍未恢复"))
        XCTAssertTrue(runtime.events.contains {
            $0.phase == .attention
                && $0.log.details?.contains("超时上限：7 分钟") == true
                && $0.log.details?.contains("stalled on an unknown page") == true
        })
    }

    @MainActor
    func testStartupTimeoutRestartsClientOnceBeforeRunningTasks() async throws {
        let commandRunner = StubCommandRunner(startupResults: [
            CommandResult(exitCode: 9, standardOutput: "", standardError: "", timedOut: true),
            CommandResult(exitCode: 0, standardOutput: "", standardError: "", timedOut: false),
        ])
        let (report, runtime) = try await runTaskTimeoutScenario(
            tasks: [.award],
            commandRunner: commandRunner
        )
        let startupCalls = await commandRunner.calls(for: "startup")

        XCTAssertTrue(report.isSuccess)
        XCTAssertEqual(startupCalls.count, 2)
        XCTAssertEqual(startupCalls.map(\.timeout), [120, 120])
        XCTAssertEqual(runtime.events.count {
            $0.log.level == .info && $0.message.contains("准备超时，正在重启客户端")
        }, 1)
        XCTAssertTrue(runtime.events.contains {
            $0.log.level == .success && $0.message == "账号「测试账号」恢复后已就绪"
        })
    }

    @MainActor
    func testStartupAndTaskTimeoutsShareOneAccountRecoveryBudget() async throws {
        let commandRunner = StubCommandRunner(
            startupResults: [
                CommandResult(
                    exitCode: 9,
                    standardOutput: "",
                    standardError: "GameOffline: Auto reconnect disabled, stopping",
                    timedOut: false
                ),
                CommandResult(exitCode: 0, standardOutput: "", standardError: "", timedOut: false),
            ],
            taskResults: [
                CommandResult(exitCode: 9, standardOutput: "", standardError: "", timedOut: true),
                CommandResult(exitCode: 0, standardOutput: "", standardError: "", timedOut: false),
            ]
        )
        let (report, runtime) = try await runTaskTimeoutScenario(
            tasks: [.award],
            commandRunner: commandRunner
        )
        let taskCalls = await commandRunner.calls(for: "run")

        XCTAssertFalse(report.isSuccess)
        XCTAssertEqual(taskCalls.count, 1)
        XCTAssertEqual(runtime.events.count {
            $0.log.level == .info && $0.message.contains("正在重启客户端")
        }, 1)
        XCTAssertTrue(report.attentionMessages.first?.contains("领取奖励执行超时") == true)
        XCTAssertTrue(report.attentionMessages.first?.contains("客户端自动重启后仍未恢复") == true)
    }

    @MainActor
    func testEachAccountCanRecoverAfterThePreviousAccountCompleted() async throws {
        let timeout = CommandResult(exitCode: 1, standardOutput: "", standardError: "ScreencapFailed", timedOut: true)
        let success = CommandResult(exitCode: 0, standardOutput: "", standardError: "", timedOut: false)
        let commands = StubCommandRunner(startupResults: [timeout, success, timeout, success])
        let (report, runtime) = try await runTaskTimeoutScenario(
            tasks: [.award], commandRunner: commands, accountCount: 2
        )
        let startups = await commands.calls(for: "startup")
        let tasks = await commands.calls(for: "run")

        XCTAssertTrue(report.isSuccess)
        XCTAssertEqual(report.runSummary?.completedSteps, 2)
        XCTAssertEqual(startups.count, 4)
        guard startups.count == 4 else { return }
        XCTAssertEqual(startups[0].arguments, startups[1].arguments)
        XCTAssertEqual(startups[2].arguments, startups[3].arguments)
        XCTAssertNotEqual(startups[0].arguments, startups[2].arguments)
        XCTAssertEqual(tasks.count, 2)
        XCTAssertEqual(runtime.events.count { $0.message.contains("正在重启客户端") }, 2)
        let releases = runtime.events.filter { $0.message.contains("连接已释放") }
        XCTAssertEqual(releases.count, 3)
    }

    @MainActor
    func testLaterAccountTaskTimeoutHasItsOwnRecoveryBudget() async throws {
        let timeout = CommandResult(exitCode: 1, standardOutput: "", standardError: "", timedOut: true)
        let success = CommandResult(exitCode: 0, standardOutput: "", standardError: "", timedOut: false)
        let commands = StubCommandRunner(startupResults: [timeout, success], taskResults: [success, timeout, success])
        let (report, runtime) = try await runTaskTimeoutScenario(
            tasks: [.award], commandRunner: commands, accountCount: 2
        )
        let tasks = await commands.calls(for: "run")

        XCTAssertTrue(report.isSuccess)
        XCTAssertEqual(report.runSummary?.completedSteps, 2)
        XCTAssertEqual(tasks.count, 3)
        guard tasks.count == 3 else { return }
        XCTAssertNotEqual(tasks[0].arguments, tasks[1].arguments)
        XCTAssertEqual(tasks[1].arguments, tasks[2].arguments)
        XCTAssertEqual(runtime.events.count { $0.message.contains("正在重启客户端") }, 2)
    }

    @MainActor
    func testPersistentLaterAccountFailureStopsClientWithoutLosingEarlierCompletion() async throws {
        let timeout = CommandResult(exitCode: 1, standardOutput: "", standardError: "", timedOut: true)
        let success = CommandResult(exitCode: 0, standardOutput: "", standardError: "", timedOut: false)
        let commands = StubCommandRunner(startupResults: [timeout, success, timeout, timeout])
        let (report, runtime) = try await runTaskTimeoutScenario(
            tasks: [.award], commandRunner: commands, accountCount: 3
        )
        let startups = await commands.calls(for: "startup")
        let tasks = await commands.calls(for: "run")

        XCTAssertFalse(report.isSuccess)
        XCTAssertEqual(report.runSummary?.completedSteps, 1)
        XCTAssertEqual(report.unexecutedSteps, 2)
        XCTAssertEqual(startups.count, 4)
        XCTAssertEqual(tasks.count, 1)
        XCTAssertEqual(runtime.events.count { $0.message.contains("正在重启客户端") }, 2)
        XCTAssertFalse(runtime.events.contains { $0.message.contains("测试账号 3") })
        XCTAssertEqual(report.attentionMessages.count, 1)
    }

    @MainActor
    func testFailedScreenshotCaptureRestartsBeforeRetryingStartup() async throws {
        let commands = StubCommandRunner(startupResults: [
            CommandResult(exitCode: 1, standardOutput: "", standardError: "ScreencapFailed", timedOut: false),
        ])
        let (report, runtime) = try await runTaskTimeoutScenario(tasks: [.award], commandRunner: commands)

        XCTAssertTrue(report.isSuccess)
        XCTAssertEqual(runtime.events.count { $0.message.contains("正在重启客户端") }, 1)
        XCTAssertTrue(runtime.events.contains { $0.message.contains("截图连接异常") })
        XCTAssertFalse(runtime.events.contains { $0.message.contains("准备暂未完成") })
    }

    @MainActor
    func testExtendedStartupEmitsAccountUpdateWaitBeforeReady() async throws {
        var result = CommandResult(exitCode: 0, standardOutput: "", standardError: "", timedOut: false)
        result.startupUpdateWaitExtended = true
        let commands = StubCommandRunner(startupResults: [result])
        let (report, runtime) = try await runTaskTimeoutScenario(tasks: [.award], commandRunner: commands)
        XCTAssertTrue(report.isSuccess)
        let events = runtime.events.filter { $0.phase == .switchingAccount }
        let waitIndex = try XCTUnwrap(events.firstIndex { $0.message == "正在等待游戏资源更新" })
        let readyIndex = try XCTUnwrap(events.firstIndex { $0.log.level == .success })
        XCTAssertLessThan(waitIndex, readyIndex)
        XCTAssertNotNil(events[waitIndex].log.accountID)
        XCTAssertEqual(events[waitIndex].log.clientID, events[readyIndex].log.clientID)
        XCTAssertEqual(events[waitIndex].log.accountID, events[readyIndex].log.accountID)
        XCTAssertTrue(events[waitIndex].log.details?.contains("600 秒") == true)
    }

    @MainActor
    func testEarlyScreenshotStopUsesOneRecoveryAndOnlyMonitorsStartup() async throws {
        let failure = CommandResult(exitCode: 0, standardOutput: "", standardError: "ScreencapFailed",
                                    timedOut: false, stopReason: .startupScreenshotFailure)
        for repeated in [false, true] {
            let commands = StubCommandRunner(startupResults: repeated ? [failure, failure] : [failure])
            let (report, runtime) = try await runTaskTimeoutScenario(tasks: [.award], commandRunner: commands, accountCount: 2)
            let startups = await commands.calls(for: "startup")
            let tasks = await commands.calls(for: "run")
            XCTAssertEqual(report.isSuccess, !repeated)
            XCTAssertTrue(startups.allSatisfy { $0.startupScreenshotPolicy == .standard })
            XCTAssertTrue(startups.allSatisfy { $0.timeout == 120 && $0.startupUpdateTimeout == 600 })
            XCTAssertTrue(tasks.allSatisfy { $0.startupScreenshotPolicy == nil })
            XCTAssertTrue(tasks.allSatisfy { $0.startupUpdateTimeout == nil })
            XCTAssertEqual(runtime.events.count { $0.message.contains("正在重启客户端") }, 1)
            XCTAssertTrue(runtime.events.contains { $0.message.contains("连续截图失败，已提前结束账号准备") })
            XCTAssertFalse(runtime.events.contains { $0.message.contains("准备暂未完成") })
            if repeated {
                XCTAssertEqual(startups.count, 2)
                XCTAssertTrue(tasks.isEmpty)
                XCTAssertEqual(report.unexecutedSteps, 2)
            }
        }
    }

    @MainActor
    func testPersistentScreenshotFailureSkipsRemainingAccountsAfterOneRestart() async throws {
        let failure = CommandResult(exitCode: 1, standardOutput: "", standardError: "ScreencapFailed", timedOut: false)
        let commands = StubCommandRunner(startupResults: [failure, failure])
        let (report, runtime) = try await runTaskTimeoutScenario(
            tasks: [.award], commandRunner: commands, accountCount: 2
        )
        let startups = await commands.calls(for: "startup")
        let tasks = await commands.calls(for: "run")

        XCTAssertFalse(report.isSuccess)
        XCTAssertEqual(report.unexecutedSteps, 2)
        XCTAssertEqual(startups.count, 2)
        XCTAssertTrue(tasks.isEmpty)
        XCTAssertEqual(runtime.events.count { $0.message.contains("正在重启客户端") }, 1)
        XCTAssertFalse(runtime.events.contains { $0.message.contains("测试账号 2") })
    }

    @MainActor
    func testRecoveredRetriesRemainVisibleWithoutCreatingWarnings() async throws {
        let (report, runtime) = try await runRetryScenario(startupFailures: 1, taskFailures: 1)
        let entries = runtime.events.map(\.log)

        XCTAssertTrue(report.isSuccess)
        XCTAssertTrue(report.attentionMessages.isEmpty)
        XCTAssertEqual(ActivitySession(id: "test", runID: entries.first?.runID, entries: entries).warningCount, 0)
        XCTAssertTrue(entries.contains {
            $0.level == .info
                && $0.message == "账号「测试账号」准备暂未完成，正在自动重试（1/1）"
                && $0.details?.contains("temporary network failure") == true
        })
        XCTAssertTrue(entries.contains {
            $0.level == .success && $0.message == "账号「测试账号」重试后已就绪"
        })
        XCTAssertTrue(entries.contains {
            $0.level == .info && $0.message == "账号「测试账号」：领取奖励未完成，正在自动重试（1/1）"
        })
        XCTAssertTrue(entries.contains {
            $0.level == .success && $0.message == "账号「测试账号」：领取奖励重试后已完成"
        })
    }

    @MainActor
    func testExhaustedAccountRetriesCreateOneActionableWarning() async throws {
        let (report, runtime) = try await runRetryScenario(startupFailures: 2, taskFailures: 0)
        let entries = runtime.events.map(\.log)
        let warnings = entries.filter { $0.level == .warning && $0.phase != .completed }

        XCTAssertFalse(report.isSuccess)
        XCTAssertEqual(report.attentionMessages.count, 1)
        XCTAssertEqual(report.skippedSteps, 1)
        XCTAssertEqual(report.unexecutedSteps, 1)
        XCTAssertEqual(report.runSummary, WorkflowRunSummary(
            completedSteps: 0,
            failedSteps: 0,
            unexecutedSteps: 1,
            totalSteps: 1
        ))
        XCTAssertEqual(warnings.count, 1)
        XCTAssertEqual(warnings[0].phase, .attention)
        XCTAssertTrue(warnings[0].message.contains("账号「测试账号」准备失败"))
        XCTAssertTrue(warnings[0].details?.contains("temporary network failure") == true)
        XCTAssertFalse(entries.contains { $0.task != nil })
        XCTAssertEqual(entries.last?.runSummary, report.runSummary)
        XCTAssertEqual(entries.last?.message, "流程部分完成：0/1 个步骤完成，1 个未执行；需要手动处理：客户端「测试客户端」不可用，已跳过该客户端中 1 个账号的 1 个待执行任务。触发原因：账号「测试账号」准备失败。网络或 MaaTools 连接异常，自动重试仍未恢复；请手动检查游戏和网络")
    }

    @MainActor
    func testClientScopedStartupFailureReportsEverySkippedAccount() async throws {
        let (report, runtime) = try await runRetryScenario(
            startupFailures: 2,
            taskFailures: 0,
            startupFailureOutput: "GameOffline: Auto reconnect disabled, stopping",
            maxRetries: 0,
            opensOnWait: true,
            accountCount: 2
        )
        let entries = runtime.events.map(\.log)
        let warning = try XCTUnwrap(entries.first { $0.phase == .attention })

        XCTAssertEqual(report.unexecutedSteps, 2)
        XCTAssertEqual(report.accounts.map(\.attention), [.connection, .connection])
        XCTAssertEqual(report.failedSteps, 0)
        XCTAssertEqual(
            warning.message,
            "客户端「测试客户端」不可用，已跳过该客户端中 2 个账号的 2 个待执行任务。触发原因：账号「测试账号 1」准备失败。游戏连接已离线，重启客户端后仍未恢复；请先检查网络和代理是否可用，再手动进入游戏主界面；若仍无法登录，请检查维护、登录、更新或异常弹窗"
        )
        XCTAssertFalse(entries.contains { $0.accountID != nil && $0.message.contains("测试账号 2") })
    }

    @MainActor
    func testGameOfflineRestartsClientOnceBeforePreparingAccountAgain() async throws {
        let (report, runtime) = try await runRetryScenario(
            startupFailures: 1,
            taskFailures: 0,
            startupFailureOutput: "GameOffline: Auto reconnect disabled, stopping",
            maxRetries: 0,
            opensOnWait: true
        )

        XCTAssertTrue(report.isSuccess)
        XCTAssertTrue(runtime.events.contains {
            $0.log.level == .info && $0.message.contains("检测到游戏连接离线，正在重启客户端")
        })
        XCTAssertTrue(runtime.events.contains {
            $0.log.level == .success && $0.message == "账号「测试账号」恢复后已就绪"
        })
        XCTAssertEqual(runtime.events.count {
            $0.log.level == .info && $0.message.contains("检测到游戏连接离线，正在重启客户端")
        }, 1)
        XCTAssertGreaterThanOrEqual(runtime.terminationRequests.filter { $0 }.count, 2)
    }

    @MainActor
    func testGameOfflineWithZeroExitCodeRestartsBeforeRunningTasks() async throws {
        let commandRunner = StubCommandRunner(
            startupResults: [
                CommandResult(
                    exitCode: 0,
                    standardOutput: "",
                    standardError: "GameOffline: Auto reconnect disabled, stopping",
                    timedOut: false
                ),
                CommandResult(exitCode: 0, standardOutput: "startup complete", standardError: "", timedOut: false),
            ]
        )
        let (report, runtime) = try await runTaskTimeoutScenario(
            tasks: [.award],
            commandRunner: commandRunner
        )
        let startupCalls = await commandRunner.calls(for: "startup")
        let taskCalls = await commandRunner.calls(for: "run")

        XCTAssertTrue(report.isSuccess)
        XCTAssertEqual(startupCalls.count, 2)
        XCTAssertEqual(taskCalls.count, 1)
        XCTAssertEqual(runtime.events.count {
            $0.log.level == .info && $0.message.contains("检测到游戏连接离线，正在重启客户端")
        }, 1)
        XCTAssertTrue(runtime.events.contains {
            $0.log.level == .success && $0.message == "账号「测试账号」恢复后已就绪"
        })
    }

    @MainActor
    func testStartupAccountMismatchSkipsOnlyThatAccountWithoutRestartingClient() async throws {
        let failure = CommandResult(exitCode: 1, standardOutput: "", standardError: "account not found", timedOut: false)
        let commands = StubCommandRunner(startupResults: [failure, failure])
        let (report, runtime) = try await runTaskTimeoutScenario(tasks: [.award], commandRunner: commands, accountCount: 2)
        let startups = await commands.calls(for: "startup")
        let tasks = await commands.calls(for: "run")
        XCTAssertEqual(report.unexecutedSteps, 1)
        XCTAssertEqual(report.runSummary?.completedSteps, 1)
        XCTAssertEqual(report.accounts, [
            .init(number: 1, client: .official, total: 1, attention: .account),
            .init(number: 2, client: .official, resolved: 1, total: 1, completed: [.award])
        ])
        XCTAssertEqual(startups.count, 3)
        XCTAssertEqual(tasks.count, 1)
        XCTAssertFalse(runtime.events.contains { $0.message.contains("正在重启客户端") })
        XCTAssertTrue(runtime.events.contains { $0.message.contains("测试账号 2") && $0.message.contains("已就绪") })
        XCTAssertTrue(startups.allSatisfy { $0.arguments.first == "run" && !$0.arguments.contains("--account-name") })
    }

    @MainActor
    func testRepeatedGameOfflineDoesNotRestartTheSameAccountTwice() async throws {
        let (report, runtime) = try await runRetryScenario(
            startupFailures: 2,
            taskFailures: 0,
            startupFailureOutput: "GameOffline: Auto reconnect disabled, stopping",
            maxRetries: 0,
            opensOnWait: true
        )

        XCTAssertFalse(report.isSuccess)
        XCTAssertEqual(report.unexecutedSteps, 1)
        XCTAssertEqual(runtime.events.count {
            $0.log.level == .info && $0.message.contains("检测到游戏连接离线，正在重启客户端")
        }, 1)
        XCTAssertTrue(runtime.events.last?.message.contains("重启客户端后仍未恢复") == true)
    }

    @MainActor
    private func runRetryScenario(
        startupFailures: Int,
        taskFailures: Int,
        startupFailureOutput: String = "temporary network failure",
        maxRetries: Int = 1,
        opensOnWait: Bool = false,
        accountCount: Int = 1
    ) async throws -> (WorkflowReport, StubClientRuntime) {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appending(path: "Applications/Test Game.app", directoryHint: .isDirectory)
        try createTestApplication(at: app)
        let cli = root.appending(path: "maa-cli")
        let startupCounter = root.appending(path: "startup-count").path
        let taskCounter = root.appending(path: "task-count").path
        let script = """
        #!/bin/sh
        if [ "$1" = "run" ] && [ "${2##*-}" = "startup" ]; then
          count=0
          [ ! -f "\(startupCounter)" ] || count=$(sed -n '1p' "\(startupCounter)")
          count=$((count + 1))
          printf '%s\n' "$count" > "\(startupCounter)"
          if [ "$count" -le "\(startupFailures)" ]; then
            printf '%s\n' '\(startupFailureOutput)' >&2
            exit 1
          fi
        elif [ "$1" = "run" ] && [ "${2##*-}" = "award" ]; then
          count=0
          [ ! -f "\(taskCounter)" ] || count=$(sed -n '1p' "\(taskCounter)")
          count=$((count + 1))
          printf '%s\n' "$count" > "\(taskCounter)"
          if [ "$count" -le "\(taskFailures)" ]; then
            printf '%s\n' 'temporary task failure' >&2
            exit 1
          fi
        fi
        """
        try Data(script.utf8).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)

        let accounts = accountCount == 1
            ? [AccountConfiguration(name: "测试账号", accountSelector: "fixture-selector")]
            : (1...accountCount).map {
                AccountConfiguration(name: "测试账号 \($0)", accountSelector: "fixture-selector-\($0)")
            }
        let client = ClientConfiguration(
            name: "测试客户端",
            kind: .official,
            appPath: app.path,
            address: "127.0.0.1:65493",
            profileName: "retry-severity",
            bundleIdentifier: "dev.automaa.tests.retry-severity",
            accounts: accounts
        )
        var plan = AutomationPlan.lightRoutine
        plan.recruit.enabled = false
        plan.infrast.enabled = false
        plan.mall.enabled = false
        plan.award.enabled = true
        plan.fight.enabled = false
        plan.policy.hotUpdateBeforeRun = false
        plan.policy.maxRetries = maxRetries
        let configuration = AppConfiguration(cliPath: cli.path, clients: [client], plans: [plan])
        let runtime = StubClientRuntime(closesOnForce: true, opensOnWait: opensOnWait)
        let runner = WorkflowRunner(
            directories: AppDirectories(root: root),
            portProbe: runtime,
            gameController: runtime,
            shutdownPolicy: .immediate,
            eventSink: runtime.record
        )

        let report = await runner.run(configuration, planID: plan.id, request: .newRound)
        return (report, runtime)
    }

    @MainActor
    private func runTaskTimeoutScenario(
        tasks: [TaskKind],
        commandRunner: StubCommandRunner,
        accountCount: Int = 1
    ) async throws -> (WorkflowReport, StubClientRuntime) {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appending(path: "Applications/Test Game.app", directoryHint: .isDirectory)
        try createTestApplication(at: app)
        let accounts = (1...accountCount).map {
            AccountConfiguration(
                name: accountCount == 1 ? "测试账号" : "测试账号 \($0)",
                accountSelector: "fixture-selector-\($0)"
            )
        }
        let client = ClientConfiguration(
            name: "测试客户端",
            kind: .official,
            appPath: app.path,
            address: "127.0.0.1:65490",
            profileName: "task-timeout",
            bundleIdentifier: "dev.automaa.tests.task-timeout",
            accounts: accounts
        )
        var plan = AutomationPlan.lightRoutine
        plan.stepOrder = TaskKind.allCases
        plan.fight.enabled = tasks.contains(.fight)
        plan.recruit.enabled = tasks.contains(.recruit)
        plan.infrast.enabled = tasks.contains(.infrast)
        plan.mall.enabled = tasks.contains(.mall)
        plan.award.enabled = tasks.contains(.award)
        plan.policy.hotUpdateBeforeRun = false
        plan.policy.maxRetries = 1
        let configuration = AppConfiguration(cliPath: "/usr/bin/true", clients: [client], plans: [plan])
        let runtime = StubClientRuntime(closesOnForce: true, opensOnWait: true)
        let runner = WorkflowRunner(
            directories: AppDirectories(root: root),
            portProbe: runtime,
            gameController: runtime,
            shutdownPolicy: .immediate,
            commandRunner: commandRunner,
            eventSink: runtime.record
        )

        let report = await runner.run(configuration, planID: plan.id, request: .newRound)
        let state = try ExecutionStateStore(directories: AppDirectories(root: root)).loadForExecution()
        XCTAssertEqual(state.completedSteps.count, report.runSummary?.completedSteps)
        return (report, runtime)
    }

    private func capturePlan(at root: URL, captureModes: [Bool]) throws -> AppConfiguration {
        let clients = try captureModes.enumerated().map { index, capture in
            let app = root.appending(path: "Fixture-\(index).app")
            try createTestApplication(at: app)
            var client = ClientConfiguration(name: "测试 \(index)", kind: .official, appPath: app.path,
                address: "127.0.0.1:\(61490 + index)", profileName: "capture-\(index)",
                bundleIdentifier: "dev.automaa.tests.capture.\(index)", accounts: [.init(name: "测试账号")])
            client.usesSystemScreenCapture = capture
            return client
        }
        var plan = AutomationPlan.lightRoutine
        plan.policy.hotUpdateBeforeRun = false
        plan.recruit.enabled = false
        plan.fight.enabled = false
        plan.mall.enabled = false
        plan.infrast.enabled = false
        plan.award.enabled = true
        return AppConfiguration(cliPath: "/usr/bin/true", clients: clients, plans: [plan])
    }

    @MainActor
    func testMAACommandsUseEachClientsProfileWithoutAddressOverrides() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        var config = try capturePlan(at: root, captureModes: [false, false])
        config.clients[0].profileName = "capture 0"
        config.clients[1].kind = .yoStarJP
        let runtime = StubClientRuntime(closesOnForce: true, opensOnWait: true)
        let commands = StubCommandRunner()
        let runner = WorkflowRunner(directories: directories, portProbe: runtime, gameController: runtime,
            shutdownPolicy: .immediate, commandRunner: commands)
        let report = await runner.run(config, planID: config.plans[0].id)
        XCTAssertTrue(report.isSuccess)

        let profiles = ["capture-0", "capture-1"]
        for (client, name) in zip(config.clients, profiles) {
            let url = directories.maaConfig.appending(path: "profiles/\(name).toml")
            let profile = try String(contentsOf: url, encoding: .utf8)
            XCTAssertTrue(profile.contains("address = \"\(client.address)\""))
        }
        for command in ["startup", "run", "closedown"] {
            let calls = await commands.calls(for: command)
            XCTAssertEqual(calls.map { $0.arguments.first }, ["run", "run"], command)
            let options = command == "startup" ? ["--no-auto-reconnect"] : []
            XCTAssertEqual(calls.map { Array($0.arguments.dropFirst(2)) },
                           profiles.map { options + ["-p", $0, "--batch"] }, command)
        }
    }

    @MainActor
    func testScreenCaptureDenialPreservesPreviousRoundBeforeAnyCommand() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        var config = try capturePlan(at: root, captureModes: [true, true])
        config.plans[0].policy.hotUpdateBeforeRun = true
        let planID = config.plans[0].id
        var state = ExecutionState().forGameDays(of: config.clients, at: Date())
        let round = state.startRound(for: planID, at: Date())
        try ExecutionStateStore(directories: directories).save(state)
        let previous = try Data(contentsOf: directories.executionState)
        let runtime = StubClientRuntime(closesOnForce: true)
        let commands = StubCommandRunner()
        let runner = WorkflowRunner(directories: directories, portProbe: runtime, gameController: runtime,
            shutdownPolicy: .immediate, commandRunner: commands, hasScreenCaptureAccess: { false }, eventSink: runtime.record)
        var signals: [WorkflowSignal] = []
        let result = await runner.run(config, planID: planID, signal: { signals.append($0) })
        XCTAssertEqual(signals.count, 1)
        guard case let .finished(digest) = signals.first else { return XCTFail("Missing failure digest") }
        XCTAssertEqual(digest.blocker, .screenCapturePermission)
        XCTAssertEqual(digest.outcome, .failed)
        XCTAssertTrue(digest.needsAttention)
        XCTAssertTrue(digest.accounts.isEmpty)
        XCTAssertTrue(try XCTUnwrap(result.fatalError).contains("录屏权限"))
        XCTAssertEqual(runtime.events.last?.log.startBlocker, .screenCapturePermission)
        XCTAssertEqual(result.unexecutedSteps, 2)
        XCTAssertEqual(runtime.launches, 0)
        XCTAssertTrue(runtime.terminationRequests.isEmpty)
        let calls = await commands.calls(for: "dir")
        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(try Data(contentsOf: directories.executionState), previous)
        XCTAssertEqual(ExecutionStateStore(directories: directories).loadSnapshot().currentRound(for: planID)?.id, round.id)
    }

    @MainActor
    func testScreenCaptureMixedPlanResumesOnlyBlockedClientAfterGrant() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        let config = try capturePlan(at: root, captureModes: [true, false])
        let planID = config.plans[0].id
        let runtime = StubClientRuntime(closesOnForce: true, opensOnWait: true)
        let commands = StubCommandRunner()
        func run(_ request: WorkflowRunRequest, allowed: @escaping @MainActor @Sendable () -> Bool) async -> WorkflowReport {
            let runner = WorkflowRunner(directories: directories, portProbe: runtime, gameController: runtime,
                shutdownPolicy: .immediate, commandRunner: commands, hasScreenCaptureAccess: allowed)
            return await runner.run(config, planID: planID, request: request)
        }
        let denied = await run(.newRound) { false }
        XCTAssertNil(denied.fatalError)
        XCTAssertEqual(denied.unexecutedSteps, 1)
        XCTAssertEqual(denied.succeededSteps, 1)
        XCTAssertTrue(denied.attentionMessages.first?.contains("录屏权限") == true)
        XCTAssertEqual(runtime.launches, 1)
        let state = ExecutionStateStore(directories: directories).loadSnapshot()
        let round = try XCTUnwrap(state.currentRound(for: planID))
        let resumed = await run(.resume(roundID: round.id)) { true }
        XCTAssertTrue(resumed.isSuccess)
        XCTAssertEqual(resumed.succeededSteps, 1)
        XCTAssertEqual(runtime.launches, 2)
        let done = await run(.resume(roundID: round.id)) {
            XCTFail("Resolved clients must not request a preflight")
            return false
        }
        XCTAssertTrue(done.isSuccess)
        XCTAssertEqual(runtime.launches, 2)
    }

    @MainActor
    func testScreenCaptureRevokedAfterLaunchClosesOwnedClientWithoutRunningMAA() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let config = try capturePlan(at: root, captureModes: [true])
        let runtime = StubClientRuntime(closesOnForce: true)
        let commands = StubCommandRunner()
        let runner = WorkflowRunner(directories: AppDirectories(root: root), portProbe: runtime, gameController: runtime,
            shutdownPolicy: .immediate, commandRunner: commands, hasScreenCaptureAccess: { runtime.launches == 0 })
        let report = await runner.run(config, planID: config.plans[0].id)
        XCTAssertEqual(runtime.launches, 1)
        XCTAssertFalse(runtime.isClientRunning)
        XCTAssertFalse(runtime.isPortOpen)
        XCTAssertEqual(report.unexecutedSteps, 1)
        XCTAssertTrue(report.attentionMessages.first?.contains("录屏权限") == true)
        for name in ["startup", "run", "closedown"] {
            let calls = await commands.calls(for: name)
            XCTAssertTrue(calls.isEmpty)
        }
    }

    @MainActor
    func testResumingCompletedRoundDoesNotLaunchClient() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        let account = AccountConfiguration(name: "已完成账号")
        let client = ClientConfiguration(
            name: "应用路径故意不存在",
            kind: .official,
            appPath: "/Applications/Definitely-Missing-Completed-Game.app",
            profileName: "completed-client",
            bundleIdentifier: "dev.automaa.tests.completed",
            accounts: [account]
        )
        var plan = AutomationPlan.lightRoutine
        plan.policy.hotUpdateBeforeRun = false
        let config = AppConfiguration(cliPath: "/usr/bin/true", clients: [client], plans: [plan])
        let completedSteps = Set(plan.enabledTasks.map {
            "\(plan.id.uuidString)/\(client.id.uuidString)/\(account.id.uuidString)/\($0.rawValue)"
        })
        var state = ExecutionState(dateKey: ExecutionStateStore.todayKey)
        let round = state.startRound(for: plan.id, at: Date())
        state.completedSteps = completedSteps
        try ExecutionStateStore(directories: directories).save(state)

        let report = await WorkflowRunner(directories: directories).run(config, planID: plan.id, request: .resume(roundID: round.id))

        XCTAssertTrue(report.isSuccess)
        XCTAssertEqual(report.skippedSteps, plan.enabledTasks.count)
        XCTAssertTrue(report.attentionMessages.isEmpty)
    }

    @MainActor
    func testCheckpointsAreIsolatedBetweenPlans() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        let account = AccountConfiguration(name: "账号")
        let app = root.appending(path: "Plan Isolation.app")
        try createTestApplication(at: app)
        let client = ClientConfiguration(
            name: "隔离测试客户端",
            kind: .official,
            appPath: app.path,
            address: "127.0.0.1:61487",
            profileName: "plan-isolation",
            bundleIdentifier: "dev.automaa.tests.plan-isolation",
            accounts: [account]
        )
        var light = AutomationPlan.lightRoutine
        var complete = AutomationPlan.completeRoutine
        light.policy.hotUpdateBeforeRun = false
        complete.policy.hotUpdateBeforeRun = false
        light.fight.enabled = false
        complete.fight.enabled = false
        let config = AppConfiguration(cliPath: "/usr/bin/true", clients: [client], plans: [light, complete])
        let completedSteps = Set(light.enabledTasks.map {
            "\(light.id.uuidString)/\(client.id.uuidString)/\(account.id.uuidString)/\($0.rawValue)"
        })
        var state = ExecutionState(dateKey: ExecutionStateStore.todayKey)
        let lightRound = state.startRound(for: light.id, at: Date())
        state.completedSteps = completedSteps
        try ExecutionStateStore(directories: directories).save(state)

        let runtime = StubClientRuntime(closesOnForce: true)
        let runner = WorkflowRunner(directories: directories, portProbe: runtime, gameController: runtime,
            shutdownPolicy: .immediate, commandRunner: StubCommandRunner())
        let report = await runner.run(config, planID: complete.id)
        XCTAssertTrue(report.isSuccess, report.fatalError ?? report.attentionMessages.joined(separator: " | "))
        XCTAssertEqual(report.succeededSteps, complete.enabledTasks.count)
        XCTAssertEqual(report.skippedSteps, 0)
        let expected = completedSteps.union(complete.enabledTasks.map {
            "\(complete.id.uuidString)/\(client.id.uuidString)/\(account.id.uuidString)/\($0.rawValue)"
        })
        XCTAssertEqual(ExecutionStateStore(directories: directories).loadSnapshot().completedSteps, expected)
        let resumed = await runner.run(config, planID: light.id, request: .resume(roundID: lightRound.id))
        XCTAssertTrue(resumed.isSuccess)
        XCTAssertEqual(resumed.skippedSteps, light.enabledTasks.count)
        XCTAssertEqual(runtime.launches, 1)
    }

    @MainActor
    func testNewRoundsRepeatCompletedTasksAndRejectArchivedContinuation() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appending(path: "Round Test.app")
        try createTestApplication(at: app)
        let client = ClientConfiguration(name: "测试客户端", kind: .official, appPath: app.path,
                                         address: "127.0.0.1:61488", profileName: "round-test",
                                         bundleIdentifier: "dev.automaa.tests.rounds", accounts: [AccountConfiguration(name: "测试账号")])
        var plan = AutomationPlan.lightRoutine
        plan.fight.enabled = false
        plan.policy.hotUpdateBeforeRun = false
        let config = AppConfiguration(cliPath: "/usr/bin/true", clients: [client], plans: [plan])
        let directories = AppDirectories(root: root)
        let store = ExecutionStateStore(directories: directories)
        let runtime = StubClientRuntime(closesOnForce: true, opensOnWait: true)
        let runner = WorkflowRunner(directories: directories, portProbe: runtime, gameController: runtime,
                                   shutdownPolicy: .immediate, commandRunner: StubCommandRunner())
        let first = await runner.run(config, planID: plan.id)
        let old = try XCTUnwrap(store.loadSnapshot().currentRound(for: plan.id))
        let second = await runner.run(config, planID: plan.id)
        let current = try XCTUnwrap(store.loadSnapshot().currentRound(for: plan.id))
        XCTAssertTrue(first.isSuccess)
        XCTAssertTrue(second.isSuccess)
        XCTAssertEqual(first.succeededSteps, plan.enabledTasks.count)
        XCTAssertEqual(second.succeededSteps, plan.enabledTasks.count)
        XCTAssertEqual(second.skippedSteps, 0)
        XCTAssertNotEqual(old.id, current.id)
        XCTAssertEqual(current.number, 2)
        XCTAssertEqual(runtime.launches, 2)

        let archived = await runner.run(config, planID: plan.id, request: .resume(roundID: old.id))
        XCTAssertNotNil(archived.fatalError)
        XCTAssertEqual(store.loadSnapshot().currentRound(for: plan.id), current)
        let resumed = await runner.run(config, planID: plan.id, request: .resume(roundID: current.id))
        XCTAssertTrue(resumed.isSuccess)
        XCTAssertEqual(resumed.skippedSteps, plan.enabledTasks.count)
        XCTAssertEqual(runtime.launches, 2)
    }

    @MainActor
    func testContinuationKeepsSuccessfulTasksFromCurrentRound() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appending(path: "Continuation Test.app")
        try createTestApplication(at: app)
        let client = ClientConfiguration(name: "测试客户端", kind: .official, appPath: app.path,
                                         address: "127.0.0.1:61489", profileName: "round-continuation",
                                         bundleIdentifier: "dev.automaa.tests.round-continuation", accounts: [AccountConfiguration(name: "测试账号")])
        var plan = AutomationPlan.lightRoutine
        plan.fight.enabled = false
        plan.infrast.enabled = false
        plan.policy.hotUpdateBeforeRun = false
        plan.policy.maxRetries = 0
        let config = AppConfiguration(cliPath: "/usr/bin/true", clients: [client], plans: [plan])
        let directories = AppDirectories(root: root)
        let runtime = StubClientRuntime(closesOnForce: true, opensOnWait: true)
        let commands = StubCommandRunner(taskResults: [
            CommandResult(exitCode: 0, standardOutput: "", standardError: "", timedOut: false),
            CommandResult(exitCode: 1, standardOutput: "", standardError: "test failure", timedOut: false),
        ])
        let runner = WorkflowRunner(directories: directories, portProbe: runtime, gameController: runtime,
                                   shutdownPolicy: .immediate, commandRunner: commands)
        let first = await runner.run(config, planID: plan.id)
        let round = try XCTUnwrap(ExecutionStateStore(directories: directories).loadSnapshot().currentRound(for: plan.id))
        XCTAssertEqual(first.succeededSteps, 1)
        XCTAssertEqual(first.failedSteps, 1)
        let resumed = await runner.run(config, planID: plan.id, request: .resume(roundID: round.id))
        XCTAssertTrue(resumed.isSuccess)
        XCTAssertEqual(resumed.succeededSteps, 1)
        XCTAssertEqual(resumed.skippedSteps, 1)
        XCTAssertEqual(ExecutionStateStore(directories: directories).loadSnapshot().currentRound(for: plan.id), round)
    }

    @MainActor
    func testUnavailableClientDoesNotStopFollowingClients() async {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var plan = AutomationPlan.lightRoutine
        plan.policy.hotUpdateBeforeRun = false
        let config = AppConfiguration(
            cliPath: "/usr/bin/true",
            clients: [
                missingClient(name: "缺失客户端 1", path: "/Applications/Definitely-Missing-One.app", port: 65534),
                missingClient(name: "缺失客户端 2", path: "/Applications/Definitely-Missing-Two.app", port: 65533),
            ],
            plans: [plan]
        )

        let report = await WorkflowRunner(directories: AppDirectories(root: root)).run(config, planID: plan.id, request: .newRound)

        XCTAssertNil(report.fatalError)
        XCTAssertEqual(report.attentionMessages.count, 2)
        XCTAssertEqual(report.skippedSteps, plan.enabledTasks.count * 2)
        XCTAssertEqual(report.failedSteps, 0)
    }

    @MainActor
    func testMissingCLIStopsBeforeOpeningClients() async {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var plan = AutomationPlan.lightRoutine
        plan.policy.hotUpdateBeforeRun = false
        let config = AppConfiguration(
            cliPath: "/Applications/Definitely-Missing-maa-cli",
            clients: [missingClient(name: "不应启动", path: "/Applications/Definitely-Missing-Game.app", port: 65534)],
            plans: [plan]
        )

        let report = await WorkflowRunner(directories: AppDirectories(root: root)).run(config, planID: plan.id, request: .newRound)

        XCTAssertNotNil(report.fatalError)
        XCTAssertTrue(report.attentionMessages.isEmpty)
        XCTAssertEqual(report.skippedSteps, 0)
    }

    @MainActor
    func testDuplicateAccountSelectorsStopBeforeOpeningClient() async {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var plan = AutomationPlan.lightRoutine
        plan.policy.hotUpdateBeforeRun = false
        let first = AccountConfiguration(name: "测试账号一", accountSelector: "same")
        let second = AccountConfiguration(name: "测试账号二", accountSelector: "same")
        let client = ClientConfiguration(
            name: "不应启动",
            kind: .official,
            appPath: "/Applications/Definitely-Missing-Duplicate-Selector.app",
            address: "127.0.0.1:65530",
            profileName: "duplicate-selector",
            bundleIdentifier: "dev.automaa.tests.duplicate-selector",
            accounts: [first, second]
        )
        let config = AppConfiguration(cliPath: "/usr/bin/true", clients: [client], plans: [plan])

        let report = await WorkflowRunner(directories: AppDirectories(root: root)).run(
            config,
            planID: plan.id,
            request: .newRound
        )

        XCTAssertTrue(report.fatalError?.contains("账号片段不能重复") == true)
        XCTAssertTrue(report.attentionMessages.isEmpty)
        XCTAssertEqual(report.skippedSteps, 0)
    }

    @MainActor
    func testSelectedShortSelectorCannotRunAgainstALongerLoginInTheSameClient() async {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let short = AccountConfiguration(name: "甲", accountSelector: "a***")
        let long = AccountConfiguration(name: "乙", accountSelector: "a***b")
        let client = ClientConfiguration(name: "匹配测试", kind: .txwy, appPath: root.appending(path: "fixture.app").path,
            address: "127.0.0.1:65495", profileName: "selector-test", bundleIdentifier: "dev.automaa.tests.match", accounts: [short, long])
        var plan = AutomationPlan.lightRoutine
        plan.includesAllEnabledAccounts = false
        plan.accountIDs = [short.id]
        let configuration = AppConfiguration(cliPath: "/usr/bin/true", clients: [client], plans: [plan])
        let report = await WorkflowRunner(directories: .init(root: root)).run(configuration, planID: plan.id)
        XCTAssertTrue(report.fatalError?.contains("包含") == true)
        XCTAssertFalse(report.fatalError?.contains(short.accountSelector) == true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: AppDirectories(root: root).executionState.path))
    }

    func testUnsupportedClientAccountSwitchingIsRejectedBeforeRunning() {
        let first = AccountConfiguration(name: "测试账号一", accountSelector: "first")
        let second = AccountConfiguration(name: "测试账号二", accountSelector: "second")
        let client = ClientConfiguration(
            name: "日服测试客户端",
            kind: .yoStarJP,
            appPath: "/Applications/Definitely-Missing-YoStarJP.app",
            address: "127.0.0.1:65529",
            profileName: "unsupported-account-switch",
            bundleIdentifier: "dev.automaa.tests.yostar-jp",
            accounts: [first, second]
        )
        let plan = AutomationPlan.lightRoutine
        let config = AppConfiguration(cliPath: "/usr/bin/true", clients: [client], plans: [plan])

        let problems = ConfigurationValidator.readinessProblems(in: config, planID: plan.id)

        XCTAssertTrue(problems.contains {
            $0.severity == .error && $0.message.contains("日服不支持自动切换账号")
        })
        XCTAssertTrue(problems.contains {
            $0.severity == .error && $0.message.contains("账号片段必须留空")
        })
    }

    func testYoStarKRAccountSwitchingUsesTheSameUniqueSelectorRules() {
        let first = AccountConfiguration(name: "韩服账号一", accountSelector: "01@gmail")
        let second = AccountConfiguration(name: "韩服账号二", accountSelector: "02@gmail")
        let client = ClientConfiguration(
            name: "韩服测试客户端",
            kind: .yoStarKR,
            appPath: "/Applications/Definitely-Missing-YoStarKR.app",
            address: "127.0.0.1:65528",
            profileName: "supported-account-switch",
            bundleIdentifier: "dev.automaa.tests.yostar-kr",
            accounts: [first, second]
        )
        let plan = AutomationPlan.lightRoutine
        let config = AppConfiguration(cliPath: "/usr/bin/true", clients: [client], plans: [plan])

        let problems = ConfigurationValidator.readinessProblems(in: config, planID: plan.id)

        XCTAssertFalse(problems.contains { $0.id.contains("account-switch-unsupported") })
        XCTAssertFalse(problems.contains { $0.id.contains("selector-unsupported") })
        XCTAssertFalse(problems.contains { $0.id.contains("selector-empty") })
        XCTAssertFalse(problems.contains { $0.id.contains("selector-duplicate") })
    }

    private actor StubMAACoreReleaseManifestFetcher: MAACoreReleaseManifestFetching {
        private let resolvedVersion: MAASemanticVersion
        private var transientFailures: Int
        private var urls: [URL] = []

        init(version: String, transientFailures: Int = 0) {
            resolvedVersion = MAASemanticVersion(version)!
            self.transientFailures = transientFailures
        }

        func manifest(at url: URL) async throws -> MAACoreReleaseManifest {
            urls.append(url)
            if transientFailures > 0 {
                transientFailures -= 1
                throw URLError(.timedOut)
            }
            return .init(version: resolvedVersion.description)
        }

        func requestedURLs() -> [URL] {
            urls
        }
    }

    private struct FakeMAAInstallation {
        let data: URL
        let cache: URL
        let library: URL
        let resource: URL
        let hotUpdate: URL
        let probe: URL
    }

    private func makeFakeMAAInstallation(at root: URL) throws -> FakeMAAInstallation {
        let data = root.appending(path: "maa-data", directoryHint: .isDirectory)
        let cache = root.appending(path: "maa-cache", directoryHint: .isDirectory)
        let library = data.appending(path: "lib", directoryHint: .isDirectory)
        let resource = data.appending(path: "resource", directoryHint: .isDirectory)
        let hotUpdate = data.appending(path: "MaaResource", directoryHint: .isDirectory)
        let probe = root.appending(path: "resource-probe")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: resource, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: hotUpdate.appending(path: "resource", directoryHint: .isDirectory),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: cache.appending(path: "resource", directoryHint: .isDirectory),
            withIntermediateDirectories: true
        )
        try Data("fake MaaCore".utf8).write(to: library.appending(path: "libMaaCore.dylib"))
        try Data("base".utf8).write(to: resource.appending(path: "version.json"))
        try Data("hot".utf8).write(to: hotUpdate.appending(path: "resource/version.json"))
        try Data("""
        #!/bin/sh
        shift 2
        for root in "$@"; do
          if [ -f "$root/resource/incompatible" ]; then
            printf '%s\n' "MaaCore rejected staged resources" >&2
            exit 1
          fi
        done
        exit 0
        """.utf8).write(to: probe)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: probe.path)
        return .init(
            data: data,
            cache: cache,
            library: library,
            resource: resource,
            hotUpdate: hotUpdate,
            probe: probe
        )
    }

    private func writeFakeMAACLI(
        at cli: URL,
        installation: FakeMAAInstallation,
        coreVersion: String = "v6.16.8",
        body: String
    ) throws {
        try Data("""
        #!/bin/sh
        if [ "$1" = "dir" ]; then
          case "$2" in
            data) printf '%s\n' "\(installation.data.path)" ;;
            cache) printf '%s\n' "\(installation.cache.path)" ;;
            library) printf '%s\n' "\(installation.library.path)" ;;
            resource) printf '%s\n' "\(installation.resource.path)" ;;
            hot-update) printf '%s\n' "\(installation.hotUpdate.path)" ;;
          esac
          exit 0
        fi
        if [ "$1" = "version" ] && [ "$2" = "maa-core" ]; then
          printf '%s\n' "MaaCore \(coreVersion)"
          exit 0
        fi
        \(body)
        """.utf8).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
    }

    private func populatedConfiguration() -> AppConfiguration {
        AppConfiguration(clients: [
            ClientConfiguration(
                name: "测试客户端 1",
                kind: .official,
                appPath: "/tmp/automaa-fixtures/never-exists-game-one.app",
                profileName: "client-1",
                bundleIdentifier: "dev.automaa.tests.game-one",
                accounts: [AccountConfiguration(name: "测试账号 1")]
            ),
            ClientConfiguration(
                name: "测试客户端 2",
                kind: .yoStarJP,
                appPath: "/tmp/automaa-fixtures/never-exists-game-two.app",
                profileName: "client-2",
                bundleIdentifier: "dev.automaa.tests.game-two",
                accounts: [AccountConfiguration(name: "测试账号 2")]
            ),
        ])
    }

    private func missingClient(name: String, path: String, port: Int) -> ClientConfiguration {
        ClientConfiguration(
            name: name,
            kind: .official,
            appPath: path,
            address: "localhost:\(port)",
            profileName: "missing-\(port)",
            bundleIdentifier: "dev.automaa.tests.missing-\(port)",
            accounts: [AccountConfiguration(name: "账号 \(port)")]
        )
    }

    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "automaa-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    private func createTestApplication(at app: URL) throws {
        let contents = app.appending(path: "Contents", directoryHint: .isDirectory)
        let executables = contents.appending(path: "MacOS", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: executables, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: executables.appending(path: "TestGame"),
            withDestinationURL: URL(filePath: "/usr/bin/true")
        )
        let payload: [String: Any] = [
            "CFBundleExecutable": "TestGame",
            "CFBundleIdentifier": "dev.automaa.tests.retry-game",
            "CFBundleName": "AutoMAA Test Game",
            "CFBundlePackageType": "APPL",
            "CFBundleVersion": "1",
        ]
        let data = try PropertyListSerialization.data(
            fromPropertyList: payload,
            format: .xml,
            options: 0
        )
        try data.write(to: contents.appending(path: "Info.plist"), options: .atomic)
    }

    private func generatedParams(
        _ task: TaskKind,
        plan: AutomationPlan,
        client: ClientConfiguration,
        account: AccountConfiguration,
        writer: MAAConfigurationWriter,
        root: URL
    ) throws -> [String: Any] {
        let name = writer.taskName(planID: plan.id, clientID: client.id, accountID: account.id, task: task)
        let data = try Data(contentsOf: root.appending(path: "MAA/tasks/\(name).json"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let tasks = try XCTUnwrap(json["tasks"] as? [[String: Any]])
        return try XCTUnwrap(tasks.first?["params"] as? [String: Any])
    }
}
