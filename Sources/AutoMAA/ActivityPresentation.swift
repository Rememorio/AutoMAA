import AutoMAAKit
import Foundation

struct ActivityNavigationRequest: Identifiable, Equatable {
    let id = UUID()
    let sessionID: String
    var entryID: UUID? = nil
    var sourceTask: PlanTaskRecordTarget?
}

struct ActivityTaskRecordEvidence {
    struct Event {
        let sessionID: String
        let entry: LogEntry
        let isCheckpoint: Bool

        func canOpenLog(forCurrentResult current: Bool) -> Bool {
            !current || !isCheckpoint
        }

        var archivedStatus: String {
            if entry.isCarriedForwardFight { return "上次结果未确认" }
            if isCheckpoint { return "本次已跳过" }
            if let result = entry.fightResult {
                switch result.status {
                case .completed: return "已完成"
                case .failed: return "失败"
                case .unconfirmed: return "结果未确认"
                case .unnecessary: return result.reason?.recordedTitle ?? "无需作战"
                case .manuallyHandled: return "这次已跳过"
                }
            }
            switch entry.level {
            case .success: return "已完成"
            case .error: return "失败"
            case .warning: return "有提醒"
            case .info: return "未记录结果"
            }
        }
    }

    private(set) var events: [WorkflowStep: Event] = [:]
    private(set) var weeklyEvents: [WorkflowStep: Event] = [:]
    private(set) var startedAt: Date?

    init(target: PlanTaskRecordTarget, sessions: [ActivitySession],
         weeklyAttempts: [WorkflowStep: WeeklyAnnihilationEntry] = [:]) {
        guard let round = target.roundID else { return }
        for session in sessions where session.planID == target.planID && session.roundID == round {
            startedAt = min(startedAt ?? session.startedAt, session.startedAt)
            for entry in session.entries where entry.planID == target.planID && entry.roundID == round && entry.task == target.task {
                guard let client = entry.clientID, let account = entry.accountID else { continue }
                let step = WorkflowStep(planID: target.planID, clientID: client, accountID: account, task: target.task)
                let checkpoint = entry.isCarriedForwardFight || entry.isResolvedCheckpointSkip
                let candidate = Event(sessionID: session.id, entry: entry, isCheckpoint: checkpoint)
                if !checkpoint, let weekly = weeklyAttempts[step],
                   weekly.result.kind == .annihilation || weekly.result.reason == .navigationUnavailable
                       || FightStagePolicy.isAnnihilation(weekly.result.stage ?? "") {
                    let phases = entry.executedFightPhases ?? [entry.fightResult].compactMap { $0 }
                    // The shared checkpoint is written before the phase or combined report. Both stores retain whole seconds.
                    let updated = floor(weekly.updatedAt.timeIntervalSince1970)
                    if weekly.clientID == client, weekly.accountID == account,
                       floor(session.startedAt.timeIntervalSince1970) <= updated, updated <= floor(entry.timestamp.timeIntervalSince1970),
                       phases.contains(weekly.result),
                       weeklyEvents[step].map({ entry.timestamp < $0.entry.timestamp }) ?? true {
                        weeklyEvents[step] = candidate
                    }
                }
                // A resume can mention another attempt's completed work without executing it again.
                if let prior = events[step] {
                    if checkpoint != prior.isCheckpoint {
                        if checkpoint { continue }
                    } else if entry.timestamp < prior.entry.timestamp { continue }
                }
                events[step] = candidate
            }
        }
    }
}

extension LogEntry {
    var isResolvedCheckpointSkip: Bool {
        guard level == .info, let task else { return false }
        return accountResultMessage == task.title + "本轮已处理，已跳过"
    }

    fileprivate var recordsTaskOutcome: Bool {
        if task == .fight, phase == .runningTask, level == .warning, let fightResult,
           FightStagePolicy.canChangeStage(after: fightResult),
           accountResultMessage.contains(" 无法进入，改试 ") { return false }
        return level == .success || level == .error || fightResult != nil
    }

