import AppKit
import AutoMAAKit
import SwiftUI
import Testing
@testable import AutoMAA

@MainActor
@Suite("Workspace run controls")
struct WorkspaceRunControlsTests {
    @Test("shortcuts follow the focused window and sheets block cancellation in every window")
    func focusedCancellationScope() {
        for scope in [OperationCommandScope.maaEnvironment, .applicationUpdate, .unavailable] {
            #expect(OperationCommandScope.resolve(focusedScope: scope, workspaceActive: false, hasSheet: false) == scope)
            #expect(OperationCommandScope.resolve(focusedScope: scope, workspaceActive: false, hasSheet: true) == .unavailable)
        }
        #expect(OperationCommandScope.resolve(focusedScope: nil, workspaceActive: true, hasSheet: false) == .workspace)
        #expect(OperationCommandScope.resolve(focusedScope: nil, workspaceActive: true, hasSheet: true) == .unavailable)
        #expect(OperationCommandScope.resolve(focusedScope: nil, workspaceActive: false, hasSheet: false) == .unavailable)
    }

    @Test("overview actions follow the selected plan and offer repair for blocking configuration")
    func overviewPlanActions() throws {
        let fixture = makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let model = fixture.model
        model.selection = .overview
        let other = AutomationPlan.lightRoutine
        model.configuration.plans.append(other)
        model.selectCurrentPlan(fixture.plan.id)
        func selected() throws -> DashboardPlanSummary {
            try #require(model.dashboardSnapshot(at: Date()).focusedPlan)
        }
        func actions() throws -> DashboardPlanSummary.Actions {
            try selected().actions(using: WorkspaceRunControlState(model: model))
        }
        #expect(try actions() == .run(enabled: true, resume: nil))
        var state = ExecutionState().forGameDays(of: model.configuration.clients, at: Date())
        let round = state.startRound(for: fixture.plan.id, at: Date())
        state.record(.init(status: .unconfirmed, reason: .interruptedBattle), for: fixture.step.key)
        try ExecutionStateStore(directories: model.directories).save(state)
        model.reloadActivityHistory()
        let target = PlanResumeTarget(planID: fixture.plan.id, roundID: round.id)
        #expect(try actions() == .run(enabled: true, resume: target))
        #expect(model.resumeTarget == target)
        model.selectCurrentPlan(other.id)
        #expect(try selected().id == other.id)
        #expect(try actions() == .run(enabled: true, resume: nil))
        #expect(model.resumeTarget == nil)
        let previousSelection = try selected()
        model.selectCurrentPlan(fixture.plan.id)
        #expect(previousSelection.actions(using: WorkspaceRunControlState(model: model)) == .run(enabled: false, resume: nil))
        let previousRound = try selected()
        let nextRound = state.startRound(for: fixture.plan.id, at: Date())
        state.record(.init(status: .unconfirmed, reason: .interruptedBattle), for: fixture.step.key)
        try ExecutionStateStore(directories: model.directories).save(state)
        model.reloadActivityHistory()
        #expect(model.resumeTarget == .init(planID: fixture.plan.id, roundID: nextRound.id))
        #expect(previousRound.actions(using: WorkspaceRunControlState(model: model)) == .run(enabled: true, resume: nil))
        model.configuration.cliPath = fixture.root.appending(path: "missing-maa").path
        #expect(try actions() == .checkConfiguration)
        #expect(!model.canStartSelectedPlan)
    }

