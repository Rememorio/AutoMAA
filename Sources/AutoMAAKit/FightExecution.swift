import Foundation

public enum FightResultStatus: String, Codable, Sendable {
    case completed, unnecessary, unconfirmed, failed, manuallyHandled
}

public enum FightKind: String, Codable, Sendable {
    case regular, annihilation
}

public enum FightStopReason: String, Codable, Sendable {
    case insufficientSanity, timesLimit, weeklyLimit, confirmedWeeklyLimit, navigationUnavailable, stageUnavailable, missingRegularTarget, unexpectedStage, interruptedBattle, dropRecognitionFailed, missingEvidence, commandFailed

    public var title: String {
        switch self {
        case .insufficientSanity: "理智不足"
        case .timesLimit: "已达到指定次数"
        case .weeklyLimit: "本周剿灭奖励已满"
        case .confirmedWeeklyLimit: "已手动确认本周剿灭完成"
        case .navigationUnavailable: "未能确认剿灭入口；请检查本周奖励或关卡页面"
        case .stageUnavailable: "无法进入目标关卡；请检查开放情况或更换关卡"
        case .missingRegularTarget: "未找到可用的常规关卡，尚未开始作战"
        case .unexpectedStage: "实际作战与已确认的常规目标不符；请检查游戏与 MAA 资源"
        case .interruptedBattle: "作战中断，未能确认最终结果"
        case .dropRecognitionFailed: "未能识别结算掉落，作战次数可能不完整"
        case .missingEvidence: "未取得完整的作战结果"
        case .commandFailed: "MAA 执行失败，具体原因未确认"
        }
    }

    /// The cause as recorded at the time of a run, without instructions for a later review.
    public var recordedTitle: String {
        switch self {
        case .navigationUnavailable: "未能确认剿灭入口"
        case .stageUnavailable: "无法进入目标关卡"
        case .unexpectedStage: "实际关卡与常规目标不符"
        case .interruptedBattle: "作战中断"
        case .dropRecognitionFailed: "结算掉落未识别"
        case .missingEvidence: "缺少结算证据"
        default: title
        }
    }
}

public enum FightFailurePhase: String, Codable, Sendable {
    case navigation, battlePreparation, battleOrSettlement, unknown

    public var title: String {
        switch self {
        case .navigation: "选关阶段"
        case .battlePreparation: "开战准备阶段"
        case .battleOrSettlement: "作战或结算阶段"
        case .unknown: "失败阶段未确认"
        }
    }
}

public struct FightResult: Codable, Equatable, Sendable {
    public var status: FightResultStatus
    public var stage: String?
    public var times: Int
    public var reason: FightStopReason?
    public var totalDrops: String?
    public var kind: FightKind?
    public var unrecognizedSettlements: Int?
    public var missingDropRuns: Int?
    public var fallbackFrom: String?
    public var failurePhase: FightFailurePhase?
    public var retryBudget: FightRetryBudget?
    public var interruptedBatchSize: Int?

    public init(status: FightResultStatus, stage: String? = nil, times: Int = 0,
                reason: FightStopReason? = nil, totalDrops: String? = nil, kind: FightKind? = nil,
                unrecognizedSettlements: Int? = nil, fallbackFrom: String? = nil,
                failurePhase: FightFailurePhase? = nil, missingDropRuns: Int? = nil) {
        self.status = status
        self.stage = stage
        self.times = times
        self.reason = reason
        self.totalDrops = totalDrops
        self.kind = kind
        self.unrecognizedSettlements = unrecognizedSettlements
        self.fallbackFrom = fallbackFrom
        self.failurePhase = failurePhase
        self.missingDropRuns = missingDropRuns
    }

    public var isResolved: Bool { status == .completed || status == .unnecessary || status == .manuallyHandled }

    public var dropsSummary: String? {
        guard let totalDrops, !totalDrops.isEmpty else { return nil }
        return (missingDropRuns != nil || reason == .dropRecognitionFailed ? "已识别掉落：" : "总掉落：") + totalDrops
    }

    public var description: String { description(reasonTitle: reason?.title) }
    public var recordedDescription: String { description(reasonTitle: reason?.recordedTitle) }

    private func description(reasonTitle: String?) -> String {
        let label = switch status {
        case .completed: "已完成"
        case .unnecessary: reason == .navigationUnavailable ? "本次跳过" : "无需作战"
        case .unconfirmed: "结果未确认"
        case .failed: "失败"
        case .manuallyHandled: "已人工跳过"
        }
        let count: String
        if times > 0 {
            count = "（\(stage ?? "作战") × \((unrecognizedSettlements ?? 0) > 0 ? "至少 " : "")\(times)）"
        } else if !isResolved, let stage, !stage.isEmpty {
            count = "（目标：\(stage)）"
        } else {
            count = ""
        }
        let fallback = fallbackFrom.map { " · 临时换关（原目标：\($0.isEmpty ? "游戏当前/上次" : $0)）" } ?? ""
        let phase = !isResolved ? failurePhase.map { " · \($0.title)" } ?? "" : ""
        let missing = missingDropRuns.map { " · 其中 \($0) 次掉落未识别" } ?? ""
        return label + count + missing + phase + (reasonTitle.map { " · \($0)" } ?? "") + fallback
    }
}