    var isHandledTaskOutcome: Bool {
        guard task != nil, !isCarriedForwardFight, level != .warning, level != .error else { return false }
        return fightResult?.isResolved ?? (level == .success)
    }

    var accountResultMessage: String {
        var text = message
        if accountID != nil, text.hasPrefix("账号「"), let end = text.range(of: "」：") {
            text = String(text[end.upperBound...])
        }
        // Older combined reports only recorded their per-stage results in the message.
        if task == .fight, text.hasPrefix("理智作战：") {
            for reason in [FightStopReason.navigationUnavailable, .stageUnavailable, .unexpectedStage, .dropRecognitionFailed] {
                text = text.replacingOccurrences(of: reason.title, with: reason.recordedTitle)
            }
        }
        text = text.replacingOccurrences(of: "剿灭待补打", with: "剿灭未完成")
        guard text.contains("待核实") || text.contains("待确认") else { return text }
        if text == "待核实" || text == "待确认" { return "结果未确认" }
        return text.replacingOccurrences(of: #"(结果|作战|次数|周进度|项)待(?:确认|核实)"#,
                                         with: "$1未确认", options: .regularExpression)
    }

    var terminalOutcome: ActivityOutcome? {
        if startBlocker != nil { return .blocked }
        guard task == nil, clientID == nil, accountID == nil,
              phase == .completed || phase == .failed || phase == .cancelled else { return nil }
        return ActivitySession(id: id.uuidString, runID: runID, entries: [self]).outcome
    }

    var highlightsMilestone: Bool {
        guard level == .success, task == nil, accountID == nil, runSummary == nil else { return false }
        switch phase {
        case .launching, .updating: return true
        case .completed: return planID == nil
        default: return false
        }
    }
}

extension WorkflowRunSummary {
    var taskProgressDescription: String? {
        guard totalSteps > 0 else { return nil }
        let handled = completedSteps + unnecessarySteps + manuallyHandledSteps
        let verb = unnecessarySteps > 0 || manuallyHandledSteps > 0 ? "已处理" : ""
        return "\(handled)/\(totalSteps) 项\(verb)"
    }
}

enum ActivityFilter: String, CaseIterable, Identifiable {
    case all, attention, failed

    var id: Self { self }
    var title: String {
        switch self {
        case .all: "全部"
        case .attention: "提醒"
        case .failed: "失败"
        }
    }

    func includes(_ session: ActivitySession) -> Bool {
        switch self {
        case .all: true
        case .attention:
            session.warningCount > 0 || session.errorCount > 0 || session.finalLevel == .warning
                || session.runSummary?.isPartial == true || (session.runSummary?.pendingWeeklyAnnihilation ?? 0) > 0
                || session.finalPhase == .failed || session.finalPhase == .attention
                || session.hasUnfinishedActivity
        case .failed:
            session.finalPhase == .failed || (session.runSummary?.failedSteps ?? 0) > 0
                || (session.runSummary == nil && session.finalLevel == .error)
        }
    }
}

enum ActivityOutcome {
    case running, stopping, completed, handled, partial, partiallyHandled, incomplete, awaitingReview, weeklyPending
    case failed, blocked, cancelled, unfinished, recorded

    var title: String {
        switch self {
        case .running: "进行中"
        case .stopping: "正在停止"
        case .completed: "已完成"
        case .handled: "已处理"
        case .partial: "部分完成"
        case .partiallyHandled: "部分处理"
        case .incomplete: "未完成"
        case .awaitingReview: "有提醒"
        case .weeklyPending: "本轮结束"
        case .blocked: "未启动"
        case .failed: "失败"
        case .cancelled: "已停止"
        case .unfinished: "未记录结束"
        case .recorded: "运行记录"
        }
    }

    var symbol: String? {
        switch self {
        case .completed: "checkmark.circle"
        case .partial, .partiallyHandled: "circle.lefthalf.filled"
        case .incomplete, .blocked, .awaitingReview: "exclamationmark.circle"
        case .unfinished: "questionmark.circle"
        case .failed: "xmark.circle"
        case .cancelled: "slash.circle"
        case .running, .stopping, .handled, .weeklyPending, .recorded: nil
        }
    }
}