    @Test("overview uses in-page controls throughout a background workflow and cleanup")
    func overviewOmitsToolbarDuringBackgroundRun() throws {
        let fixture = makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let model = fixture.model
        model.selection = .overview
        let chrome = WorkspaceChromeController()
        let lock = try ProcessLock(url: model.directories.lock)
        let identity = WorkflowRunIdentity(runID: UUID(), planID: fixture.plan.id, lockID: lock.identity)
        let control = WorkflowRunControl(directories: model.directories)
        try control.activate(identity)
        defer { control.finish(identity); withExtendedLifetime(lock) {} }
        model.reloadActivityHistory()
        chrome.setRunControls(model: model)
        #expect(WorkspaceRunControlState(model: model).canStop)
        #expect(!WorkspaceRunControlState(model: model).canResume)
        #expect(!chrome.itemIdentifiers.contains(WorkspaceChromeController.runID))
        #expect(!chrome.itemIdentifiers.contains(WorkspaceChromeController.resumeID))
        #expect(!chrome.itemIdentifiers.contains(WorkspaceChromeController.stopID))
        model.cancelRun()
        chrome.setRunControls(model: model)
        #expect(model.isCancellingRun)
        #expect(control.isStopRequested(for: identity))
        #expect(!chrome.itemIdentifiers.contains(WorkspaceChromeController.stopID))
    }

