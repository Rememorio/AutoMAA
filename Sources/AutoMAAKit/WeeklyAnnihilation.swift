import Foundation

public struct WeeklyAnnihilationConfiguration: Codable, Equatable, Sendable {
    public var enabled = false
    public var startDay = ScheduleWeekday.monday

    public init(enabled: Bool = false, startDay: ScheduleWeekday = .monday) {
        self.enabled = enabled
        self.startDay = startDay
    }
}

public struct GameWeek: Equatable, Sendable {
    public let start: Date
    public let weekday: ScheduleWeekday

    public init(client: ClientKind, at date: Date) {
        let calendar = GameDay.calendar(for: client)
        let day = (calendar.component(.weekday, from: date) + 5) % 7
        weekday = ScheduleWeekday.allCases[day]
        start = calendar.date(byAdding: .day, value: -day, to: calendar.startOfDay(for: date))!
    }

    public func hasReached(_ day: ScheduleWeekday) -> Bool {
        (weekday.calendarValue + 5) % 7 >= (day.calendarValue + 5) % 7
    }
}

public enum WeeklyAnnihilationStatus: Equatable, Sendable {
    case disabled, notStarted, pending, completed, unconfirmed

    public var title: String {
        switch self {
        case .disabled: "未启用"
        case .notStarted: "未到开始日"
        case .pending: "本周未完成"
        case .completed: "本周已满"
        case .unconfirmed: "本周奖励进度未知"
        }
    }
}

public struct WeeklyAnnihilationEntry: Codable, Equatable, Sendable {
    public let clientID: UUID
    public let accountID: UUID
    public let clientKind: ClientKind
    public let weekStart: Date
    public let result: FightResult
    public let updatedAt: Date

    public var isComplete: Bool {
        result.isResolved && (result.reason == .weeklyLimit || result.reason == .confirmedWeeklyLimit)
    }
}

public struct WeeklyAnnihilationState: Codable, Equatable, Sendable {
    public var entries: [WeeklyAnnihilationEntry] = []

    public init() {}

    public func entry(clientID: UUID, accountID: UUID) -> WeeklyAnnihilationEntry? {
        entries.first { $0.clientID == clientID && $0.accountID == accountID }
    }

    func uncertainAttempt(client: ClientConfiguration, accountID: UUID, at date: Date) -> WeeklyAnnihilationEntry? {
        guard let entry = entry(clientID: client.id, accountID: accountID),
              entry.clientKind == client.kind, entry.weekStart == GameWeek(client: client.kind, at: date).start,
              entry.result.status == .unconfirmed else { return nil }
        return entry
    }

    public func status(for configuration: WeeklyAnnihilationConfiguration, client: ClientConfiguration,
                       accountID: UUID, at date: Date = Date()) -> WeeklyAnnihilationStatus {
        guard configuration.enabled else { return .disabled }
        let week = GameWeek(client: client.kind, at: date)
        if let entry = entry(clientID: client.id, accountID: accountID),
           entry.clientKind == client.kind, entry.weekStart == week.start {
            if entry.result.status == .unconfirmed { return .unconfirmed }
            if entry.isComplete { return .completed }
        }
        return week.hasReached(configuration.startDay) ? .pending : .notStarted
    }

    public func canConfirmComplete(client: ClientConfiguration, accountID: UUID, at date: Date = Date()) -> Bool {
        guard let entry = entry(clientID: client.id, accountID: accountID) else { return false }
        return entry.clientKind == client.kind && entry.weekStart == GameWeek(client: client.kind, at: date).start
            && [.unconfirmed, .unnecessary].contains(entry.result.status)
            && entry.result.times == 0 && entry.result.reason == .navigationUnavailable
    }

    public mutating func record(_ result: FightResult, client: ClientConfiguration, accountID: UUID,
                                weekStart: Date, at date: Date = Date()) {
        entries.removeAll { $0.clientID == client.id && $0.accountID == accountID }
        entries.append(.init(clientID: client.id, accountID: accountID, clientKind: client.kind,
                             weekStart: weekStart, result: result, updatedAt: date))
        entries.sort { ($0.clientID.uuidString, $0.accountID.uuidString) < ($1.clientID.uuidString, $1.accountID.uuidString) }
    }
}

public struct WeeklyAnnihilationStore: Sendable {
    public let directories: AppDirectories

    public init(directories: AppDirectories = .init()) { self.directories = directories }