extension ActivitySession {
    var outcome: ActivityOutcome {
        if startBlocker != nil { return .blocked }
        if hasUnfinishedActivity { return .unfinished }
        if finalPhase == .failed { return .failed }
        if finalPhase == .cancelled { return .cancelled }
        if let summary = runSummary, summary.isPartial {
            if summary.manuallyHandledSteps > 0 { return .partiallyHandled }
            if summary.completedSteps + summary.unnecessarySteps > 0 { return .partial }
            if summary.failedSteps > 0 { return .failed }
            return .incomplete
        }
        if finalLevel == .error { return .failed }
        if (runSummary?.pendingWeeklyAnnihilation ?? 0) > 0 { return .weeklyPending }
        if (runSummary?.manuallyHandledSteps ?? 0) > 0 { return .handled }
        if finalPhase == .attention { return .awaitingReview }
        if finalPhase == .completed {
            return finalLevel == .warning && runSummary == nil ? .awaitingReview : .completed
        }
        return switch finalLevel {
        case .info: .recorded
        case .success: .completed
        case .warning: .awaitingReview
        case .error: .failed
        }
    }

    var hasUnfinishedActivity: Bool {
        guard let finalPhase else { return false }
        return ![.idle, .completed, .failed, .attention, .cancelled].contains(finalPhase)
    }
}

/// One visible row may represent adjacent attempts. Each attempt keeps its original identity and entries.
struct ActivityHistoryGroup: Identifiable {
    let latest: ActivitySession
    var earlier: [ActivitySession] = []
    var id: String { earlier.last?.id ?? latest.id }
    var sessions: [ActivitySession] { [latest] + earlier }

    static func groups(_ ordered: [ActivitySession], calendar: Calendar = .current) -> [Self] {
        var result: [Self] = []
        for session in ordered where !session.isStandaloneMaintenance {
            if let latest = result.last?.latest, let blocker = session.startBlocker,
               session.roundID != nil, session.roundID == latest.roundID,
               session.planID == latest.planID, latest.startBlocker == blocker,
               latest.entries.last?.message == session.entries.last?.message,
               calendar.isDate(latest.startedAt, inSameDayAs: session.startedAt),
               latest.startedAt.timeIntervalSince(session.startedAt) <= 300 {
                result[result.count - 1].earlier.append(session)
            } else {
                result.append(Self(latest: session))
            }
        }
        return result
    }

    func matching(_ includes: (ActivitySession) -> Bool) -> Self? {
        let matches = sessions.filter(includes)
        guard let first = matches.first else { return nil }
        return Self(latest: first, earlier: Array(matches.dropFirst()))
    }
}

struct ActivityDay: Identifiable {
    let date: Date
    let groups: [ActivityHistoryGroup]
    var id: Date { date }

    static func days(_ groups: [ActivityHistoryGroup], calendar: Calendar = .current) -> [Self] {
        Dictionary(grouping: groups) { calendar.startOfDay(for: $0.latest.startedAt) }
            .map { Self(date: $0.key, groups: $0.value) }
            .sorted { $0.date > $1.date }
    }
}

struct ActivityAccountID: Hashable {
    let client: UUID?
    let account: UUID
}

struct ActivityAccountSummary: Identifiable {
    struct SupplementalTask: Identifiable {
        enum Kind { case skipped, unfinished }

        let entry: LogEntry
        let kind: Kind
        let title: String
        var id: UUID { entry.id }

        init?(_ entry: LogEntry, task: TaskKind) {
            guard entry.level == .info, entry.phase == nil || entry.phase == .runningTask else { return nil }
            if entry.isResolvedCheckpointSkip {
                kind = .skipped
                title = task.title + " · 本次已跳过"
            } else {
                let message = entry.accountResultMessage
                let start = "正在执行" + task.title
                let retry = start + "（重试 "
                guard message == start || (message.hasPrefix(retry) && message.hasSuffix("）") &&
                    (Int(message.dropFirst(retry.count).dropLast()) ?? 0) > 0) else { return nil }
                kind = .unfinished
                title = task.title + " · 未记录结果"
            }
            self.entry = entry
        }
    }