/// Counts for one regular stage in one round. A nil uncertainty bound reserves the entire remainder.
public struct FightRetryBudget: Codable, Sendable, Equatable {
    public private(set) var limit: Int?
    public private(set) var confirmed: Int
    private var uncertain: Int?

    private init(limit: Int?, confirmed: Int, uncertain: Int?) {
        self.limit = limit
        self.confirmed = confirmed
        self.uncertain = uncertain
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        limit = try fields.decodeIfPresent(Int.self, forKey: .limit)
        confirmed = try fields.decode(Int.self, forKey: .confirmed)
        uncertain = try fields.decodeIfPresent(Int.self, forKey: .uncertain)
        guard confirmed >= 0, limit.map({ $0 >= 0 }) ?? true, uncertain.map({ $0 >= 0 }) ?? true else {
            throw DecodingError.dataCorruptedError(forKey: .confirmed, in: fields, debugDescription: "作战补跑次数无效")
        }
    }

    public var remaining: Int? { limit.map { max(0, $0 - confirmed) } }
    public var safeRemaining: Int? { remaining.map { max(0, $0 - (uncertain ?? $0)) } }
    public var requiresDecision: Bool { remaining != safeRemaining }

    public static func prior(to result: FightResult?, configuration: FightConfiguration) -> Self {
        let configuredLimit = configuration.usesCustomSettings ? configuration.times : nil
        if var recorded = result?.retryBudget {
            if let configuredLimit { recorded.limit = min(recorded.limit ?? configuredLimit, configuredLimit) }
            return recorded
        }
        return Self(limit: configuredLimit, confirmed: max(0, result?.times ?? 0),
                    uncertain: result?.status == .unconfirmed ? result?.interruptedBatchSize : 0)
    }

    /// Reserve everything this command could consume before sending it, so process death cannot renew the budget.
    func dispatching(times: Int?) -> Self {
        var next = self
        next.reserve(times)
        return next
    }

    func recording(_ result: FightResult, includingUncertain: Bool) -> Self {
        var next = self
        if includingUncertain, result.isResolved { next.uncertain = 0 }
        next.confirmed = Self.add(confirmed, max(result.times, 0))
        if result.status == .unconfirmed || (result.unrecognizedSettlements ?? 0) > 0 {
            next.reserve(result.interruptedBatchSize)
        }
        return next
    }

    private mutating func reserve(_ count: Int?) {
        guard let uncertain, let count else { self.uncertain = nil; return }
        self.uncertain = Self.add(max(0, uncertain), max(0, count))
    }

    private static func add(_ lhs: Int, _ rhs: Int) -> Int {
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? Int.max : sum
    }
}

public struct FightProgress: Codable, Equatable, Sendable {
    public var regularStage: String
    public var annihilation: FightResult?
    public var regular: FightResult?
    public var fallbackStage: String?
    public var regularManuallyHandledAt: Date?
    /// Older decisions without a scope were made for the whole game day.
    public var regularSkipIsRoundScoped: Bool?

    public init(regularStage: String) { self.regularStage = regularStage }

    public var isRegularHandled: Bool { regular?.isResolved == true || isRegularManuallyHandled }
    public var isRegularManuallyHandled: Bool {
        regularManuallyHandledAt != nil && regular?.status == .unconfirmed && regular?.kind != .annihilation
    }

    public var handledRegularResult: FightResult? {
        guard isRegularManuallyHandled, var result = regular else { return nil }
        result.status = .manuallyHandled
        return result
    }

    public static func needsAnnihilation(_ progress: Self?, weeklyStatus: WeeklyAnnihilationStatus) -> Bool {
        let continuingRegular = progress?.annihilation?.isResolved == true && progress?.isRegularHandled != true
        return (weeklyStatus == .pending || weeklyStatus == .unconfirmed) && !continuingRegular
    }

    public func canRunRegularWhileAnnihilationHeld(configuration: FightConfiguration) -> Bool {
        guard !isRegularHandled else { return false }
        guard let regular else { return true }
        guard regular.status == .unconfirmed else { return true }
        let target = fallbackStage ?? (regularStage.isEmpty ? regular.stage ?? "" : regularStage)
        guard regular.reason != .unexpectedStage,
              FightStagePolicy.regularStage(from: target, times: 1) != nil else { return false }
        let budget = FightRetryBudget.prior(to: regular, configuration: configuration)
        return !budget.requiresDecision || (budget.safeRemaining ?? 0) > 0
    }

    public var canReselectRegularStage: Bool {
        regular?.status == .failed && regular?.times == 0
            && (regular?.reason == .stageUnavailable || regular?.reason == .missingRegularTarget)
    }

    public var pendingStage: String {
        if let annihilation, !annihilation.isResolved { return "Annihilation" }
        return fallbackStage ?? regularStage
    }

    public mutating func reselectRegularStage(_ stage: String) {
        guard canReselectRegularStage else { return }
        regularStage = stage
        fallbackStage = nil
        regular = nil
    }
}

public struct WorkflowStep: Codable, Hashable, Sendable {
    public let planID: UUID
    public let clientID: UUID
    public let accountID: UUID
    public let task: TaskKind