    public func load() throws -> WeeklyAnnihilationState {
        guard FileManager.default.fileExists(atPath: directories.weeklyAnnihilation.path) else { return .init() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let state = try decoder.decode(WeeklyAnnihilationState.self, from: Data(contentsOf: directories.weeklyAnnihilation))
        try validate(state)
        return state
    }

    public func save(_ state: WeeklyAnnihilationState) throws {
        try validate(state)
        try directories.prepare()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(state).write(to: directories.weeklyAnnihilation, options: .atomic)
    }

    /// A confirmation updates only the weekly record; it never dispatches a workflow.
    @discardableResult
    public func confirmComplete(_ item: FightRecoveryItem, client: ClientConfiguration, at date: Date = Date()) throws -> WeeklyAnnihilationState {
        try confirmComplete(client: client, accountID: item.step.accountID, at: date, review: item)
    }

    @discardableResult
    public func confirmComplete(client: ClientConfiguration, accountID: UUID, at date: Date = Date()) throws -> WeeklyAnnihilationState {
        try confirmComplete(client: client, accountID: accountID, at: date, review: nil)
    }

    private func confirmComplete(client: ClientConfiguration, accountID: UUID, at date: Date,
                                 review: FightRecoveryItem?) throws -> WeeklyAnnihilationState {
        try directories.prepare()
        let lock = try ProcessLock(url: directories.lock)
        return try withExtendedLifetime(lock) {
            var state = try load()
            guard state.canConfirmComplete(client: client, accountID: accountID, at: date) else {
                throw WeeklyAnnihilationConfirmationError.noCurrentAttempt
            }
            if let review {
                let execution = try ExecutionStateStore(directories: directories).loadForExecution()
                guard review.canConfirmWeeklyCompletion, review.matches(execution, client: client, at: date),
                      review.weeklyAttempt == state.entry(clientID: client.id, accountID: accountID) else {
                    throw WeeklyAnnihilationConfirmationError.noCurrentAttempt
                }
            }
            state.record(.init(status: .unnecessary, stage: "Annihilation", reason: .confirmedWeeklyLimit),
                         client: client, accountID: accountID, weekStart: GameWeek(client: client.kind, at: date).start, at: date)
            try save(state)
            return state
        }
    }

    private func validate(_ state: WeeklyAnnihilationState) throws {
        var keys: Set<String> = []
        for entry in state.entries {
            guard keys.insert("\(entry.clientID)/\(entry.accountID)").inserted,
                  entry.weekStart == GameWeek(client: entry.clientKind, at: entry.weekStart).start,
                  entry.result.times >= 0 else {
                throw FightPersistenceError(details: "每周剿灭记录包含无效或重复的账号数据")
            }
        }
    }
}

public enum WeeklyAnnihilationConfirmationError: LocalizedError {
    case noCurrentAttempt

    public var errorDescription: String? { "本周剿灭状态已变化，请刷新后重新检查" }
}

extension ExecutionState {
    /// A settled regular fight leaves the combined step open while its weekly phase is uncertain.
    mutating func recordFightCheckpoint(_ result: FightResult, for key: String, at date: Date) {
        if result.isResolved, let weekly = fightProgress?[key]?.annihilation, weekly.status == .unconfirmed {
            record(weekly, for: key, at: date)
        } else {
            record(result, for: key, at: date)
        }
    }

    /// Derive executable work without erasing the independent daily regular-stage checkpoint.
    public mutating func prepareWeeklyAnnihilation(plan: AutomationPlan, clients: [ClientConfiguration],
                                                   weekly: WeeklyAnnihilationState, at date: Date = Date()) {
        guard plan.fight.enabled else { return }
        for client in clients where client.enabled {
            for account in client.accounts.filter(plan.includes) {
                let key = WorkflowStep(planID: plan.id, clientID: client.id, accountID: account.id, task: .fight).key
                let status = weekly.status(for: plan.fight.weeklyAnnihilation, client: client, accountID: account.id, at: date)
                if status == .disabled, plan.fight.usesCustomSettings, plan.fight.stageStrategy == .fixed,
                   FightStagePolicy.isAnnihilation(plan.fight.stage),
                   let attempt = weekly.uncertainAttempt(client: client, accountID: account.id, at: date) {
                    // A fixed annihilation is a single task, even without the weekly-first option.
                    var progress = FightProgress(regularStage: plan.fight.stage)
                    var result = attempt.result
                    result.kind = .annihilation
                    progress.regular = result
                    if fightProgress == nil { fightProgress = [:] }
                    fightProgress?[key] = progress
                    record(result, for: key, at: date)
                } else if status == .disabled, var progress = fightProgress?[key], progress.annihilation?.status == .unconfirmed {
                    progress.annihilation = nil
                    fightProgress?[key] = progress
                    if let regular = progress.handledRegularResult ?? progress.regular {
                        record(regular, for: key, at: date)
                    } else {
                        fightResults?.removeValue(forKey: key)
                        completedSteps.remove(key)
                    }
                } else if status == .unconfirmed, let entry = weekly.entry(clientID: client.id, accountID: account.id) {
                    if fightProgress == nil { fightProgress = [:] }
                    var progress = fightProgress?[key] ?? FightProgress(regularStage: "")
                    if progress.regular == nil, let daily = fightResults?[key], daily != entry.result,
                       daily.kind != .annihilation, !FightStagePolicy.isAnnihilation(daily.stage ?? ""),
                       progress.annihilation == nil {
                        progress.regular = daily
                        progress.regularStage = FightStagePolicy.regularStage(from: daily.stage ?? "", times: 1) ?? ""
                    }
                    progress.annihilation = entry.result
                    fightProgress?[key] = progress
                    // Both targets survive if a separate regular attempt also needs confirmation.
                    if let regular = progress.regular, regular.status == .unconfirmed && !progress.isRegularManuallyHandled {
                        record(regular, for: key, at: date)
                    } else {
                        record(entry.result, for: key, at: date)
                    }
                } else if status == .pending {
                    let progress = fightProgress?[key]
                    if progress?.annihilation?.isResolved == true, progress?.isRegularHandled != true { continue }
                    if progress?.regular != nil, progress?.isRegularHandled != true { continue }
                    if progress?.annihilation?.status == .unconfirmed { continue }
                    fightProgress?[key]?.annihilation = nil
                    fightResults?.removeValue(forKey: key)
                    completedSteps.remove(key)
                } else if status == .completed,
                          fightProgress?[key]?.annihilation?.status == .unconfirmed || fightProgress?[key]?.isRegularHandled == true {
                    fightProgress?[key]?.annihilation = weekly.entry(clientID: client.id, accountID: account.id)?.result
                    if let handled = fightProgress?[key]?.handledRegularResult { record(handled, for: key, at: date) }
                    else if let regular = fightProgress?[key]?.regular { record(regular, for: key, at: date) }
                    else { fightResults?.removeValue(forKey: key) }
                }
            }
        }
    }
}