    let id: ActivityAccountID
    let lastEvent: LogEntry
    let outcomes: [LogEntry]
    let supplementalTasks: [SupplementalTask]
    let unreportedFightPhases: [FightResult]

    var fight: LogEntry? { outcomes.first { $0.task == .fight } }
    var fightLines: [ActivityResultLine] {
        unreportedFightPhases.isEmpty ? (fight?.handledFightLines ?? []) : unreportedFightPhases.map(ActivityResultLine.init)
    }
    var handledTasks: [LogEntry] { outcomes.filter(\.isHandledTaskOutcome) }
    var exceptions: [LogEntry] {
        if outcomes.isEmpty { return lastEvent.level == .warning || lastEvent.level == .error ? [lastEvent] : [] }
        return outcomes.filter { !$0.isHandledTaskOutcome }
    }

    static func groups(in session: ActivitySession) -> [Self] {
        var order: [ID] = []
        var entries: [ID: [LogEntry]] = [:]
        for entry in session.entries {
            guard let account = entry.accountID else { continue }
            let id = ID(client: entry.clientID, account: account)
            if entries[id] == nil { order.append(id) }
            entries[id, default: []].append(entry)
        }
        return order.compactMap { id in
            guard let values = entries[id], let last = values.last else { return nil }
            // Use recorded task outcomes; never infer completion from an informational progress message.
            var outcomes: [TaskKind: Int] = [:]
            var supplemental: [TaskKind: (index: Int, task: SupplementalTask)] = [:]
            for (index, entry) in values.enumerated() {
                guard let task = entry.task else { continue }
                if entry.recordsTaskOutcome {
                    outcomes[task] = index
                    supplemental[task] = nil
                } else if let evidence = SupplementalTask(entry, task: task) {
                    supplemental[task] = (index, evidence)
                }
            }
            let fight = outcomes[.fight].map { values[$0] }
            var unreported: [FightResult] = []
            // A stop or error between phases may leave no final fight report for this account.
            if fight?.executedFightPhases == nil, fight?.fightResult == nil {
                var seen: Set<UUID> = []
                for entry in values where entry.isSettledPhaseEvent && seen.insert(entry.id).inserted {
                    unreported += entry.executedFightPhases ?? []
                }
            }
            return Self(id: id, lastEvent: last, outcomes: outcomes.values.sorted().map { values[$0] },
                        supplementalTasks: supplemental.values.sorted { $0.index < $1.index }.map(\.task),
                        unreportedFightPhases: unreported)
        }
    }
}

/// A visible result with the drops recorded for that outcome.
struct ActivityResultLine: Equatable {
    let title: String
    let drops: String?
    let note: String?

    init(title: String, drops: String? = nil, note: String? = nil) {
        self.title = title
        self.drops = drops
        self.note = note
    }