    public init(planID: UUID, clientID: UUID, accountID: UUID, task: TaskKind) {
        self.planID = planID
        self.clientID = clientID
        self.accountID = accountID
        self.task = task
    }

    public var key: String { "\(planID)/\(clientID)/\(accountID)/\(task.rawValue)" }
}

/// Observations belong to one isolated maa-cli command, never a shared Core log.
struct FightObservation: Sendable {
    private enum DropReadback {
        case settlement, recognitionFailed, settlementClosed, returnedToStage
    }

    private(set) var stage: String?
    private(set) var times = 0
    private(set) var drops = FightDrops()
    private var awaitingSettlement = false
    private var insufficientSanity = false
    private var weeklyLimit = false
    private var navigationUnavailable = false
    private var offline = false
    private var chainFailed = false
    private var settlementKind: FightKind?
    private var kind: FightKind?
    private var nextSeries: Int?
    private var activeSeries: Int?
    private var nextFinished: Int?
    private var expectedFinished: Int?
    private var dropReadback: DropReadback?
    private var missingDropRuns = 0
    private var hasSettlementGap = false
    private var unrecognizedSettlements = 0
    private var sanityBeforeStage: Int?
    private(set) var sanityReading: SanityReading?
    private(set) var mayHaveChangedSanity = false
    private var lastSanityChangeAt: Date?
    private var reportedFightCount = 0
    private var hasReadingForFightTimes = false
    private var insufficientAtLastCheck = false
    private var timesLimit = false
    private var enteredFightLoop = false
    private var navigationFailed = false
    private var navigationStarted = false
    private var combatScreenObserved = false
    private var chainStarted = false
    private var chainCompleted = false
    private var chainStopped = false
    private var rejectedStage: String?

    func rejectedBeforeStart(_ stage: String) -> Bool {
        !stage.isEmpty && !chainStarted && rejectedStage == stage
    }

