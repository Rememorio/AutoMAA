import AutoMAAKit
import Combine
import Foundation
import PDFKit
import SwiftUI
import Testing
@testable import AutoMAA

@Suite("Activity workspace")
struct ActivityWorkspaceTests {
    enum ReaderChoice: CaseIterable { case paused, otherRecord, otherPage, filtered, navigating, maintenance }

    @Test("archiving a run respects the visible page, reader's selection, filters and explicit navigation", arguments: ReaderChoice.allCases)
    @MainActor
    func archiveRespectsReader(_ choice: ReaderChoice) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeModel(root: root)
        let plan = model.configuration.plans[0].id, run = UUID(), other = UUID()
        let history = HistoryStore(directories: model.directories)
        try history.append(.init(timestamp: .now.addingTimeInterval(-60), level: .success, message: "较早记录",
                             runID: other, phase: .completed, planID: plan))
        var lock: ProcessLock? = try ProcessLock(url: model.directories.lock)
        #expect(lock != nil)
        let maintenance = choice == .maintenance
        try history.append(.init(level: .info, message: "开始", runID: run,
                             phase: maintenance ? .updating : .runningTask, planID: maintenance ? nil : plan))
        model.reloadActivityHistory()
        model.showCurrentActivity()
        switch choice {
        case .paused: model.activityFollowsLatest = false
        case .otherRecord: model.activitySelection = .session("run-" + other.uuidString.lowercased())
        case .otherPage: model.selection = .overview
        case .filtered: model.activityFilter = .failed
        case .navigating: model.showActivity(runID: run)
        case .maintenance: break
        }
        let page = model.selection, record = model.activitySelection, follows = model.activityFollowsLatest
        let navigation = model.activityNavigationRequest
        lock = nil
        model.reloadActivityHistory()
        #expect(model.selection == page && model.activitySelection == record)
        #expect(model.activityRecordSection == .results && model.activityFollowsLatest == follows)
        #expect(model.activityNavigationRequest == navigation)
    }

    @Test("a followed live run stays on its own full log when its list row moves into history", arguments: [false, true])
    @MainActor
    func archiveFollowedLiveRun(replacement: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeModel(root: root)
        let plan = model.configuration.plans[0].id
        let history = HistoryStore(directories: model.directories)
        let control = WorkflowRunControl(directories: model.directories)
        var lock: ProcessLock? = try ProcessLock(url: model.directories.lock)
        let identity = WorkflowRunIdentity(runID: UUID(), planID: plan, lockID: try #require(lock).identity)
        try control.activate(identity)
        try history.append(.init(level: .info, message: "正在执行基建", runID: identity.runID, phase: .runningTask, planID: plan))
        model.reloadActivityHistory()
        model.showCurrentActivity()

        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: WorkspaceLayout.defaultSize),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentViewController = NSHostingController(rootView: ActivityView().environmentObject(model))
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentViewController = nil; window.close() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.activitySelection == .plan(plan))
        #expect(model.activityFollowsLatest && model.activityRecordSection == .results)
        try history.append(.init(level: .success, message: "流程已结束", runID: identity.runID, phase: .completed, planID: plan))
        try history.append(.init(timestamp: .now.addingTimeInterval(5), level: .success, message: "另一轮的记录",
                             runID: UUID(), phase: .completed, planID: plan))
        control.finish(identity)
        lock = nil
        if replacement {
            lock = try ProcessLock(url: model.directories.lock)
            try control.activate(.init(runID: UUID(), planID: plan, lockID: try #require(lock).identity))
        }
        model.reloadActivityHistory()
        let archived = ActivityWorkspaceSelection.session("run-" + identity.runID.uuidString.lowercased())
        #expect(model.activitySelection == archived && model.activityRecordSection == .process && model.activityFollowsLatest)
        try await Task.sleep(for: .milliseconds(180))
        #expect(model.activitySelection == archived && model.activityRecordSection == .process && model.activityFollowsLatest)
        withExtendedLifetime(lock) {}
    }

    @Test("live and historical logs keep the reader's place until follow is explicitly enabled", .serialized, arguments: [false, true])
    @MainActor
    func logViewportFollowsLatest(live: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeModel(root: root)
        let run = UUID()
        var entries = (0..<64).map { LogEntry(level: .info, message: "日志 \($0)", runID: run) }
        let navigation = ActivityNavigationRequest(sessionID: "example", entryID: entries[16].id)
        func content() -> HostedLog {
            let session = ActivitySession(id: navigation.sessionID, runID: run, entries: entries)
            return HostedLog(model: model, session: session, navigation: navigation, live: live)
        }

        _ = NSApplication.shared
        let size = CGSize(width: 480, height: 320)
        let window = NSWindow(contentRect: .init(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: true)
        let host = NSHostingController(rootView: content())
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentViewController = host
        window.setContentSize(size)
        window.animationBehavior = .none
        window.orderFrontRegardless()
        defer { window.orderOut(nil); window.contentViewController = nil; window.close() }

        func scrollView(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            return view.subviews.lazy.compactMap { scrollView(in: $0) }.first
        }
        var userScrolls = 0
        func waitFor(_ expectation: String, sourceLocation: SourceLocation = #_sourceLocation,
                     _ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(20)
            repeat {
                host.view.layoutSubtreeIfNeeded()
                if condition() { return }
                try await Task.sleep(for: .milliseconds(20))
            } while ContinuousClock.now < deadline
            let viewport = scrollView(in: host.view)
            let state = "visible=\(String(describing: viewport?.documentVisibleRect)), document=\(String(describing: viewport?.documentView?.bounds)), follow=\(model.activityFollowsLatest), userScrolls=\(userScrolls)"
            try #require(condition(), "\(expectation); \(state)", sourceLocation: sourceLocation)
        }

        try await waitFor("the log has a scrollable document") {
            guard let scroll = scrollView(in: host.view), let document = scroll.documentView else { return false }
            return scroll.documentVisibleRect.height > 0 && document.bounds.height > scroll.documentVisibleRect.height * 2
        }
        let scroll = try #require(scrollView(in: host.view))
        let document = try #require(scroll.documentView)
        func distanceToEnd() -> CGFloat {
            let visible = scroll.documentVisibleRect
            return document.isFlipped ? document.bounds.maxY - visible.maxY : visible.minY - document.bounds.minY
        }
        func distanceFromStart() -> CGFloat {
            let visible = scroll.documentVisibleRect
            return document.isFlipped ? visible.minY - document.bounds.minY : document.bounds.maxY - visible.maxY
        }
        func waitForSettledViewport(_ expectation: String, sourceLocation: SourceLocation = #_sourceLocation,
                                    _ condition: () -> Bool) async throws {
            var previousVisible = CGRect.null, previousHeight: CGFloat = 0
            var lastChange = ContinuousClock.now
            try await waitFor(expectation, sourceLocation: sourceLocation) {
                let visible = scroll.documentVisibleRect, height = document.bounds.height
                if previousVisible != visible || previousHeight != height {
                    previousVisible = visible
                    previousHeight = height
                    lastChange = .now
                }
                return condition() && lastChange.duration(to: .now) >= .milliseconds(150)
            }
        }
        try await waitFor("the requested task is in the middle of the log") {
            distanceFromStart() > 0 && distanceToEnd() > scroll.documentVisibleRect.height
        }
        model.activityFollowsLatest = true
        try await waitForSettledViewport("enabling follow settles on the last row") { distanceToEnd() <= 16 }
        let initialHeight = document.bounds.height
        entries[entries.count - 1].message += String(repeating: "\n新增诊断信息", count: 18)
        host.rootView = content()
        try await waitForSettledViewport("follow stays at the end when the existing last row grows") {
            document.bounds.height > initialHeight + 100 && distanceToEnd() <= 16
        }

        let observation = NotificationCenter.default.publisher(for: NSScrollView.didLiveScrollNotification, object: scroll)
            .sink { _ in userScrolls += 1 }
        defer { observation.cancel() }
        // AppKit sends didLiveScroll after a user scroll has changed the clip view's bounds.
        let clip = scroll.contentView
        var firstPage = clip.bounds
        firstPage.origin.y = clip.isFlipped ? clip.documentRect.minY : clip.documentRect.maxY - firstPage.height
        clip.scroll(to: clip.constrainBoundsRect(firstPage).origin)
        scroll.reflectScrolledClipView(clip)
        try #require(abs(distanceFromStart()) <= 1 && distanceToEnd() > 0, "the first page is visible before notification")
        NotificationCenter.default.post(name: NSScrollView.didLiveScrollNotification, object: scroll)
        try await waitForSettledViewport("the reported user scroll pauses follow and stays on the first page") {
            userScrolls > 0 && !model.activityFollowsLatest && abs(distanceFromStart()) <= 1 && distanceToEnd() > 0
        }

        let readingPosition = scroll.documentVisibleRect.minY
        func appendPage() {
            entries += (0..<32).map { LogEntry(level: .info, message: "后续日志 \($0)", runID: run) }
            host.rootView = content()
        }
        let pausedHeight = document.bounds.height
        appendPage()
        try await waitForSettledViewport("the paused log lays out the appended page") {
            document.bounds.height > pausedHeight + scroll.documentVisibleRect.height
        }
        #expect(abs(scroll.documentVisibleRect.minY - readingPosition) <= 1)
        model.activityFollowsLatest = true
        try await waitFor("resuming follow reaches the appended page") { distanceToEnd() <= 16 }
        let followedHeight = document.bounds.height
        appendPage()
        try await waitFor("the following viewport reaches the new last row") {
            document.bounds.height > followedHeight + scroll.documentVisibleRect.height && distanceToEnd() <= 16
        }
    }

    @Test("a history record opens with task outcomes and fight drops visible and diagnostics collapsed")
    @MainActor
    func historyShowsResultsWithoutExpandingAccounts() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeModel(root: root)
        let plan = model.configuration.plans[0], client = model.configuration.clients[0]
        let account = client.accounts[0].id, run = UUID()
        let fight = FightResult(status: .completed, stage: "1-7", times: 2, reason: .timesLimit,
                                totalDrops: "固源岩 × 6、龙门币 × 432", kind: .regular)
        let diagnostic = "diagnostic-output-line"
        let history = HistoryStore(directories: model.directories)
        try history.append(.init(level: .success, message: "理智作战已完成",
            details: Array(repeating: diagnostic, count: 4).joined(separator: "\n"),
            runID: run, phase: .runningTask, planID: plan.id, clientID: client.id,
            accountID: account, task: .fight, fightResult: fight))
        for task in [TaskKind.recruit, .infrast, .mall, .award] {
            try history.append(.init(level: .success, message: task.title + "已完成", runID: run, phase: .runningTask,
                planID: plan.id, clientID: client.id, accountID: account, task: task))
        }
        model.reloadActivityHistory()
        model.selection = .activity
        let session = try #require(ActivityHistory.sessions(from: model.activityEntries).first)
        let content = ActivitySessionContents(session: session, section: model.activityRecordSection)
            .environmentObject(model)
            .disclosureGroupStyle(FullWidthDisclosureStyle())
        for width: CGFloat in [388, 700] {
            let pdf = try renderedPDF(of: content.frame(width: width))
            let rendered = try #require(pdf.string).filter { !$0.isWhitespace }
            #expect(rendered.contains(client.accounts[0].displayName))
            #expect(rendered.contains("1-7×2次"))
            #expect(rendered.contains("固源岩×6") && rendered.contains("×432"))
            #expect(rendered.contains("领取奖励"))
            #expect(rendered.contains("诊断详情"))
            #expect(!rendered.contains(diagnostic))

            let page = try #require(pdf.page(at: 0))
            func bounds(of text: String) throws -> CGRect {
                let match = try #require(pdf.findString(text, withOptions: []).first)
                return match.bounds(for: page)
            }
            let fightTitle = try bounds(of: "理智作战"), stage = try bounds(of: "1-7")
            let firstTask = try bounds(of: "公开招募"), lastTask = try bounds(of: "领取奖励")
            let completed = try bounds(of: "已完成")
            #expect(abs(fightTitle.minX - firstTask.minX) < 2)
            #expect(stage.minX > fightTitle.maxX)
            #expect(completed.minX > lastTask.maxX)
            #expect(abs(firstTask.midY - lastTask.midY) < 2)
            #expect(abs(lastTask.midY - completed.midY) < 2)
            let drop = try bounds(of: "固源岩"), quantity = try bounds(of: "432")
            #expect(abs(drop.midY - quantity.midY) < 2)
        }
    }

    @Test("opening an exception from the selected result keeps history filters and focuses its exact log entry")
    @MainActor
    func inspectExceptionInSelectedHistory() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeModel(root: root)
        let run = UUID(), plan = model.configuration.plans[0]
        let history = HistoryStore(directories: model.directories)
        let exception = LogEntry(level: .warning, message: "招募标签需要查看", runID: run,
                                 phase: .runningTask, planID: plan.id, task: .recruit)
        try history.append(exception)
        try history.append(.init(level: .info, message: "结束", runID: run, phase: .completed, planID: plan.id))
        model.reloadActivityHistory()
        let session = try #require(ActivityHistory.sessions(from: model.activityEntries).first)
        model.selection = .activity
        model.activitySelection = .session(session.id)
        model.activitySearch = "招募"
        model.activityFilter = .attention
        model.activityOnlyWarnings = true
        model.activityFollowsLatest = true

        model.showActivityLog(sessionID: session.id, entryID: exception.id)

        #expect(model.activitySelection == .session(session.id))
        #expect(model.activitySearch == "招募" && model.activityFilter == .attention)
        #expect(model.activityRecordSection == .process && !model.activityOnlyWarnings && !model.activityFollowsLatest)
        #expect(model.activityLogFocus?.entryID == exception.id && model.activityNavigationRequest == nil)
        let firstFocus = try #require(model.activityLogFocus)
        model.activityRecordSection = .results
        model.showActivityLog(sessionID: session.id, entryID: exception.id)
        #expect(model.activityLogFocus?.entryID == exception.id && model.activityLogFocus?.id != firstFocus.id)
    }

    @Test("a task record deep link clears incompatible history filters and preserves plan settings selection")
    @MainActor
    func pendingWorkNavigationReplacesHistoricalSelection() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "automaa-activity-navigation-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeModel(root: root)
        let plan = try #require(model.configuration.plans.last)
        let planID = plan.id
        model.planWorkspaceSelections[planID] = .init(plan: plan)
        model.planWorkspaceSelections[planID]?.showSettings(for: .award)
        model.activitySelection = .session("previous-record")
        model.activitySearch = "保留的搜索"
        model.activityFilter = .failed
        model.activityRecordSection = .process
        model.activityOnlyWarnings = true

        model.showTaskRecord(for: planID, task: .fight)

        #expect(model.selection == .activity)
        #expect(model.planWorkspaceSelections[planID]?.task == .award)
        #expect(model.activitySelection == .task(.init(planID: planID, roundID: nil, task: .fight, focusedStep: nil)))
        #expect(model.activitySearch.isEmpty)
        #expect(model.activityFilter == .all)
        #expect(model.activityNavigationRequest == nil)
    }

    @Test("only the actively executing task opens the live log")
    @MainActor
    func taskStatusChoosesTheOwningRecordOrLiveLog() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "automaa-task-record-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeModel(root: root)
        let plan = model.configuration.plans[0], client = model.configuration.clients[0]
        let accountID = client.accounts[0].id
        var state = ExecutionState(dateKey: ExecutionStateStore.todayKey)
        let round = state.startRound(for: plan.id, at: Date())
        try ExecutionStateStore(directories: model.directories).save(state)
        try withExtendedLifetime(ProcessLock(url: model.directories.lock)) {
            try HistoryStore(directories: model.directories).append(.init(level: .info, message: "正在执行基建",
                runID: UUID(), phase: .runningTask, planID: plan.id, clientID: client.id, accountID: accountID,
                task: .infrast, roundID: round.id))
            model.reloadActivityHistory()
            model.activityOnlyWarnings = true
            model.showTaskLog(for: plan.id, task: .infrast)
            #expect(model.selection == .activity && model.activitySelection == .plan(plan.id))
            #expect(model.activityRecordSection == .process && !model.activityOnlyWarnings)
            #expect(model.activityFollowsLatest)
            let session = try #require(ActivityHistory.sessions(from: model.activityEntries).first)
            let entry = try #require(session.entries.first)
            model.showActivityLog(sessionID: session.id, entryID: entry.id)
            #expect(model.activitySelection == .plan(plan.id) && !model.activityFollowsLatest)
            model.showCurrentActivity()
            #expect(model.activityFollowsLatest && model.activityLogFocus == nil)
            model.showTaskRecord(for: plan.id, task: .fight)
            #expect(model.activitySelection == .task(.init(planID: plan.id, roundID: round.id, task: .fight, focusedStep: nil)))
        }
    }

    @Test("a task status opens the matching account and attempt directly in the full log")
    @MainActor
    func taskLogSelectsExecutionEvidence() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeModel(root: root)
        model.configuration.clients[0].accounts.append(.init(name: "第二个测试账号"))
        let plan = model.configuration.plans[0], client = model.configuration.clients[0]
        let original = UUID(), resume = UUID()
        let now = Date()
        var state = ExecutionState(dateKey: ExecutionStateStore.todayKey)
        let round = state.startRound(for: plan.id, at: now)
        let first = WorkflowStep(planID: plan.id, clientID: client.id, accountID: client.accounts[0].id, task: .recruit)
        let second = WorkflowStep(planID: plan.id, clientID: client.id, accountID: client.accounts[1].id, task: .recruit)
        let history = HistoryStore(directories: model.directories)
        let store = ExecutionStateStore(directories: model.directories)
        func log(_ step: WorkflowStep, run: UUID, level: LogLevel, message: String, after seconds: Int,
                 roundID: UUID) -> LogEntry {
            .init(timestamp: now.addingTimeInterval(TimeInterval(seconds)), level: level, message: message,
                  runID: run, phase: .runningTask, planID: plan.id, clientID: client.id,
                  accountID: step.accountID, task: .recruit, roundID: roundID)
        }
        let failed = log(first, run: original, level: .error, message: "招募失败", after: 0, roundID: round.id)
        let done = log(second, run: original, level: .success, message: "招募完成", after: 1, roundID: round.id)
        try history.append(failed)
        try history.append(done)
        state.completedSteps.insert(second.key)
        try store.save(state)
        model.activityOnlyWarnings = true
        model.activitySearch = "其他方案"
        model.activityFilter = .failed
        model.showTaskLog(for: plan.id, task: .recruit)
        #expect(model.selection == .activity)
        #expect(model.activityRecordSection == .process && !model.activityOnlyWarnings)
        #expect(model.activitySearch.isEmpty && model.activityFilter == .all)
        #expect(model.activityNavigationRequest?.entryID == failed.id)
        #expect(model.activitySelection == .session("run-" + original.uuidString.lowercased()))

        let retried = log(first, run: resume, level: .success, message: "重试成功", after: 2, roundID: round.id)
        let checkpoint = log(second, run: resume, level: .info, message: "公开招募本轮已处理，已跳过",
                             after: 3, roundID: round.id)
        try history.append(retried)
        try history.append(checkpoint)
        state.completedSteps.insert(first.key)
        try store.save(state)
        model.showTaskLog(for: plan.id, task: .recruit)
        #expect(model.activityNavigationRequest?.entryID == retried.id)
        #expect(model.activityNavigationRequest?.sessionID == "run-" + resume.uuidString.lowercased())

        try history.clear()
        try history.append(checkpoint)
        try history.append(log(first, run: UUID(), level: .success, message: "其他轮次", after: 4, roundID: UUID()))
        model.finishActivityNavigation(try #require(model.activityNavigationRequest))
        model.selection = .plan(plan.id)
        model.showTaskLog(for: plan.id, task: .recruit)
        #expect(model.selection == .plan(plan.id))
        #expect(model.activityNavigationRequest == nil)
    }

    @Test("a weekly-only fight status opens its own annihilation attempt or reports a missing source")
    @MainActor
    func weeklyStatusHasAnExactLogSource() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeModel(root: root)
        model.configuration.plans[0].fight.weeklyAnnihilation.enabled = true
        let plan = model.configuration.plans[0], client = model.configuration.clients[0]
        let step = WorkflowStep(planID: plan.id, clientID: client.id, accountID: client.accounts[0].id, task: .fight)
        let now = Date()
        let regular = FightResult(status: .completed, stage: "1-7", times: 1, kind: .regular)
        let weekly = FightResult(status: .unnecessary, reason: .navigationUnavailable, kind: .annihilation)
        var state = ExecutionState().forGameDays(of: [client], at: now)
        let round = state.startRound(for: plan.id, at: now)
        var progress = FightProgress(regularStage: "1-7")
        progress.regular = regular
        state.fightProgress = [step.key: progress]
        try ExecutionStateStore(directories: model.directories).save(state)
        var shared = WeeklyAnnihilationState()
        let store = WeeklyAnnihilationStore(directories: model.directories)
        let week = GameWeek(client: client.kind, at: now).start
        shared.record(weekly, client: client, accountID: step.accountID, weekStart: week, at: now)
        try store.save(shared)
        let history = HistoryStore(directories: model.directories)
        func entry(_ at: Date, result: FightResult) -> LogEntry {
            .init(timestamp: at, level: .success, message: "作战结果", runID: UUID(), phase: .runningTask,
                  planID: plan.id, clientID: client.id, accountID: step.accountID, task: .fight,
                  fightResult: result, roundID: round.id)
        }
        let attempt = entry(now, result: weekly)
        try history.append(attempt)
        try history.append(entry(now.addingTimeInterval(5), result: regular))
        model.showTaskLog(for: plan.id, task: .fight)
        #expect(model.activityNavigationRequest?.entryID == attempt.id)

        shared.record(weekly, client: client, accountID: step.accountID, weekStart: week, at: now.addingTimeInterval(10))
        try store.save(shared)
        model.finishActivityNavigation(try #require(model.activityNavigationRequest))
        model.selection = .plan(plan.id)
        model.showTaskLog(for: plan.id, task: .fight)
        #expect(model.selection == .plan(plan.id))
        #expect(model.activityNavigationRequest == nil)
    }

    @Test("a local run starts without an old identity, adopts its first event and clears its identity on completion", arguments: [false, true])
    @MainActor
    func localRunIdentityFollowsItsOwnEvents(maintenance: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "automaa-activity-workspace-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeModel(root: root)
        let planID = try #require(model.configuration.plans.first?.id)
        let previousRunID = UUID()
        try HistoryStore(directories: model.directories).append(LogEntry(
            timestamp: Date().addingTimeInterval(-60), level: .success, message: "上次运行完成",
            runID: previousRunID, phase: .completed, progress: 1, planID: planID
        ))
        model.reloadActivityHistory()
        #expect(model.activityEntries.last?.runID == previousRunID)
        #expect(model.canRun(planID: planID))

        var observedEvents: [(runID: UUID, activeRunID: UUID?, phase: RunnerPhase)] = []
        let observation = model.$activityEntries.sink { entries in
            guard model.isRunning, let entry = entries.last,
                  let runID = entry.runID, runID != previousRunID
            else { return }
            observedEvents.append((runID, model.activeRunID, model.activePhase))
        }
        defer { observation.cancel(); model.cancelRun() }

        if maintenance { model.hotUpdate() }
        else { model.runPlan(planID) }

        #expect(model.isRunning)
        #expect(model.activeRunID == nil)
        #expect(model.activePhase == .preparing)
        #expect(model.activeProgress == 0)
        #expect(model.activePlanID == (maintenance ? nil : planID))
        #expect(observedEvents.isEmpty)

        model.activitySelection = .session("previous-selection")
        model.activitySearch = "old record"
        model.activityFilter = .failed
        let selectedPlan = model.currentPlanID
        model.showCurrentActivity()
        if maintenance {
            #expect(model.settingsSection == .environment)
            #expect(model.activitySelection == .session("previous-selection"))
            #expect(model.activitySearch == "old record")
            #expect(model.activityFilter == .failed)
        } else {
            #expect(model.selection == .activity)
            #expect(model.activitySelection == .plan(planID))
            #expect(model.activitySearch.isEmpty)
            #expect(model.activityFilter == .all)
        }
        #expect(model.currentPlanID == selectedPlan)
        #expect(model.activityNavigationRequest == nil)

        // Cancel before yielding the main actor so no client or MAA command can start.
        model.cancelRun()
        for _ in 0..<500 where model.isRunning {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(!model.isRunning)

        let newRunID = try #require(observedEvents.first?.runID)
        #expect(newRunID != previousRunID)
        #expect(observedEvents.allSatisfy { $0.runID == newRunID && $0.activeRunID == newRunID })
        #expect(observedEvents.first?.phase == (maintenance ? .updating : .preparing))
        #expect(model.runningRunID == nil)
        #expect(model.activeRunID == nil)
        #expect(model.activePlanID == nil)
        #expect(model.activePhase == .cancelled)
        #expect(!ProcessLock.isHeld(at: model.directories.lock))
        #expect(!model.activityEntries.contains { $0.runID == newRunID && $0.phase == .launching })
        if !maintenance { #expect(model.lastReport?.cancelled == true) }
    }

    @Test("overview handles a single account locally and opens a plan without dispatching multi-account work")
    @MainActor
    func reviewOpensAtTheCorrectScope() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "automaa-review-scope-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeModel(root: root)
        model.configuration.clients[0].accounts.append(.init(name: "第二个示例账号"))
        let client = model.configuration.clients[0]
        let plan = model.configuration.plans[0]
        let steps = client.accounts.map { WorkflowStep(planID: plan.id, clientID: client.id, accountID: $0.id, task: .fight) }
        let store = ExecutionStateStore(directories: model.directories)
        var state = ExecutionState(dateKey: ExecutionStateStore.todayKey)
        _ = state.startRound(for: plan.id, at: Date())
        let result = FightResult(status: .unconfirmed, stage: "1-7", reason: .interruptedBattle, kind: .regular)
        state.record(result, for: steps[0].key)
        try store.save(state)
        model.reloadActivityHistory()
        let item = try #require(model.dashboardSnapshot(at: Date()).attention.first?.recovery)
        #expect(item.step == steps[0])
        model.handleRegularFightWithoutRetry(item)
        #expect(model.executionState.fightResults?[steps[0].key]?.status == .manuallyHandled)
        #expect(model.selection == .overview)
        #expect(!model.isWorkflowRunning)

        state.record(result, for: steps[1].key)
        try store.save(state)
        model.reloadActivityHistory()
        let attention = try #require(model.dashboardSnapshot(at: Date()).attention.first)
        guard case let .planActivity(owner) = attention.destination else {
            Issue.record("应前往待补跑方案的运行概况")
            return
        }
        model.showTaskRecord(for: owner)
        #expect(!model.isWorkflowRunning)
        #expect(model.fightRecoveryDestination == nil)
        let roundID = state.currentRound(for: owner)?.id
        #expect(model.selection == .activity)
        #expect(model.activitySelection == .task(.init(planID: owner, roundID: roundID, task: .fight, focusedStep: nil)))
        model.showTaskRecord(for: owner, focusing: steps[1])
        #expect(model.activitySelection == .task(.init(planID: owner, roundID: roundID, task: .fight, focusedStep: steps[1])))
    }

    @Test("supplying a missing stage turns the prompt into ordinary resumable work")
    @MainActor
    func savedTargetClearsOnlyTheRepairPrompt() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "automaa-recovery-target-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeModel(root: root)
        model.configuration.plans[0].fight.usesCustomSettings = true
        model.configuration.plans[0].fight.stageStrategy = .rememberedRegular
        model.configuration.plans[0].fight.fallbackStage = ""
        let client = model.configuration.clients[0]
        let plan = model.configuration.plans[0]
        let step = WorkflowStep(planID: plan.id, clientID: client.id, accountID: client.accounts[0].id, task: .fight)
        var state = ExecutionState(dateKey: ExecutionStateStore.todayKey)
        let round = state.startRound(for: plan.id, at: Date())
        let failure = FightResult(status: .failed, reason: .missingRegularTarget, kind: .regular)
        state.record(failure, for: step.key)
        try ExecutionStateStore(directories: model.directories).save(state)
        model.reloadActivityHistory()
        let recovery = try #require(model.continuation(for: plan.id).fightRecoveryItems.first)
        model.reviewFight(recovery)
        guard case let .stage(context) = model.fightRecoveryDestination else {
            Issue.record("应直接打开缺少关卡的账号表单")
            return
        }
        #expect(context.accountID == step.accountID)
        #expect(model.saveFightRecoveryStage("1-7", clientID: step.clientID, accountID: step.accountID) == nil)
        let progress = model.continuation(for: plan.id)
        #expect(progress.fightRecoveryItems.isEmpty)
        #expect(progress.resumableRoundID == round.id)
        #expect(progress.pendingItems.contains { $0.step == step && $0.reason == nil })
        #expect(model.executionState.fightResults?[step.key] == failure)
        #expect(!model.isWorkflowRunning)
    }

    @Test("a missing plan-fixed target opens the plan's fight settings")
    @MainActor
    func repairFixedTarget() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "automaa-fixed-target-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeModel(root: root)
        model.configuration.plans[0].fight.usesCustomSettings = true
        model.configuration.plans[0].fight.stageStrategy = .fixed
        model.configuration.plans[0].fight.stage = "Annihilation"
        model.configuration.plans[0].fight.fallbackStage = ""
        model.configuration.plans[0].fight.weeklyAnnihilation.enabled = true
        let plan = model.configuration.plans[0], client = model.configuration.clients[0]
        let step = WorkflowStep(planID: plan.id, clientID: client.id, accountID: client.accounts[0].id, task: .fight)
        var state = ExecutionState(dateKey: ExecutionStateStore.todayKey)
        _ = state.startRound(for: plan.id, at: Date())
        let failure = FightResult(status: .failed, reason: .missingRegularTarget, kind: .regular)
        var progress = FightProgress(regularStage: "")
        progress.regular = failure
        state.fightProgress = [step.key: progress]
        state.record(failure, for: step.key)
        try ExecutionStateStore(directories: model.directories).save(state)

        model.reloadActivityHistory()
        let recovery = try #require(model.continuation(for: plan.id).fightRecoveryItems.first)
        model.reviewFight(recovery)

        #expect(model.fightRecoveryDestination == nil)
        #expect(model.selection == .plan(plan.id))
        let workspace = try #require(model.planWorkspaceSelections[plan.id])
        #expect(workspace.task == .fight)
        model.configuration.plans[0].fight.stage = "1-7"
        #expect(model.continuation(for: plan.id).fightRecoveryItems.isEmpty)
    }

    @Test("marking a weekly reward remains separate from choosing the same account's missing regular stage")
    @MainActor
    func rewardConfirmationAndStageRepairHaveSeparateDestinations() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "automaa-weekly-with-stage-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeModel(root: root)
        model.configuration.plans[0].fight.usesCustomSettings = true
        model.configuration.plans[0].fight.weeklyAnnihilation.enabled = true
        model.configuration.plans[0].fight.stageStrategy = .rememberedRegular
        model.configuration.plans[0].fight.fallbackStage = ""
        let plan = model.configuration.plans[0], client = model.configuration.clients[0]
        let step = WorkflowStep(planID: plan.id, clientID: client.id, accountID: client.accounts[0].id, task: .fight)
        let now = Date()
        var state = ExecutionState().forGameDays(of: [client], at: now)
        state.startRound(for: plan.id, at: now)
        let missing = FightResult(status: .failed, reason: .missingRegularTarget, kind: .regular)
        var progress = FightProgress(regularStage: "")
        progress.regular = missing
        state.fightProgress = [step.key: progress]
        state.record(missing, for: step.key, at: now)
        try ExecutionStateStore(directories: model.directories).save(state)
        var weekly = WeeklyAnnihilationState()
        weekly.record(.init(status: .unnecessary, reason: .navigationUnavailable, kind: .annihilation),
            client: client, accountID: step.accountID, weekStart: GameWeek(client: client.kind, at: now).start)
        try WeeklyAnnihilationStore(directories: model.directories).save(weekly)
        model.reloadActivityHistory()

        let item = try #require(model.continuation(for: plan.id).weeklyRewardItems.first)
        #expect(item.title == "还没有常规关卡")
        model.reviewFight(item)
        guard case .stage = model.fightRecoveryDestination else { Issue.record("应打开关卡选择"); return }
        model.reviewFight(item, weeklyReward: true)
        guard case .weeklyReward = model.fightRecoveryDestination else {
            Issue.record("应打开周奖励确认")
            return
        }
        model.confirmWeeklyAnnihilation(item)
        let updated = model.continuation(for: plan.id)
        #expect(updated.weeklyRewardItems.isEmpty)
        #expect(updated.fightRecoveryItems.first?.result.reason == .missingRegularTarget)
        #expect(!model.isWorkflowRunning)
    }

    @Test("the plan inspector uses the matching active run instead of newer foreign history")
    func activeSnapshotKeepsPlanAndRunScope() {
        let planID = UUID()
        let current = session(planID: planID, at: 200, phase: .runningTask)
        let previous = session(planID: planID, at: 100)
        let foreign = session(planID: UUID(), at: 300, phase: .runningTask)
        let snapshot = ActivityPlanSnapshot(
            planID: planID, sessions: [foreign, current, previous], activePlanID: planID,
            activeRunID: current.runID, isWorkflowRunning: true
        )

        #expect(snapshot.isCurrent)
        #expect(snapshot.currentSession == current)
        #expect(snapshot.latestSession == previous)
        #expect(snapshot.displayedSession == current)
    }

    @Test("a different running plan leaves this plan on its own latest result")
    func anotherPlanRunningDoesNotReplaceHistory() {
        let planID = UUID()
        let previous = session(planID: planID, at: 100)
        let foreign = session(planID: UUID(), at: 200, phase: .runningTask)
        let snapshot = ActivityPlanSnapshot(
            planID: planID, sessions: [foreign, previous], activePlanID: foreign.planID,
            activeRunID: foreign.runID, isWorkflowRunning: true
        )

        #expect(!snapshot.isCurrent)
        #expect(snapshot.currentSession == nil)
        #expect(snapshot.latestSession == previous)
        #expect(snapshot.displayedSession == previous)
    }

    @Test("starting a plan never uses its previous result while waiting for the first event", arguments: [false, true])
    func startingSnapshotDoesNotFallBackToOldSession(hasAssignedRunID: Bool) {
        let planID = UUID()
        let previous = session(planID: planID, at: 100)
        let snapshot = ActivityPlanSnapshot(
            planID: planID, sessions: [previous], activePlanID: planID,
            activeRunID: hasAssignedRunID ? UUID() : nil, isWorkflowRunning: true
        )

        #expect(snapshot.isCurrent)
        #expect(snapshot.currentSession == nil)
        #expect(snapshot.latestSession == previous)
        #expect(snapshot.displayedSession == nil)
    }

    @Test("a matching run identity still cannot show another plan's session")
    func currentSessionRequiresMatchingPlan() {
        let planID = UUID()
        let previous = session(planID: planID, at: 100)
        let foreign = session(planID: UUID(), at: 200, phase: .runningTask)
        let snapshot = ActivityPlanSnapshot(
            planID: planID, sessions: [foreign, previous], activePlanID: planID,
            activeRunID: foreign.runID, isWorkflowRunning: true
        )

        #expect(snapshot.isCurrent)
        #expect(snapshot.currentSession == nil)
        #expect(snapshot.displayedSession == nil)
    }

    @Test("an idle plan shows its latest result even when old active identities remain in the input")
    func finishedSnapshotUsesLatestOwnResult() {
        let planID = UUID()
        let latest = session(planID: planID, at: 200)
        let older = session(planID: planID, at: 100)
        let maintenance = session(planID: nil, at: 300)
        let snapshot = ActivityPlanSnapshot(
            planID: planID, sessions: [maintenance, latest, older], activePlanID: planID,
            activeRunID: latest.runID, isWorkflowRunning: false
        )

        #expect(!snapshot.isCurrent)
        #expect(snapshot.currentSession == nil)
        #expect(snapshot.latestSession == latest)
        #expect(snapshot.displayedSession == latest)
    }

    @Test("a plan without history stays empty while another plan runs")
    func foreignHistoryDoesNotFillAnEmptyPlan() {
        let foreign = session(planID: UUID(), at: 100, phase: .runningTask)
        let snapshot = ActivityPlanSnapshot(
            planID: UUID(), sessions: [foreign], activePlanID: foreign.planID,
            activeRunID: foreign.runID, isWorkflowRunning: true
        )

        #expect(!snapshot.isCurrent)
        #expect(snapshot.currentSession == nil)
        #expect(snapshot.latestSession == nil)
        #expect(snapshot.displayedSession == nil)
    }

    private func session(planID: UUID?, at timestamp: TimeInterval, phase: RunnerPhase = .completed) -> ActivitySession {
        let runID = UUID()
        return ActivitySession(id: runID.uuidString, runID: runID, entries: [LogEntry(
            timestamp: Date(timeIntervalSince1970: timestamp), level: .info, message: "测试运行记录",
            runID: runID, phase: phase, planID: planID
        )])
    }

    @MainActor
    private func renderedPDF(of content: some View) throws -> PDFDocument {
        let pdf = NSMutableData()
        let consumer = try #require(CGDataConsumer(data: pdf))
        let renderer = ImageRenderer(content: content)
        renderer.render { size, draw in
            var box = CGRect(origin: .zero, size: size)
            guard let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return }
            context.beginPDFPage(nil)
            draw(context)
            context.endPDFPage()
            context.closePDF()
        }
        return try #require(PDFDocument(data: pdf as Data))
    }

    @Test("account history opens its own result and account changes do not hide log destinations")
    @MainActor
    func openAccountResult() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeModel(root: root)
        let client = model.configuration.clients[0]
        let plan = model.configuration.plans[0]
        let run = UUID()
        let history = HistoryStore(directories: model.directories)
        let first = LogEntry(level: .error, message: "基建失败", runID: run, phase: .runningTask,
                             planID: plan.id, clientID: client.id, accountID: client.accounts[0].id, task: .infrast)
        let other = LogEntry(level: .success, message: "基建完成", runID: run, phase: .runningTask,
                             planID: plan.id, clientID: client.id, accountID: UUID(), task: .infrast)
        try history.append(first)
        try history.append(other)
        model.activityRecordSection = .process
        model.showActivity(runID: run, accountEntryID: first.id)
        let session = try #require(ActivityHistory.sessions(from: model.activityEntries).first)
        #expect(model.activityAccountFilter == first.activityAccountID)
        #expect(model.activityRecordSection == .results)
        model.showActivityLog(sessionID: session.id, entryID: first.id)
        #expect(model.activityAccountFilter == first.activityAccountID)
        #expect(model.activityRecordSection == .process && model.activityLogFocus?.entryID == first.id)
        model.showActivityLog(sessionID: session.id, entryID: other.id)
        #expect(model.activityAccountFilter == nil && model.activityLogFocus?.entryID == other.id)
        model.activityAccountFilter = other.activityAccountID
        model.activitySelection = nil
        #expect(model.activityAccountFilter == nil)
    }

    @MainActor
    private func makeModel(root: URL) -> AppModel {
        let model = AppModel(
            directories: AppDirectories(root: root),
            launchAgentsDirectory: root.appending(path: "LaunchAgents"),
            managesSystemLaunchAgents: false,
            checksForUpdatesAutomatically: false,
            allowsAutomaticMAAMaintenance: false,
            runnerExecutableURL: URL(filePath: "/usr/bin/true"),
            resourceProbeExecutable: URL(filePath: "/usr/bin/true")
        )
        model.configuration.cliPath = "/usr/bin/true"
        model.configuration.notifications.importantEventsEnabled = false
        model.configuration.clients = [ClientConfiguration(
            name: "测试客户端", kind: .official, appPath: root.appending(path: "Missing.app").path,
            address: "127.0.0.1:61392", profileName: "activity-workspace-test",
            bundleIdentifier: "dev.automaa.tests.activity-workspace", accounts: [AccountConfiguration(name: "测试账号")]
        )]
        model.configuration.plans[0].policy.hotUpdateBeforeRun = false
        return model
    }
}

@MainActor
private struct HostedLog: View {
    @ObservedObject var model: AppModel
    let session: ActivitySession
    let navigation: ActivityNavigationRequest
    let live: Bool

    var body: some View {
        Group {
            if live {
                ActivityLiveLog(entries: session.entries, navigation: navigation, followsLatest: $model.activityFollowsLatest)
            } else {
                ActivityRecordDetail(session: session, title: "测试", section: .process, navigation: navigation,
                                     followsLatest: $model.activityFollowsLatest)
            }
        }
        .environmentObject(model)
    }
}