    init(_ result: FightResult) {
        if result.status == .unnecessary {
            self.init(title: result.reason == .navigationUnavailable ? "本次跳过作战" : "无需作战", note: result.reason?.recordedTitle)
            return
        }
        if !result.isResolved {
            var facts: [String] = []
            let interruptedAtStage = result.reason == .interruptedBattle && result.kind == .regular
                && result.failurePhase == .battleOrSettlement && result.stage?.isEmpty == false
            if !interruptedAtStage, let stage = result.stage, !stage.isEmpty {
                let name = FightStagePolicy.isAnnihilation(stage) ? "剿灭" : stage
                facts.append(result.times > 0 ? name : "目标 " + name)
            } else if result.kind == .annihilation, result.times == 0 {
                facts.append("目标 剿灭")
            }
            if result.times > 0 {
                let label = (result.unrecognizedSettlements ?? 0) > 0 ? "至少已确认" : "已确认"
                facts.append("\(label) \(result.times) 次")
            }
            if (result.interruptedBatchSize ?? 0) > 0 { facts.append("最后一次结算未确认") }
            if !interruptedAtStage, let phase = result.failurePhase { facts.append(phase.title) }
            if let reason = result.reason, reason != .interruptedBattle && reason != .navigationUnavailable {
                facts.append(reason.recordedTitle)
            }
            if let missing = result.missingDropRuns { facts.append("\(missing) 次掉落未识别") }
            if let target = result.fallbackFrom { facts.append("临时换关，原目标为" + (target.isEmpty ? "游戏当前/上次" : target)) }
            let drops = result.totalDrops.flatMap { $0.isEmpty ? nil : "已识别掉落：" + $0 }
            let title = if interruptedAtStage, let stage = result.stage { stage + " · 作战或结算时中断" } else { Self.recordedFailureTitle(result) }
            self.init(title: title, drops: drops, note: facts.isEmpty ? nil : facts.joined(separator: " · "))
            return
        }
        guard result.status == .completed, result.times > 0 else {
            let drops = result.totalDrops.flatMap { $0.isEmpty ? nil : "已识别掉落：" + $0 }
            self.init(title: "作战" + result.recordedDescription, drops: drops)
            return
        }
        let stage = result.stage.flatMap { $0.isEmpty ? nil : $0 }
        let target = if stage?.lowercased() == "annihilation" {
            "剿灭"
        } else if result.kind == .annihilation {
            stage.map { "剿灭 · " + $0 } ?? "剿灭"
        } else {
            stage ?? "作战"
        }
        let count = (result.unrecognizedSettlements ?? 0) > 0 ? "至少 \(result.times) 次" : "\(result.times) 次"
        var notes: [String] = []
        if let missing = result.missingDropRuns { notes.append("\(missing) 次掉落未识别") }
        if let reason = result.reason, reason != .timesLimit || (result.unrecognizedSettlements ?? 0) > 0 {
            notes.append(reason.recordedTitle)
        }
        if let original = result.fallbackFrom { notes.append("临时换关，原目标为" + (original.isEmpty ? "游戏当前/上次" : original)) }
        self.init(title: "\(target) × \(count)", drops: result.dropsSummary,
                  note: notes.isEmpty ? nil : notes.joined(separator: " · "))
    }

    private static func recordedFailureTitle(_ result: FightResult) -> String {
        if result.reason == .navigationUnavailable { return "未确认剿灭入口" }
        guard result.reason == .interruptedBattle else {
            return result.status == .failed ? "作战失败" : "作战结果未确认"
        }
        let observedBattle = result.times > 0 || result.failurePhase == .battleOrSettlement || (result.interruptedBatchSize ?? 0) > 0
        if observedBattle {
            let recordedRegularStage = result.kind == nil
                && FightStagePolicy.regularStage(from: result.stage ?? "", times: result.times) != nil
            if result.kind == .regular || recordedRegularStage {
                return "常规作战中断"
            }
            if result.kind == .annihilation, result.times > 0 { return "剿灭作战中断" }
            return "作战中断"
        }
        if result.failurePhase == .navigation { return "选关中断" }
        if result.failurePhase == .battlePreparation { return "开战准备中断" }
        return "作战流程中断"
    }
}

extension LogEntry {
    var isSettledPhaseEvent: Bool {
        guard phase == .runningTask, task == .fight, level == .info, fightResult == nil, !isCarriedForwardFight,
              let phases = executedFightPhases, !phases.isEmpty else { return false }
        return phases.allSatisfy { $0.status == .completed && $0.times > 0 }
    }

    var handledFightLines: [ActivityResultLine] {
        guard task == .fight, !isCarriedForwardFight else { return [] }
        let manual = ActivityResultLine(title: "常规作战已人工处理")
        if let phases = executedFightPhases {
            var lines = phases.filter { result in
                (result.status == .completed && result.times > 0) || (result.status == .unnecessary && isHandledTaskOutcome)
            }.map(ActivityResultLine.init)
            if fightResult?.status == .manuallyHandled { lines.append(manual) }
            if lines.isEmpty, isHandledTaskOutcome {
                lines.append(.init(title: "本轮作战已处理，本次未执行"))
            }
            return lines
        }
        guard isHandledTaskOutcome else { return [] }
        guard let result = fightResult else { return [.init(title: accountResultMessage)] }
        if result.status == .manuallyHandled { return [manual] }
        // Earlier combined outcomes retain per-stage counts in the original recorded message.
        if accountResultMessage.hasPrefix("理智作战：") {
            return [.init(title: accountResultMessage, drops: recordedDropsSummary)]
        }
        return [ActivityResultLine(result)]
    }