    mutating func consume(_ line: String) {
        if line.contains("[ERR]"), let marker = line.range(of: "Cannot set stage ") {
            rejectedStage = String(line[marker.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let marker = line.range(of: "Assistant::append_callback | "),
              let brace = line[marker.upperBound...].firstIndex(of: "{"),
              let data = String(line[brace...]).data(using: .utf8),
              let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              event["taskchain"] as? String == "Fight"
        else { return }
        let kind = line[marker.upperBound..<brace].trimmingCharacters(in: .whitespaces)
        let details = event["details"] as? [String: Any] ?? [:]
        let task = (details["task"] as? String ?? "").split(separator: "@").last.map(String.init) ?? ""
        observeSanity(kind: kind, event: event, details: details, task: task, prefix: line[..<marker.lowerBound])
        let inFightLoop = (event["first"] as? [String]) == ["FightBegin"]
        if task == "LastOrCurBattleBegin" || event["subtask"] as? String == "StageNavigationTask" {
            navigationStarted = true
        }
        if kind == "TaskChainStart" { chainStarted = true }
        if kind == "TaskChainCompleted" { chainCompleted = true }
        if kind == "TaskChainStopped" { chainStopped = true }
        if inFightLoop || ["FightTimes", "StageDrops"].contains(event["what"] as? String ?? "") { enteredFightLoop = true }
        if ["StartButton2", "AnnihilationConfirm", "PRTS1", "PRTS2", "PRTS3", "EndOfAction", "EndOfActionAnnihilation"].contains(task) {
            combatScreenObserved = true
        }
        if kind == "SubTaskError" {
            if event["subtask"] as? String == "CheckStageValid" {
                expectedFinished = nil
                if missingDropRuns > 0 { hasSettlementGap = true }
            }
            if dropReadback == .settlement, event["subtask"] as? String == "RecognizeDrops",
               event["why"] as? String == "drop recognition error" {
                dropReadback = .recognitionFailed
                awaitingSettlement = true
            }
            let first = event["first"] as? [String]
            let previous = (event["pre_task"] as? String ?? "").split(separator: "@").last.map(String.init)
            if event["subtask"] as? String == "StageNavigationTask"
                || (event["subtask"] as? String == "ProcessTask" && first == ["LastOrCurBattleBegin"] && previous == "GoLastBattle") {
                navigationFailed = true
            }
        }
        if kind == "TaskChainError" || kind == "TaskChainStopped" { chainFailed = true }
        if kind == "SubTaskStart" {
            if task == "OfflineConfirm" { offline = true }
            if task == "StartButton2" || task == "AnnihilationConfirm" {
                if awaitingSettlement { hasSettlementGap = true }
                dropReadback = nil
                expectedFinished = nil
                if task == "StartButton2", chainStarted, !chainCompleted, !hasSettlementGap,
                   unrecognizedSettlements == 0, nextFinished == times + missingDropRuns, let nextSeries {
                    expectedFinished = times + missingDropRuns + nextSeries
                }
                awaitingSettlement = true
                settlementKind = nil
                activeSeries = nextSeries
                nextSeries = nil
                nextFinished = nil
                insufficientAtLastCheck = false
            }
            if inFightLoop, task == "NoStone" || task == "CloseStonePageExceeded" { insufficientSanity = true }
        }
        if kind == "SubTaskError", let first = event["first"] as? [String],
           first == ["Annihilation"], (event["pre_task"] as? String ?? "").isEmpty {
            navigationUnavailable = true
        }
        // Core's drop plugin runs before SubTaskCompleted is forwarded; capture the recognized settlement at start.
        if kind == "SubTaskStart", event["subtask"] as? String == "ProcessTask" {
            if task == "EndOfActionAnnihilation" {
                settlementKind = .annihilation
                dropReadback = nil
                expectedFinished = nil
            }
            if task == "EndOfAction" {
                settlementKind = .regular
                if inFightLoop { dropReadback = .settlement }
            }
        }
        if kind == "SubTaskCompleted", task == "EndOfAction", inFightLoop,
           event["subtask"] as? String == "ProcessTask", dropReadback == .recognitionFailed {
            dropReadback = .settlementClosed
        }
        guard kind == "SubTaskExtraInfo" else { return }
        if event["what"] as? String == "SanityBeforeStage" {
            sanityBeforeStage = (details["current_sanity"] as? Int).flatMap { $0 >= 0 ? $0 : nil }
            if dropReadback == .settlementClosed, sanityBeforeStage != nil { dropReadback = .returnedToStage }
            insufficientAtLastCheck = false
        }
        if event["what"] as? String == "FightTimes" {
            insufficientAtLastCheck = false
            nextFinished = details["times_finished"] as? Int
            // Core increments this counter at EndOfAction. Require an independent return to the stage as well.
            if dropReadback == .returnedToStage, !chainCompleted, let expectedFinished,
               nextFinished == expectedFinished, let activeSeries, self.kind != .annihilation {
                missingDropRuns += activeSeries
                self.kind = .regular
                awaitingSettlement = false
                self.activeSeries = nil
                settlementKind = nil
                dropReadback = nil
            }
            expectedFinished = nil
            nextSeries = (details["series"] as? Int).flatMap { (1...10).contains($0) ? $0 : nil }
            if let sanity = sanityBeforeStage, let series = nextSeries,
               let cost = details["sanity_cost"] as? Int, cost > 0, cost % series == 0 {
                insufficientAtLastCheck = sanity < cost / series
            }
            sanityBeforeStage = nil
            timesLimit = details["finished"] as? Bool == true
        }
        if inFightLoop, event["what"] as? String == "ExceededLimit",
           ["MedicineConfirm", "StoneConfirm"].contains(task) { insufficientSanity = true }
        guard event["what"] as? String == "StageDrops" else { return }
        let limit = details["annihilation_weekly_process"] as? [Int]
        let hasWeeklyProgress = limit.map { $0.count == 2 && $0[0] >= 0 && $0[1] > 0 } == true
        if details["stage"] is [String: Any], let items = details["drops"] as? [[String: Any]] {
            // Only drops describe this settlement. The stats array is cumulative.
            for item in items.prefix(128) {
                if let id = item["itemId"] as? String, let quantity = Self.coreInteger(item["quantity"]) {
                    drops.add(id, quantity: quantity)
                }
            }
            if missingDropRuns > 0, !awaitingSettlement { hasSettlementGap = true }
            dropReadback = nil
            expectedFinished = nil
            // Pair the batch size with its settlement; a CLI start count alone is never completion evidence.
            let recognized = (details["cur_times"] as? Int).flatMap { (1...10).contains($0) ? $0 : nil }
            let count = recognized ?? activeSeries ?? (hasWeeklyProgress || settlementKind == .annihilation ? 1 : nil)
            times += count ?? 1
            if count == nil { unrecognizedSettlements += 1 }
            let value = (details["stage"] as? [String: Any])?["stageCode"] as? String
            stage = value?.isEmpty == false ? value : nil
            self.kind = hasWeeklyProgress ? .annihilation : settlementKind
            settlementKind = nil
            awaitingSettlement = false
            activeSeries = nil
        }
        if hasWeeklyProgress, let limit, limit[0] >= limit[1] { weeklyLimit = true }
    }

    private static let sanityChangingTasks: Set<String> = [
        "StartButton2", "StartButton2TryAgain", "AnnihilationConfirm", "AnnihilationPrtsRecordConfirm",
        "PRTS1", "PRTS2", "PRTS3", "EndOfAction", "EndOfActionAnnihilation", "FightMissionFailed",
        "FightMissionFailedAndStop", "AbandonAction", "OfflineConfirmAfterBattle", "CheckLevelUp",
        "MedicineConfirm", "ExpiringMedicineConfirm", "MedicineConfirmed", "StoneConfirm"
    ]

    private mutating func observeSanity(kind: String, event: [String: Any], details: [String: Any],
                                        task: String, prefix: Substring) {
        guard !chainCompleted, !chainFailed else { return }
        let subtask = event["subtask"] as? String
        let what = event["what"] as? String
        let isReading = kind == "SubTaskExtraInfo" && what == "SanityBeforeStage"
            && (subtask == nil || subtask == "FightTimesTask")
        let isFightTimes = kind == "SubTaskExtraInfo" && what == "FightTimes"
            && (subtask == nil || subtask == "FightTimesTask")
        let mayChange: Bool = switch kind {
        case "SubTaskStart", "SubTaskCompleted":
            (subtask == nil || subtask == "ProcessTask") && Self.sanityChangingTasks.contains(task)
        case "SubTaskExtraInfo":
            what == "StageDrops" || what == "StageQueueMissionCompleted" || what == "UseMedicine"
        case "SubTaskError":
            subtask == "RecognizeDrops" || subtask == "CheckStageValid"
        default: false
        }
        guard isReading || mayChange || isFightTimes else { return }
        // The callback marker must begin a log message. OCR and other diagnostic text may quote it.
        guard prefix.isEmpty || prefix.wholeMatch(of: #/(?:\[[^\[\]\r\n]+\]\s*)+/#) != nil else { return }
        let loggedAt = prefix.firstIndex(of: "]").flatMap { Self.coreTimestamp(String(prefix.dropFirst()[..<$0])) }
        var unobservedFights = false
        if isFightTimes {
            // Core reports the cumulative count just after the stage reading, even when no next battle starts.
            if let finished = Self.coreInteger(details["times_finished"]), finished > reportedFightCount {
                reportedFightCount = finished
                mayHaveChangedSanity = true
                unobservedFights = !hasReadingForFightTimes
            }
            hasReadingForFightTimes = false
        }
        if mayChange || unobservedFights {
            mayHaveChangedSanity = true
            hasReadingForFightTimes = false
            sanityReading?.isReliable = false
            if let loggedAt { lastSanityChangeAt = max(lastSanityChangeAt ?? loggedAt, loggedAt) }
            return
        }
        guard isReading else { return }
        hasReadingForFightTimes = false
        guard let current = Self.coreInteger(details["current_sanity"]),
              let maximum = Self.coreInteger(details["max_sanity"]),
              SanityReading.isValid(current: current, maximum: maximum),
              let timestamp = details["report_time"] as? String,
              let observedAt = Self.coreTimestamp(timestamp), observedAt <= Date(),
              loggedAt.map({ observedAt <= $0 }) ?? true,
              lastSanityChangeAt.map({ observedAt >= $0 }) ?? true,
              sanityReading.map({ observedAt > $0.observedAt }) ?? true else { return }
        sanityReading = SanityReading(current: current, maximum: maximum, observedAt: observedAt)
        hasReadingForFightTimes = true
    }

    private static func coreInteger(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              !["f", "d"].contains(String(cString: number.objCType)),
              let value = Int32(exactly: number) else { return nil }
        return Int(value)
    }

    private static let coreDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    private static func coreTimestamp(_ text: String) -> Date? {
        guard text.utf8.count == 23, let date = coreDateFormatter.date(from: text),
              coreDateFormatter.string(from: date) == text else { return nil }
        return date
    }

    func result(for command: CommandResult, configuredStage: String?, cancelled: Bool = false) -> FightResult {
        let summary = MAAOutputSummaryParser.fightSummary(in: command.combinedOutput)
        let interrupted = cancelled || command.cancelled || command.timedOut || chainStopped || offline
            || StartupFailureClassifier.isGameOffline(command.combinedOutput)
        let confirmedWithoutDrops = missingDropRuns > 0 && chainCompleted && !chainFailed && !interrupted && !hasSettlementGap
            && command.exitCode == 0 && configuredStage.map(FightStagePolicy.isAnnihilation) != true && kind == .regular
        let count = times + (confirmedWithoutDrops ? missingDropRuns : 0)
        let stage = count > 0 ? stage : summary?.stage ?? configuredStage
        // An explicit annihilation command can conservatively require recovery even on older callbacks.
        let kind = kind ?? (configuredStage.map(FightStagePolicy.isAnnihilation) == true ? .annihilation : nil)
        func result(_ status: FightResultStatus, _ reason: FightStopReason? = nil) -> FightResult {
            var value = FightResult(status: status, stage: stage, times: count, reason: reason, totalDrops: summary?.totalDrops, kind: kind,
                        unrecognizedSettlements: unrecognizedSettlements > 0 ? unrecognizedSettlements : nil,
                        failurePhase: status == .failed || status == .unconfirmed ? failurePhase : nil,
                        missingDropRuns: confirmedWithoutDrops ? missingDropRuns : nil)
            if status == .unconfirmed, awaitingSettlement, !hasSettlementGap, missingDropRuns == 0,
               let activeSeries, expectedFinished == count + activeSeries,
               (summary?.times ?? 0) <= count + activeSeries {
                value.interruptedBatchSize = activeSeries
            }
            return value
        }
        if interrupted || hasSettlementGap || (missingDropRuns > 0 && !confirmedWithoutDrops) {
            return result(.unconfirmed, .interruptedBattle)
        }
        if awaitingSettlement {
            let unreadDrops = dropReadback != nil && dropReadback != .settlement
            return result(.unconfirmed, unreadDrops && chainCompleted && !chainFailed && command.exitCode == 0
                          ? .dropRecognitionFailed : .interruptedBattle)
        }
        if let configuredStage, rejectedBeforeStart(configuredStage),
           !enteredFightLoop, !combatScreenObserved, count == 0, (summary?.times ?? 0) == 0,
           command.exitCode != 0, kind != .annihilation {
            return result(.failed, .stageUnavailable)
        }
        if chainStarted, navigationFailed, !enteredFightLoop, !combatScreenObserved, count == 0, (summary?.times ?? 0) == 0,
           !navigationUnavailable, kind != .annihilation {
            return result(.failed, .stageUnavailable)
        }
        if command.exitCode != 0 || chainFailed {
            return count > 0 || (summary?.times ?? 0) > 0
                ? result(.unconfirmed, .interruptedBattle) : result(.failed, .commandFailed)
        }
        if navigationUnavailable {
            let neverEnteredBattle = chainStarted && chainCompleted && !enteredFightLoop && !combatScreenObserved
                && count == 0 && (summary?.times ?? 0) == 0
            return result(neverEnteredBattle ? .unnecessary : .unconfirmed, .navigationUnavailable)
        }
        if kind == .annihilation, let configuredStage,
           FightStagePolicy.regularStage(from: configuredStage, times: 1) != nil {
            return result(.unconfirmed, .unexpectedStage)
        }
        let insufficient = insufficientSanity || insufficientAtLastCheck
        if count > 0 { return result(.completed, weeklyLimit ? .weeklyLimit : timesLimit ? .timesLimit : insufficient ? .insufficientSanity : nil) }
        if weeklyLimit { return result(.unnecessary, .weeklyLimit) }
        if timesLimit { return result(.unnecessary, .timesLimit) }
        if insufficient { return result(.unnecessary, .insufficientSanity) }
        return result(.unconfirmed, .missingEvidence)
    }

    private var failurePhase: FightFailurePhase {
        if combatScreenObserved || awaitingSettlement || times > 0 { return .battleOrSettlement }
        if enteredFightLoop { return .battlePreparation }
        if navigationStarted || navigationFailed || rejectedStage != nil { return .navigation }
        return .unknown
    }
}

struct FightCommandEvidence: Sendable {
    var observation = FightObservation()
    var callbacks = ""

    static func read(from root: URL) -> Self {
        var result = Self()
        for name in ["asst.bak.log", "asst.log"] {
            let url = root.appending(path: "debug/\(name)")
            guard let handle = try? FileHandle(forReadingFrom: url) else { continue }
            defer { try? handle.close() }
            var pending = Data()
            while let data = try? handle.read(upToCount: 65_536), !data.isEmpty {
                pending.append(data)
                while let newline = pending.firstIndex(of: 10) {
                    let line = String(decoding: pending[..<newline], as: UTF8.self)
                    pending.removeSubrange(...newline)
                    result.observation.consume(line)
                    guard line.contains("Assistant::append_callback | ")
                        || (line.contains("[ERR]") && line.contains("Cannot set stage ")) else { continue }
                    result.callbacks += line + "\n"
                    if result.callbacks.utf8.count > 131_072 { result.callbacks = String(result.callbacks.suffix(65_536)) }
                }
                if pending.count > 1_048_576 { pending.removeAll() }
            }
        }
        return result
    }
}

extension ExecutionState {
    public func needsFightConfirmation(_ key: String) -> Bool {
        guard fightResults?[key]?.status == .unconfirmed else { return false }
        if let progress = fightProgress?[key], progress.annihilation?.isResolved == true, progress.regular == nil { return false }
        return true
    }

    public func isResolved(_ key: String) -> Bool {
        if let result = fightResults?[key] { return result.isResolved }
        return completedSteps.contains(key)
    }

    public mutating func record(_ result: FightResult, for key: String, at date: Date = Date()) {
        if fightResults == nil { fightResults = [:] }
        fightResults?[key] = result
        if result.status == .completed { completedSteps.insert(key) }
        else { completedSteps.remove(key) }
        updatedAt = date
    }
}

public struct PlanContinuation: Equatable, Sendable {
    public var pending = 0
    public var unconfirmed = 0
    public var resolved = 0
    public var manuallyHandled = 0
    public var completionTitle: String { manuallyHandled > 0 ? "本轮已处理" : "本轮已完成" }
    public var roundID: UUID?
    public var roundsToday = 0
    public var newRoundTasks = 0
    public var hasStarted = false
    public var hasExpiredScope = false
    public var pendingItems: [PendingWorkflowItem] = []
    public var fightRecoveryItems: [FightRecoveryItem] = []
    public private(set) var currentDayUnconfirmed = 0
    public private(set) var remainingAccountCount = 0
    public var remainingCount: Int { pending + currentDayUnconfirmed }
    public var resumableRoundID: UUID? { hasStarted && remainingCount > 0 ? roundID : nil }
    public var retryDecisionItems: [FightRecoveryItem] {
        fightRecoveryItems.filter { $0.belongsToCurrentDay && $0.requiresRetryDecision }
    }
    public var needsChoiceToContinue: Bool {
        let uncertain = retryDecisionItems
        return !uncertain.isEmpty && remainingCount == uncertain.count && !uncertain.contains(where: \.canRetrySafely)
    }

    public var hasPendingWork: Bool { resumableRoundID != nil || !fightRecoveryItems.isEmpty }

    public init(configuration: AppConfiguration, planID: UUID, state: ExecutionState, history: [LogEntry],
                weeklyAnnihilation: WeeklyAnnihilationState = .init(), stageMemory: FightStageMemory = .init(),
                now: Date = Date(), calendar: Calendar = .current, roundID: UUID? = nil) {
        guard let plan = configuration.plans.first(where: { $0.id == planID }) else { return }
        let round = state.currentRound(for: planID)
        if let roundID, round?.id != roundID {
            hasExpiredScope = true
            return
        }
        self.roundID = round?.id
        roundsToday = round.map { calendar.isDate($0.startedAt, inSameDayAs: now) ? $0.number : 0 } ?? 0
        var state = state.forGameDays(of: configuration.clients, at: now, calendar: calendar)
        state.prepareWeeklyAnnihilation(plan: plan, clients: configuration.clients, weekly: weeklyAnnihilation, at: now)
        let planHistory = history.filter { $0.planID == planID && (round == nil || $0.roundID == round?.id) }
        for client in configuration.clients where client.enabled && client.accounts.contains(where: plan.includes) {
            let includesDay = round.map { GameDay.contains($0.startedAt, for: client.kind, at: now) } ?? true
            let includesWeek = round.map {
                GameWeek(client: client.kind, at: $0.startedAt).start == GameWeek(client: client.kind, at: now).start
            } ?? true
            hasExpiredScope = hasExpiredScope || !includesDay
            let clientHistory = planHistory.filter { GameDay.contains($0.timestamp, for: client.kind, at: now) }
            hasStarted = hasStarted || (includesDay && round != nil)
            for account in client.accounts.filter(plan.includes) {
                let previousCount = remainingCount
                for task in plan.enabledTasks {
                    let step = WorkflowStep(planID: planID, clientID: client.id, accountID: account.id, task: task)
                    let key = step.key
                    let progress = state.fightProgress?[key]
                    let result = state.fightResults?[key]
                    let needsReview = state.needsFightConfirmation(key)
                    let missingTargetResolved = result?.reason == .missingRegularTarget
                        && FightStagePolicy.canResumeWithoutSettingRegularTarget(
                            in: plan.fight, memory: stageMemory, clientID: client.id, accountID: account.id, progress: progress)
                    if needsReview { unconfirmed += 1 }
                    if includesDay {
                        if needsReview { currentDayUnconfirmed += 1 }
                        hasStarted = hasStarted || result != nil || progress != nil
                        if progress?.isRegularManuallyHandled == true { manuallyHandled += 1 }
                        if state.isResolved(key) { resolved += 1 }
                    }
                    let weeklyStatus = weeklyAnnihilation.status(for: plan.fight.weeklyAnnihilation,
                                                                client: client, accountID: account.id, at: now)
                    if task != .fight || progress?.isRegularManuallyHandled != true
                        || progress?.regularSkipIsRoundScoped == true || weeklyStatus == .pending {
                        newRoundTasks += 1
                    }
                    let entry = weeklyAnnihilation.entry(clientID: client.id, accountID: account.id)
                    if includesDay, !state.isResolved(key), !needsReview {
                        pending += 1
                        let hasWeeklyPolicy = task == .fight && plan.fight.weeklyAnnihilation.enabled
                        var targets: [ContinuationTarget] = []
                        if hasWeeklyPolicy {
                            if FightProgress.needsAnnihilation(progress, weeklyStatus: weeklyStatus) {
                                targets.append(.weeklyAnnihilation)
                            }
                            if progress?.isRegularHandled != true { targets.append(.regularFight) }
                        } else { targets = [.task] }
                        let currentEntry = entry?.clientKind == client.kind
                            && entry?.weekStart == GameWeek(client: client.kind, at: now).start
                        let reason: FightStopReason?
                        switch targets.first {
                        case .weeklyAnnihilation: reason = currentEntry ? entry?.result.reason : nil
                        case .regularFight: reason = progress?.regular?.reason
                        default: reason = result?.reason
                        }
                        let lastAttempt = clientHistory.last {
                            $0.clientID == client.id && $0.accountID == account.id && $0.task == task
                        }
                        pendingItems.append(.init(step: step, targets: targets, reason: missingTargetResolved ? nil : reason,
                                                  lastFailure: !missingTargetResolved && lastAttempt?.level == .error ? lastAttempt?.message : nil))
                    }
                    if task == .fight {
                        let canConfirm = includesWeek && plan.fight.weeklyAnnihilation.enabled
                            && weeklyAnnihilation.canConfirmComplete(client: client, accountID: account.id, at: now)
                        let needsAttention = needsReview || (includesDay && result?.status == .failed && !missingTargetResolved)
                        if let result = needsAttention ? result : canConfirm ? entry?.result : nil {
                            let uncertainAnnihilation = needsReview && (progress?.annihilation?.status == .unconfirmed
                                || result.kind == .annihilation || FightStagePolicy.isAnnihilation(result.stage ?? ""))
                            let regular = progress?.regular ?? (uncertainAnnihilation ? nil : result)
                            let budget: FightRetryBudget? = regular.flatMap { phase in
                                guard !phase.isResolved, phase.kind != .annihilation,
                                      !FightStagePolicy.isAnnihilation(phase.stage ?? "") else { return nil }
                                return FightRetryBudget.prior(to: phase, configuration: plan.fight)
                            }
                            let dispatched = progress?.fallbackStage ?? progress?.regularStage ?? ""
                            let regularStage = dispatched.isEmpty
                                ? FightStagePolicy.regularStage(from: regular?.stage ?? "", times: 1) ?? "" : dispatched
                            let retryStage = uncertainAnnihilation || FightProgress.needsAnnihilation(progress, weeklyStatus: weeklyStatus)
                                ? "Annihilation" : regularStage
                            let unknownTarget = regular?.status == .unconfirmed
                                && (regular?.reason == .unexpectedStage || regularStage.isEmpty)
                            fightRecoveryItems.append(.init(
                                step: step, result: result, roundID: round?.id, clientKind: client.kind,
                                gameDayStart: GameDay.start(for: client.kind, at: now),
                                weeklyAttempt: plan.fight.weeklyAnnihilation.enabled ? entry : nil,
                                canConfirmWeeklyCompletion: canConfirm, retryStage: retryStage,
                                canHandleRegularWithoutRetry: state.canHandleRegularWithoutRetry(key, expected: result),
                                retryBudget: budget, hasUncertainAnnihilation: uncertainAnnihilation,
                                hasUncertainTarget: unknownTarget,
                                canRunRegularWhileAnnihilationHeld: uncertainAnnihilation
                                    && (progress?.canRunRegularWhileAnnihilationHeld(configuration: plan.fight) ?? true),
                                belongsToCurrentDay: includesDay
                            ))
                        }
                    }
                }
                if remainingCount > previousCount { remainingAccountCount += 1 }
            }
        }
        hasStarted = hasStarted || resolved > 0 || unconfirmed > 0
    }
}

public enum ContinuationTarget: Equatable, Sendable {
    case task, weeklyAnnihilation, regularFight
}

public struct PendingWorkflowItem: Equatable, Identifiable, Sendable {
    public let step: WorkflowStep
    public let targets: [ContinuationTarget]
    public let reason: FightStopReason?
    public let lastFailure: String?

    public var id: String { step.key }
    public var title: String {
        targets.map {
            switch $0 {
            case .task: step.task.title
            case .weeklyAnnihilation: "本周剿灭"
            case .regularFight: "常规作战"
            }
        }.joined(separator: "、")
    }
    public var detail: String? {
        if targets == [.weeklyAnnihilation] {
            return reason == .insufficientSanity
                ? "上次理智不足，理智恢复后可继续打剿灭。"
                : [reason?.recordedTitle, "下次继续打本周剿灭，已完成的日常会跳过。"].compactMap { $0 }.joined(separator: "。")
        }
        if let reason { return reason.title }
        return lastFailure ?? "尚未处理；下次运行将继续此项。"
    }
}

public struct FightRecoveryItem: Equatable, Identifiable, Sendable {
    public let step: WorkflowStep
    public let result: FightResult
    public let roundID: UUID?
    public let clientKind: ClientKind
    public let gameDayStart: Date
    public let weeklyAttempt: WeeklyAnnihilationEntry?
    public let canConfirmWeeklyCompletion: Bool
    public let retryStage: String
    public let canHandleRegularWithoutRetry: Bool
    public var retryBudget: FightRetryBudget?
    public var hasUncertainAnnihilation = false
    public var hasUncertainTarget = false
    public var canRunRegularWhileAnnihilationHeld = false
    public var belongsToCurrentDay = true

    public var requiresRetryDecision: Bool {
        hasUncertainAnnihilation || hasUncertainTarget || retryBudget?.requiresDecision == true
    }

    public var canRetrySafely: Bool {
        if hasUncertainAnnihilation { return canRunRegularWhileAnnihilationHeld }
        guard !hasUncertainTarget else { return false }
        guard let retryBudget, retryBudget.requiresDecision else { return true }
        return (retryBudget.safeRemaining ?? 0) > 0
    }

    public var id: String { step.key }
    func matches(_ state: ExecutionState, client: ClientConfiguration, at date: Date) -> Bool {
        client.enabled && client.id == step.clientID && client.kind == clientKind
            && client.accounts.contains { $0.id == step.accountID && $0.enabled }
            && state.currentRound(for: step.planID)?.id == roundID
            && GameDay.start(for: client.kind, at: date) == gameDayStart
    }

    public var isWeeklyResult: Bool {
        result.reason == .navigationUnavailable || result.kind == .annihilation
            || FightStagePolicy.isAnnihilation(result.stage ?? "")
    }

    public var title: String {
        switch result.reason {
        case .missingRegularTarget: "还没有常规关卡"
        case .navigationUnavailable: "上次没能进入剿灭"
        case .interruptedBattle: "上次中途停止"
        case .stageUnavailable: "上次没能进入目标关卡"
        case .unexpectedStage: "上次进入的关卡与目标不符"
        case .missingEvidence, .dropRecognitionFailed: "上次的结算记录不完整"
        default: isWeeklyResult ? "上次剿灭没有完成" : "上次作战没有完成"
        }
    }
}

struct FightPersistenceError: LocalizedError {
    let details: String
    var errorDescription: String? { "作战记录保存失败，流程已停止：" + details }
}