    @Test("overview maintenance and cancellation never add a toolbar stop button")
    func overviewMaintenanceOmitsToolbarControls() async throws {
        let fixture = makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let model = fixture.model
        model.selection = .overview
        let chrome = WorkspaceChromeController()
        model.hotUpdate()
        chrome.setRunControls(model: model)
        let showsStop = chrome.itemIdentifiers.contains(WorkspaceChromeController.stopID)
        model.cancelRun()
        chrome.setRunControls(model: model)
        #expect(!showsStop)
        #expect(!chrome.itemIdentifiers.contains(WorkspaceChromeController.runID))
        #expect(!chrome.itemIdentifiers.contains(WorkspaceChromeController.stopID))
        for _ in 0..<500 where model.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!model.isWorkflowRunning)
    }

    @Test("play starts fresh, resume keeps its displayed round and history has no run commands")
    func continuationHelpMatchesAcrossPages() throws {
        let fixture = makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let model = fixture.model
        model.configuration.plans[0].award.enabled = true
        var state = ExecutionState(dateKey: ExecutionStateStore.todayKey)
        let round = state.startRound(for: fixture.plan.id, at: Date())
        state.record(.init(status: .unconfirmed, reason: .interruptedBattle), for: fixture.step.key)
        try ExecutionStateStore(directories: model.directories).save(state)
        model.reloadActivityHistory()
        model.selection = .plan(fixture.plan.id)
        let settings = WorkspaceRunControlState(model: model)
        #expect(model.resumeTarget == .init(planID: fixture.plan.id, roundID: round.id))
        model.selection = .activity
        model.activitySelection = .plan(fixture.plan.id)
        let today = WorkspaceRunControlState(model: model)
        #expect(settings.canStart)
        #expect(settings.canResume)
        #expect(!today.canResume)
        #expect(!today.canStart)
        #expect(today.presentation == .hidden)
        #expect(!model.canStartSelectedPlan)
        #expect(settings.startHelp.hasPrefix("开始"))
        #expect(settings.resumeHelp.contains("1 个账号剩余 2 项任务，其中 1 项作战待确认"))
        #expect(settings.resumeHelp.contains("只使用现有理智"))

        model.selection = .overview
        let overview = WorkspaceRunControlState(model: model)
        #expect(overview.presentation == .plan)
        #expect(overview.startHelp == settings.startHelp)
        #expect(overview.resumeHelp == settings.resumeHelp)
        #expect(model.dashboardSnapshot(at: Date()).focusedPlan?.scope.hasSuffix("上轮剩余 2 项任务，其中 1 项作战待确认") == true)
        #expect(overview.resumeTarget == settings.resumeTarget)
        let overviewChrome = WorkspaceChromeController()
        overviewChrome.setRunControls(model: model)
        #expect(!overviewChrome.itemIdentifiers.contains(WorkspaceChromeController.resumeID))
        model.selection = .plan(fixture.plan.id)
        let (window, chrome, group) = try makeHost(model)
        defer { window.contentViewController = nil }
        let resume = try #require(chrome.toolbar.items.first { $0.itemIdentifier == WorkspaceChromeController.resumeID })
        #expect(resume.isEnabled && resume.isBordered)
        #expect(!group.subitems.contains { $0 === resume })
        #expect(resume.toolTip?.contains(fixture.plan.displayName) == true)
        // A scheduled start can replace the displayed round before the toolbar receives its click.
        let newer = state.startRound(for: fixture.plan.id, at: Date())
        try ExecutionStateStore(directories: model.directories).save(state)
        #expect(NSApp.sendAction(try #require(resume.action), to: resume.target, from: resume))
        #expect(model.executionState.currentRound(for: fixture.plan.id)?.id == newer.id)
        #expect(model.fightRecoveryDestination == nil)
        #expect(!model.isWorkflowRunning)
    }

    @Test("start explains only effective fight limits and resume counts only unfinished accounts")
    func runHelpUsesEffectiveScope() throws {
        let fixture = makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let model = fixture.model
        let second = ClientConfiguration(name: "客户端乙", kind: .yoStarEN,
            appPath: fixture.root.appending(path: "Second.app").path, address: "127.0.0.1:61395",
            profileName: "toolbar-second", bundleIdentifier: "dev.automaa.tests.second",
            accounts: [AccountConfiguration(name: "账号乙")])
        model.configuration.clients.append(second)
        var plan = fixture.plan
        plan.award.enabled = true
        plan.fight.times = 4
        plan.fight.medicine = 1
        plan.fight.stone = 0
        model.configuration.plans[0] = plan
        func controls() -> WorkspaceRunControlState { .init(model: model) }
        #expect(controls().startHelp.contains("全部 2 个账号"))
        #expect(controls().startHelp.contains("重新计算作战次数、理智药额度。"))
        #expect(!controls().startHelp.contains("源石"))
        #expect(!controls().canResume)

        var state = ExecutionState().forGameDays(of: model.configuration.clients, at: Date())
        state.startRound(for: plan.id, at: Date())
        for client in model.configuration.clients {
            for task in plan.enabledTasks where client.id == second.id || task == .fight {
                let step = WorkflowStep(planID: plan.id, clientID: client.id, accountID: client.accounts[0].id, task: task)
                state.completedSteps.insert(step.key)
            }
        }
        try ExecutionStateStore(directories: model.directories).save(state)
        model.reloadActivityHistory()
        #expect(controls().resumeHelp.contains("1 个账号剩余 1 项任务"))
        #expect(!controls().resumeHelp.contains("理智"))

        plan.fight.stone = 1
        plan.fight.medicineExpireDays = 2
        #expect(plan.fight.newRoundGuidance.contains("源石额度"))
        #expect(plan.fight.newRoundGuidance.contains("临期理智药"))
        plan.fight.usesCustomSettings = false
        #expect(plan.fight.newRoundGuidance.isEmpty)
        plan.fight.usesCustomSettings = true
        plan.fight.enabled = false
        #expect(plan.fight.newRoundGuidance.isEmpty)
    }

    @Test("play starts immediately even when the last fight still needs a choice", arguments: [false, true])
    func playStartsDespiteUncertainFight(expired: Bool) async throws {
        let fixture = makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let model = fixture.model
        let date = Date().addingTimeInterval(expired ? -86_400 : 0)
        var state = ExecutionState().forGameDays(of: model.configuration.clients, at: date)
        let round = state.startRound(for: fixture.plan.id, at: date)
        state.record(.init(status: .unconfirmed, reason: .interruptedBattle), for: fixture.step.key, at: date)
        try ExecutionStateStore(directories: model.directories).save(state)
        model.reloadActivityHistory()
        #expect(model.resumeTarget?.roundID == (expired ? nil : round.id))
        #expect(model.canStartSelectedPlan)
        model.runSelectedPlan()
        #expect(model.isRunning)
        #expect(model.fightRecoveryDestination == nil)
        model.cancelRun()
        for _ in 0..<500 where model.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!model.isRunning)
    }

    @Test("continue only asks when all remaining work could repeat an earlier battle")
    func choiceAfterSafeWork() throws {
        let fixture = makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let model = fixture.model
        model.configuration.plans[0].fight.usesCustomSettings = true
        model.configuration.plans[0].fight.times = 8
        var state = ExecutionState(dateKey: ExecutionStateStore.todayKey)
        state.startRound(for: fixture.plan.id, at: Date())
        var result = FightResult(status: .unconfirmed, stage: "1-7", times: 6, reason: .interruptedBattle, kind: .regular)
        result.interruptedBatchSize = 1
        for finished in [6, 7] {
            result.times = finished
            var phase = FightProgress(regularStage: "1-7")
            phase.regular = result
            state.fightProgress = [fixture.step.key: phase]
            state.record(result, for: fixture.step.key)
            try ExecutionStateStore(directories: model.directories).save(state)
            model.reloadActivityHistory()
            let progress = model.continuation(for: fixture.plan.id)
            #expect(progress.retryDecisionItems.count == 1)
            #expect(progress.needsChoiceToContinue == (finished == 7))
        }
        model.configuration.plans[0].stepOrder = [.fight, .recruit]
        model.configuration.plans[0].recruit.enabled = true
        #expect(!model.continuation(for: fixture.plan.id).needsChoiceToContinue)
    }

    @Test("a bounded interrupted batch can be omitted directly from the play decision without launching")
    func omitFromSupplement() throws {
        let fixture = makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let model = fixture.model
        model.configuration.plans[0].fight.usesCustomSettings = true
        model.configuration.plans[0].fight.times = 5
        var state = ExecutionState(dateKey: ExecutionStateStore.todayKey)
        let round = state.startRound(for: fixture.plan.id, at: Date())
        let result = FightResult(status: .unconfirmed, stage: "1-7", times: 3, reason: .interruptedBattle, kind: .regular)
        var phase = FightProgress(regularStage: "1-7")
        phase.regular = result
        state.fightProgress = [fixture.step.key: phase]
        state.record(result, for: fixture.step.key)
        try ExecutionStateStore(directories: model.directories).save(state)
        model.reloadActivityHistory()
        #expect(model.resumeTarget == .init(planID: fixture.plan.id, roundID: round.id))
        #expect(WorkspaceRunControlState(model: model).startLabel.hasPrefix("开始"))
        model.resume(try #require(model.resumeTarget))
        guard case let .supplement(review) = model.fightRecoveryDestination else {
            Issue.record("数量不明的作战应在启动前选择")
            return
        }
        let item = try #require(review.items.first)
        #expect(review.roundID == round.id)
        #expect(item.fightSummary == "1-7 · 已记录 3 次")
        #expect(!model.isWorkflowRunning)
        model.omitFromRetryReview(item, review: review)
        #expect(model.fightRecoveryDestination == nil)
        #expect(model.continuation(for: fixture.plan.id).manuallyHandled == 1)
        #expect(model.canStartSelectedPlan && model.resumeTarget == nil)
        #expect(!model.isWorkflowRunning)
        model.runPlan(fixture.plan.id, request: .resume(roundID: round.id), decision: review, includedSteps: [fixture.step])
        #expect(!model.isWorkflowRunning)
    }

    @Test("native stop and play retain their icons and actual positions through running, cancelling and completion")
    func completionDoesNotMoveTheRunControls() throws {
        let fixture = makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let model = fixture.model
        let (window, chrome, group) = try makeHost(model)
        defer { window.contentViewController = nil }
        let initialFrames = try frames(window, group)
        let images = try group.subitems.map { try #require($0.image) }
        let windowFrame = window.frame
        let stop = try #require(group.subitems.first)
        let play = try #require(group.subitems.last)
        #expect(group.subitems.count == 2)
        #expect(!stop.isEnabled)
        #expect(play.isEnabled)
        try expectFixedControls(group, stop: stop, play: play, window: window, frames: initialFrames, images: images)

        var other = fixture.plan
        other.id = UUID()
        other.name = "当前正在查看的另一个名称很长的方案"
        model.configuration.plans.append(other)
        model.selection = .plan(other.id)
        var lock: ProcessLock? = try ProcessLock(url: model.directories.lock)
        let identity = WorkflowRunIdentity(runID: UUID(), planID: fixture.plan.id,
                                          lockID: try #require(lock).identity)
        let control = WorkflowRunControl(directories: model.directories)
        try control.activate(identity)
        defer { control.finish(identity); lock = nil }
        for progress in [0.0, 0.5, 1.0] {
            try HistoryStore(directories: model.directories).append(.init(level: .info, message: "正在处理任务",
                runID: identity.runID, phase: .runningTask, progress: progress, planID: fixture.plan.id))
            model.reloadActivityHistory()
            refresh(chrome, model: model, window: window)
            #expect(stop.isEnabled)
            #expect(!play.isEnabled)
            #expect(stop.toolTip?.contains(fixture.plan.name) == true)
            try expectFixedControls(group, stop: stop, play: play, window: window, frames: initialFrames, images: images)
        }

        group.selectedIndex = 0
        let action = try #require(group.action)
        let sent = NSApp.sendAction(action, to: group.target, from: group)
        #expect(sent)
        #expect(control.isStopRequested(for: identity))
        #expect(model.isCancellingRun)
        refresh(chrome, model: model, window: window)
        #expect(!stop.isEnabled)
        #expect(!play.isEnabled)
        try expectFixedControls(group, stop: stop, play: play, window: window, frames: initialFrames, images: images)

        control.finish(identity)
        lock = nil
        var state = ExecutionState(dateKey: ExecutionStateStore.todayKey)
        state.record(.init(status: .completed, stage: "1-7", times: 1), for: fixture.step.key)
        try ExecutionStateStore(directories: model.directories).save(state)
        model.selection = .plan(fixture.plan.id)
        model.reloadActivityHistory()
        refresh(chrome, model: model, window: window)
        #expect(model.continuation(for: fixture.plan.id).pending == 0)
        #expect(!stop.isEnabled)
        #expect(play.isEnabled)
        #expect(play.toolTip?.contains("所有已启用的任务") == true)
        try expectFixedControls(group, stop: stop, play: play, window: window, frames: initialFrames, images: images)
        #expect(window.frame == windowFrame)
    }

    @Test("attention and configuration errors keep native play while unrelated idle pages omit run controls")
    func attentionAndMissingContextDoNotReplaceButtons() throws {
        let fixture = makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let model = fixture.model
        let (window, chrome, group) = try makeHost(model)
        defer { window.contentViewController = nil }
        let initialFrames = try frames(window, group)
        let images = try group.subitems.map { try #require($0.image) }
        let stop = try #require(group.subitems.first)
        let play = try #require(group.subitems.last)
        let action = try #require(group.action)

        var state = ExecutionState(dateKey: ExecutionStateStore.todayKey)
        state.record(.init(status: .unconfirmed, reason: .interruptedBattle), for: fixture.step.key)
        try ExecutionStateStore(directories: model.directories).save(state)
        model.reloadActivityHistory()
        refresh(chrome, model: model, window: window)
        #expect(play.isEnabled)
        #expect(model.canStartSelectedPlan)
        #expect(model.resumeTarget == nil)
        try expectFixedControls(group, stop: stop, play: play, window: window, frames: initialFrames, images: images)

        model.configuration.cliPath = fixture.root.appending(path: "missing-maa").path
        #expect(model.planRunState(planID: fixture.plan.id) == .configurationIncomplete)
        refresh(chrome, model: model, window: window)
        #expect(!play.isEnabled)
        #expect(play.toolTip?.contains("检查配置") == true)
        try expectFixedControls(group, stop: stop, play: play, window: window, frames: initialFrames, images: images)
        group.selectedIndex = 1
        _ = NSApp.sendAction(action, to: group.target, from: group)
        #expect(model.readinessRequest == nil)

        model.activitySelection = .session("historical-record")
        model.selection = .overview
        refresh(chrome, model: model, window: window)
        #expect(!chrome.toolbar.items.contains { $0 === group })
        #expect(!WorkspaceRunControlState(model: model).canResume)
        for selection: SidebarSelection in [.clients, .activity] {
            model.selection = selection
            refresh(chrome, model: model, window: window)
            #expect(!chrome.toolbar.items.contains { $0.itemIdentifier == WorkspaceChromeController.runID })
            #expect(!chrome.toolbar.items.contains { $0.itemIdentifier == WorkspaceChromeController.stopID })
        }
        model.selection = .plan(fixture.plan.id)
        refresh(chrome, model: model, window: window)
        #expect(chrome.toolbar.items.contains { $0 === group })
        try expectFixedControls(group, stop: stop, play: play, window: window, frames: initialFrames, images: images)
        #expect(!model.isWorkflowRunning)
    }

    @Test("unrelated pages show only a stop control during real activity without moving their own actions")
    func unrelatedPagesUseAnIndependentStopControl() throws {
        let fixture = makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let model = fixture.model
        let (window, chrome, group) = try makeHost(model)
        defer { window.contentViewController = nil }
        model.selection = .clients
        chrome.setPage(title: "客户端与账号", actions: [.init(id: "add", title: "添加客户端", symbol: "plus")])
        refresh(chrome, model: model, window: window)
        let add = try #require(actionElement("添加客户端", in: window))
        let initial = add.accessibilityFrame()
        #expect(!chrome.toolbar.items.contains { $0 === group })
        #expect(!chrome.toolbar.items.contains { $0.itemIdentifier == WorkspaceChromeController.stopID })

        var lock: ProcessLock? = try ProcessLock(url: model.directories.lock)
        let identity = WorkflowRunIdentity(runID: UUID(), planID: fixture.plan.id,
                                          lockID: try #require(lock).identity)
        let control = WorkflowRunControl(directories: model.directories)
        try control.activate(identity)
        defer { control.finish(identity); lock = nil }
        try HistoryStore(directories: model.directories).append(.init(level: .info, message: "正在处理任务",
            runID: identity.runID, phase: .runningTask, planID: fixture.plan.id))
        model.reloadActivityHistory()
        refresh(chrome, model: model, window: window)
        let stop = try #require(chrome.toolbar.items.first { $0.itemIdentifier == WorkspaceChromeController.stopID })
        let image = try #require(stop.image)
        let stopFrame = try #require(actionElement(stop.label, in: window)).accessibilityFrame()
        #expect(stop.isEnabled)
        #expect(stop.toolTip?.contains(fixture.plan.name) == true)
        #expect(!chrome.toolbar.items.contains { $0 === group })
        model.selection = .activity
        model.activitySelection = .plan(fixture.plan.id)
        refresh(chrome, model: model, window: window)
        #expect(chrome.toolbar.items.contains { $0 === stop })
        #expect(!chrome.toolbar.items.contains { $0 === group })
        #expect(stop.isEnabled)

        model.activitySelection = .session("historical-record")
        refresh(chrome, model: model, window: window)
        #expect(chrome.toolbar.items.contains { $0 === stop })
        #expect(!chrome.toolbar.items.contains { $0 === group })
        model.selection = .clients
        refresh(chrome, model: model, window: window)
        #expect(add.accessibilityFrame() == initial)
        #expect(!chrome.toolbar.items.contains { $0.label == "运行方案" })

        let action = try #require(stop.action)
        #expect(NSApp.sendAction(action, to: stop.target, from: stop))
        #expect(control.isStopRequested(for: identity))
        refresh(chrome, model: model, window: window)
        #expect(chrome.toolbar.items.contains { $0 === stop })
        #expect(stop.image === image)
        #expect(!stop.isEnabled)
        #expect(try #require(actionElement(stop.label, in: window)).accessibilityFrame() == stopFrame)
        #expect(add.accessibilityFrame() == initial)

        control.finish(identity)
        lock = nil
        model.reloadActivityHistory()
        refresh(chrome, model: model, window: window)
        #expect(!chrome.toolbar.items.contains { $0 === stop })
        #expect(add.accessibilityFrame() == initial)
    }

    @Test("history puts the active stop before the log switcher and omits play")
    func historyStopPrecedesLogModes() throws {
        let fixture = makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let model = fixture.model
        let lock = try ProcessLock(url: model.directories.lock)
        defer { withExtendedLifetime(lock) {} }
        model.reloadActivityHistory()
        model.selection = .activity
        model.activitySelection = .session("historical-record")

        let chrome = WorkspaceChromeController()
        chrome.setRunControls(model: model)
        let detail = WorkspaceDetailSplitController(chrome: chrome, content: AnyView(Text("记录")), detail: AnyView(Text("日志")))
        chrome.setDetailSplit(detail.splitView)
        chrome.setPage(title: "运行记录", actions: [], modes: .init(options: [
            .init(title: "运行结果", symbol: "checklist", help: "查看结果"),
            .init(title: "完整日志", symbol: "list.bullet.rectangle", help: "查看日志")
        ], selectedIndex: 1, select: { _ in }))

        let ids = chrome.itemIdentifiers
        let stop = try #require(ids.firstIndex(of: WorkspaceChromeController.stopID))
        let modes = try #require(ids.firstIndex(of: WorkspaceChromeController.detailID))
        #expect(stop < modes)
        #expect(!ids.contains(WorkspaceChromeController.runID))
    }

    @Test("only the MAA environment may cancel maintenance and game controls remain unavailable during cleanup")
    func maintenanceUsesTheSameButtons() async throws {
        let fixture = makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let model = fixture.model
        let (window, chrome, group) = try makeHost(model)
        defer { window.contentViewController = nil }
        let initialFrames = try frames(window, group)
        let images = try group.subitems.map { try #require($0.image) }
        let stop = try #require(group.subitems.first)
        let play = try #require(group.subitems.last)

        model.hotUpdate()
        #expect(model.isWorkflowRunning)
        #expect(model.activePlanID == nil)
        refresh(chrome, model: model, window: window)
        #expect(!stop.isEnabled)
        #expect(!play.isEnabled)
        #expect(stop.toolTip?.contains("MAA 环境设置") == true)
        try expectFixedControls(group, stop: stop, play: play, window: window, frames: initialFrames, images: images)
        group.selectedIndex = 0
        let action = try #require(group.action)
        let sent = NSApp.sendAction(action, to: group.target, from: group)
        #expect(sent)
        #expect(!model.isCancellingRun)
        #expect(!OperationCommandScope.workspace.canCancel(in: model))
        OperationCommandScope.workspace.cancel(in: model)
        OperationCommandScope.applicationUpdate.cancel(in: model)
        OperationCommandScope.unavailable.cancel(in: model)
        #expect(!model.isCancellingRun)
        model.selection = .activity
        model.activitySelection = .session("history")
        refresh(chrome, model: model, window: window)
        #expect(!chrome.itemIdentifiers.contains(WorkspaceChromeController.stopID))
        model.selection = .plan(fixture.plan.id)
        #expect(OperationCommandScope.maaEnvironment.canCancel(in: model))
        OperationCommandScope.maaEnvironment.cancel(in: model)
        #expect(model.isCancellingRun)
        #expect(!OperationCommandScope.maaEnvironment.canCancel(in: model))
        refresh(chrome, model: model, window: window)
        #expect(!stop.isEnabled)
        #expect(!play.isEnabled)
        try expectFixedControls(group, stop: stop, play: play, window: window, frames: initialFrames, images: images)

        // Cancel before yielding so maintenance cannot invoke an executable or resource probe.
        for _ in 0..<500 where model.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!model.isWorkflowRunning)
        refresh(chrome, model: model, window: window)
        try expectFixedControls(group, stop: stop, play: play, window: window, frames: initialFrames, images: images)
    }

    private struct Fixture {
        let root: URL
        let model: AppModel
        let plan: AutomationPlan
        let step: WorkflowStep
    }

    private func makeFixture() -> Fixture {
        let root = FileManager.default.temporaryDirectory.appending(path: "automaa-toolbar-run-\(UUID())")
        let model = AppModel(directories: AppDirectories(root: root),
            launchAgentsDirectory: root.appending(path: "LaunchAgents"), managesSystemLaunchAgents: false,
            checksForUpdatesAutomatically: false, allowsAutomaticMAAMaintenance: false,
            runnerExecutableURL: URL(filePath: "/usr/bin/true"), resourceProbeExecutable: URL(filePath: "/usr/bin/true"))
        let account = AccountConfiguration(name: "演示账号")
        let client = ClientConfiguration(name: "演示客户端", kind: .yoStarJP,
            appPath: root.appending(path: "Fixture.app").path, address: "127.0.0.1:61394",
            profileName: "toolbar-fixture", bundleIdentifier: "dev.automaa.tests.toolbar", accounts: [account])
        var plan = AutomationPlan.lightRoutine
        plan.name = "演示日常"
        plan.fight.enabled = true
        plan.recruit.enabled = false
        plan.infrast.enabled = false
        plan.mall.enabled = false
        plan.award.enabled = false
        model.configuration = AppConfiguration(cliPath: "/usr/bin/true", clients: [client], plans: [plan])
        model.selection = .plan(plan.id)
        return Fixture(root: root, model: model, plan: plan,
            step: WorkflowStep(planID: plan.id, clientID: client.id, accountID: account.id, task: .fight))
    }

    private func makeHost(_ model: AppModel) throws -> (NSWindow, WorkspaceChromeController, NSToolbarItemGroup) {
        _ = NSApplication.shared
        let chrome = WorkspaceChromeController()
        let root = WorkspaceSplitController(chrome: chrome,
            sidebar: AnyView(Text("导航").frame(maxWidth: .infinity, minHeight: 680, maxHeight: .infinity)),
            content: AnyView(Text("正文").frame(minWidth: 680, maxWidth: .infinity, minHeight: 680, maxHeight: .infinity)))
        chrome.setPage(title: "演示日常", actions: [])
        chrome.setRunControls(model: model)
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 1180, height: 780),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        window.contentViewController = root
        chrome.attach(to: window, splitController: root)
        refresh(chrome, model: model, window: window)
        let group = try #require(chrome.toolbar.items.first { $0.itemIdentifier == WorkspaceChromeController.runID }
            as? NSToolbarItemGroup)
        return (window, chrome, group)
    }

    private func refresh(_ chrome: WorkspaceChromeController, model: AppModel, window: NSWindow) {
        chrome.setRunControls(model: model)
        window.contentView?.superview?.layoutSubtreeIfNeeded()
    }

    private func expectFixedControls(_ group: NSToolbarItemGroup, stop: NSToolbarItem, play: NSToolbarItem,
                                     window: NSWindow, frames initial: [NSRect], images: [NSImage]) throws {
        #expect(group.subitems.count == 2)
        #expect(group.subitems[0] === stop)
        #expect(group.subitems[1] === play)
        #expect(stop.image === images[0])
        #expect(play.image === images[1])
        #expect(stop.label.contains("安全停止"))
        #expect(play.label == play.toolTip?.components(separatedBy: "\n").first)
        #expect(try frames(window, group) == initial)
    }

    private func frames(_ window: NSWindow, _ group: NSToolbarItemGroup) throws -> [NSRect] {
        let result = try group.subitems.map { item in
            try #require(actionElement(item.label, in: window)).accessibilityFrame()
        }
        #expect(result.allSatisfy { $0.width > 0 && $0.height > 0 })
        #expect(result[0].maxX <= result[1].minX)
        return result
    }

    private func actionElement(_ label: String, in element: any NSAccessibilityProtocol) -> (any NSAccessibilityProtocol)? {
        if element.accessibilityLabel() == label { return element }
        for child in element.accessibilityChildren() ?? [] {
            if let child = child as? any NSAccessibilityProtocol,
               let match = actionElement(label, in: child) { return match }
        }
        return nil
    }
}