    var exceptionLine: ActivityResultLine {
        if isCarriedForwardFight { return .init(title: "本次跳过作战，上次结果未确认") }
        if let last = executedFightPhases?.last(where: { !$0.isResolved }) { return ActivityResultLine(last) }
        if let result = fightResult, !result.isResolved, !accountResultMessage.hasPrefix("理智作战：") {
            let line = ActivityResultLine(result)
            if result.reason != nil || line.note != nil || line.drops != nil { return line }
        }
        return .init(title: accountResultMessage, drops: recordedDropsSummary)
    }
}

struct ActivityResultSummary {
    let accounts: [ActivityAccountSummary]
    let notices: [LogEntry]
    let earlierFailuresByOutcome: [UUID: [LogEntry]]

    let generalEvents: [LogEntry]
    let eventsByAccount: [ActivityAccountID: [LogEntry]]
    var exceptions: [LogEntry] { accounts.flatMap(\.exceptions) }

    var accountsInDisplayOrder: [ActivityAccountSummary] {
        func needsAttention(_ account: ActivityAccountSummary) -> Bool {
            eventsByAccount[account.id] != nil || account.supplementalTasks.contains { $0.kind == .unfinished }
        }
        return accounts.filter(needsAttention) + accounts.filter { !needsAttention($0) }
    }

    init(session: ActivitySession) {
        accounts = ActivityAccountSummary.groups(in: session)
        var shown = accounts.isEmpty ? Array(session.entries.suffix(1)) : accounts.flatMap { account in
            account.outcomes.isEmpty ? [account.lastEvent] : account.outcomes
        }
        let successfulTasks = accounts.flatMap(\.outcomes).filter {
            $0.level == .success && ($0.fightResult == nil || $0.fightResult?.status == .completed)
        }
        var upcomingSuccesses = Set(successfulTasks.map(\.id))
        var earlierFailures: [UUID: [LogEntry]] = [:]
        notices = session.entries.filter { entry in
            // Persisted timestamps have whole-second precision. The event order distinguishes tied attempts.
            upcomingSuccesses.remove(entry.id)
            guard entry.level == .warning || entry.level == .error, entry.phase != .completed else { return false }
            if shown.contains(where: { previous in
                previous.clientID == entry.clientID && previous.accountID == entry.accountID
                    && previous.task == entry.task && previous.phase == entry.phase && previous.level == entry.level
                    && previous.message == entry.message && previous.details == entry.details
                    && previous.fightResult == entry.fightResult && previous.recruitRarity == entry.recruitRarity
            }) { return false }
            shown.append(entry)
            if let runID = session.runID, entry.runID == runID, entry.phase == .runningTask,
               entry.clientID != nil, entry.accountID != nil, entry.task != nil,
               entry.level == .error || entry.fightResult?.status == .failed,
               let outcome = successfulTasks.first(where: {
                   $0.runID == runID && $0.phase == .runningTask && upcomingSuccesses.contains($0.id)
                       && $0.clientID == entry.clientID && $0.accountID == entry.accountID && $0.task == entry.task
               }) {
                earlierFailures[outcome.id, default: []].append(entry)
                return false
            }
            return true
        }
        earlierFailuresByOutcome = earlierFailures

        var accountEvents: [ActivityAccountID: [LogEntry]] = [:]
        for account in accounts where !account.exceptions.isEmpty { accountEvents[account.id] = account.exceptions }
        var other: [LogEntry] = []
        if accounts.isEmpty, let last = session.entries.last, last.runSummary == nil || [.failed, .cancelled].contains(last.phase) {
            other.append(last)
        }
        for entry in notices {
            if let account = entry.accountID {
                accountEvents[.init(client: entry.clientID, account: account), default: []].append(entry)
            } else {
                other.append(entry)
            }
        }
        generalEvents = other
        eventsByAccount = accountEvents
    }
}

/// One striped row in an account's result sheet. The original event remains the navigation target.
enum ActivityAccountResultRow: Identifiable {
    case notice(LogEntry, phases: [ActivityResultLine])
    case outcome(LogEntry, phases: [ActivityResultLine], notices: [LogEntry], earlierAttempts: [LogEntry])
    case supplemental(ActivityAccountSummary.SupplementalTask, phases: [ActivityResultLine])
    case phases([ActivityResultLine])
    case completed([TaskKind])

    enum ID: Hashable { case event(UUID), phases, completed }

    var tasks: [TaskKind] {
        switch self {
        case .notice(let entry, _), .outcome(let entry, _, _, _): entry.task.map { [$0] } ?? []
        case .supplemental(let task, _): task.entry.task.map { [$0] } ?? []
        case .phases: [.fight]
        case .completed(let tasks): tasks
        }
    }

    var id: ID {
        switch self {
        case .notice(let entry, _), .outcome(let entry, _, _, _): .event(entry.id)
        case .supplemental(let task, _): .event(task.id)
        case .phases: .phases
        case .completed: .completed
        }
    }
}

extension ActivityResultSummary {
    func rows(for account: ActivityAccountSummary) -> [ActivityAccountResultRow] {
        let handled = account.handledTasks
        let handledKinds = Set(handled.compactMap(\.task))
        let events = eventsByAccount[account.id] ?? []
        let fightLines = account.fightLines
        let fightRowID = account.fight?.id ?? account.supplementalTasks.first {
            $0.entry.task == .fight && $0.kind == .unfinished
        }?.id
        func phases(for entry: LogEntry) -> [ActivityResultLine] {
            entry.id == fightRowID ? fightLines : []
        }

        var attention: [ActivityAccountResultRow] = []
        var noticesByTask: [TaskKind: [LogEntry]] = [:]
        for entry in events {
            if let task = entry.task, handledKinds.contains(task) {
                noticesByTask[task, default: []].append(entry)
            } else {
                attention.append(.notice(entry, phases: phases(for: entry)))
            }
        }

        var details: [ActivityAccountResultRow] = []
        if fightRowID == nil, !fightLines.isEmpty { details.append(.phases(fightLines)) }
        var completed: [TaskKind] = []
        for entry in handled {
            guard let task = entry.task else { continue }
            let earlier = earlierFailuresByOutcome[entry.id] ?? []
            let notices = noticesByTask[task] ?? []
            // An older or more specific success message may contain the only evidence of its result.
            if task != .fight, entry.accountResultMessage == task.title + "已完成",
               entry.details?.isEmpty != false, earlier.isEmpty, notices.isEmpty {
                completed.append(task)
            } else {
                let row = ActivityAccountResultRow.outcome(entry, phases: phases(for: entry), notices: notices, earlierAttempts: earlier)
                if notices.isEmpty { details.append(row) } else { attention.append(row) }
            }
        }

        for task in account.supplementalTasks {
            let row = ActivityAccountResultRow.supplemental(task, phases: phases(for: task.entry))
            if task.kind == .unfinished { attention.append(row) } else { details.append(row) }
        }
        if !completed.isEmpty { details.append(.completed(completed)) }
        return attention + details
    }
}

enum ActivitySearch {
    static func matches(_ session: ActivitySession, query: String, title: String,
                        context: (LogEntry) -> String?) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        return title.localizedCaseInsensitiveContains(query) || session.entries.contains { entry in
            entry.message.localizedCaseInsensitiveContains(query)
                || entry.details?.localizedCaseInsensitiveContains(query) == true
                || entry.task?.title.localizedCaseInsensitiveContains(query) == true
                || entry.fightResult?.stage?.localizedCaseInsensitiveContains(query) == true
                || entry.executedFightPhases?.contains { $0.stage?.localizedCaseInsensitiveContains(query) == true } == true
                || context(entry)?.localizedCaseInsensitiveContains(query) == true
        }
    }
}
