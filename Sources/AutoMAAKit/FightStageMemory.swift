import Foundation

public enum FightStageStrategy: String, Codable, CaseIterable, Identifiable, Sendable {
    case gameCurrentOrLast
    case rememberedRegular
    case fixed

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .gameCurrentOrLast: "游戏当前/上次"
        case .rememberedRegular: "跟随常规关卡"
        case .fixed: "固定关卡"
        }
    }

    public var detail: String {
        switch self {
        case .gameCurrentOrLast:
            "沿用 MAA 的当前/上次关卡；其他方案执行剿灭后，这里也可能继续进入剿灭。"
        case .rememberedRegular:
            "优先刷游戏里的常规关卡。遇到剿灭或认不出关卡时，使用账号记录的常规目标。如果目标关卡进不去且尚未开战，再试备用关卡。"
        case .fixed:
            "始终使用下面指定的关卡。"
        }
    }
}

public enum FightStageResolution: Equatable, Sendable {
    case omitted
    case value(String)
    case unavailable
}

public struct FightStageMemoryEntry: Codable, Equatable, Sendable {
    public let clientID: UUID
    public let accountID: UUID
    public fileprivate(set) var stage: String?
    public fileprivate(set) var updatedAt: Date?
    public fileprivate(set) var recoveryRequiredAt: Date?
    public fileprivate(set) var recoveryStage: String?
    public fileprivate(set) var temporaryStage: String?

    public init(
        clientID: UUID,
        accountID: UUID,
        stage: String? = nil,
        updatedAt: Date? = nil,
        recoveryRequiredAt: Date? = nil
    ) {
        self.clientID = clientID
        self.accountID = accountID
        self.stage = stage
        self.updatedAt = stage == nil ? nil : (updatedAt ?? Date())
        self.recoveryRequiredAt = recoveryRequiredAt
    }

    fileprivate mutating func discardInvalidStage() {
        if let recoveryStage, FightStagePolicy.regularStage(from: recoveryStage, times: 1) != recoveryStage { self.recoveryStage = nil }
        if let temporaryStage, FightStagePolicy.regularStage(from: temporaryStage, times: 1) != temporaryStage { self.temporaryStage = nil }
        guard let stage, FightStagePolicy.regularStage(from: stage, times: 1) != stage else { return }
        recoveryRequiredAt = recoveryRequiredAt ?? updatedAt ?? .distantPast
        self.stage = nil
        updatedAt = nil
    }
}

public struct FightStageMemory: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 2

    public var schemaVersion: Int
    public private(set) var entries: [FightStageMemoryEntry]

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        entries: [FightStageMemoryEntry] = []
    ) {
        self.schemaVersion = schemaVersion
        self.entries = entries
    }

    public func stage(clientID: UUID, accountID: UUID) -> String? {
        let entry = entry(clientID: clientID, accountID: accountID)
        return entry?.recoveryStage ?? entry?.stage
    }

    public func entry(clientID: UUID, accountID: UUID) -> FightStageMemoryEntry? {
        var entry = entries.first {
            $0.clientID == clientID && $0.accountID == accountID
        }
        entry?.discardInvalidStage()
        return entry
    }

    public func requiresRecovery(clientID: UUID, accountID: UUID) -> Bool {
        entry(clientID: clientID, accountID: accountID)?.recoveryRequiredAt != nil
    }

    mutating func discardMisreadRecovery(clientID: UUID, accountID: UUID, catalog: FightStageCatalog) -> Bool {
        guard let index = entries.firstIndex(where: { $0.clientID == clientID && $0.accountID == accountID }),
              let recovery = entries[index].recoveryStage, let known = entries[index].stage,
              catalog.codes.contains(known), catalog.stageAfterLabel(in: recovery) == known else { return false }
        // Keep the recovery marker and temporary stage until a regular settlement succeeds.
        entries[index].recoveryStage = nil
        return true
    }

    @discardableResult
    public mutating func remember(
        _ stage: String,
        clientID: UUID,
        accountID: UUID,
        at date: Date = Date()
    ) -> Bool {
        guard let stage = FightStagePolicy.regularStage(from: stage, times: 1) else {
            return false
        }
        updateEntry(clientID: clientID, accountID: accountID) { entry in
            entry.stage = stage
            entry.updatedAt = date
            entry.recoveryStage = nil
            entry.temporaryStage = nil
        }
        return true
    }

    @discardableResult
    public mutating func markRecoveryRequired(
        clientID: UUID,
        accountID: UUID,
        stage: String? = nil,
        temporaryStage: String? = nil,
        at date: Date = Date()
    ) -> Bool {
        updateEntry(clientID: clientID, accountID: accountID) { entry in
            entry.recoveryRequiredAt = date
            if let stage = stage.flatMap({ FightStagePolicy.regularStage(from: $0, times: 1) }) { entry.recoveryStage = stage }
            if let temporaryStage { entry.temporaryStage = FightStagePolicy.regularStage(from: temporaryStage, times: 1) }
        }
        return true
    }

    @discardableResult
    public mutating func clearRecovery(clientID: UUID, accountID: UUID) -> Bool {
        guard let index = entries.firstIndex(where: {
            $0.clientID == clientID && $0.accountID == accountID
        }), entries[index].recoveryRequiredAt != nil else {
            return false
        }
        entries[index].recoveryRequiredAt = nil
        entries[index].recoveryStage = nil
        entries[index].temporaryStage = nil
        if entries[index].stage == nil {
            entries.remove(at: index)
        }
        return true
    }

    @discardableResult
    public mutating func recordSuccessfulFight(
        _ result: FightResult,
        clientID: UUID,
        accountID: UUID,
        at date: Date = Date()
    ) -> Bool {
        guard result.status == .completed, result.times > 0, result.fallbackFrom == nil else { return false }
        switch result.kind {
        case .annihilation:
            return markRecoveryRequired(clientID: clientID, accountID: accountID, at: date)
        case .regular:
            guard let stage = result.stage,
                  remember(stage, clientID: clientID, accountID: accountID, at: date) else { return false }
            clearRecovery(clientID: clientID, accountID: accountID)
            return true
        case nil:
            return false
        }
    }

    fileprivate mutating func discardInvalidStages() {
        for index in entries.indices { entries[index].discardInvalidStage() }
    }

    private mutating func updateEntry(
        clientID: UUID,
        accountID: UUID,
        update: (inout FightStageMemoryEntry) -> Void
    ) {
        if let index = entries.firstIndex(where: {
            $0.clientID == clientID && $0.accountID == accountID
        }) {
            update(&entries[index])
        } else {
            var entry = FightStageMemoryEntry(clientID: clientID, accountID: accountID)
            update(&entry)
            entries.append(entry)
        }
        entries.sort {
            if $0.clientID != $1.clientID {
                return $0.clientID.uuidString < $1.clientID.uuidString
            }
            return $0.accountID.uuidString < $1.accountID.uuidString
        }
    }
}

public enum FightStagePolicy {
    public static let regularStageHint = "请输入常规关卡编号，例如 1-7、CE-6 或 PR-A-1"

    public static func requiresExplicitRegularStage(in configuration: FightConfiguration, progress: FightProgress? = nil) -> Bool {
        guard progress?.isRegularManuallyHandled != true else { return false }
        return configuration.weeklyAnnihilation.enabled
            || (configuration.usesCustomSettings && configuration.stageStrategy == .rememberedRegular)
            || (progress?.annihilation != nil && progress?.regular?.isResolved != true)
    }

    public static func fallback(in configuration: FightConfiguration, after result: FightResult, primaryStage: String) -> String? {
        guard configuration.usesCustomSettings, canChangeStage(after: result),
              result.fallbackFrom == nil, !isAnnihilation(primaryStage),
              let stage = regularStage(from: configuration.fallbackStage, times: 1), stage != primaryStage else { return nil }
        return stage
    }

    public static func canChangeStage(after result: FightResult) -> Bool {
        result.status == .failed && result.reason == .stageUnavailable && result.times == 0
    }

    public static func resolve(
        _ configuration: FightConfiguration,
        memory: FightStageMemory,
        clientID: UUID,
        accountID: UUID,
        progress: FightProgress? = nil
    ) -> FightStageResolution {
        if configuration.usesCustomSettings, configuration.stageStrategy == .fixed {
            return .value(configuration.stage.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if requiresExplicitRegularStage(in: configuration, progress: progress) {
            return memory.stage(clientID: clientID, accountID: accountID).map(FightStageResolution.value) ?? .unavailable
        }
        return configuration.usesCustomSettings ? .value("") : .omitted
    }

    public static func regularStage(from stage: String, times: Int) -> String? {
        let value = stage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard times > 0,
              value.count <= 128,
              value.range(of: #"^[A-Za-z0-9]+(?:-[A-Za-z0-9]+)+$"#, options: .regularExpression) != nil,
              value.contains(where: { $0.isNumber })
        else { return nil }
        return value
    }

    static func canResumeWithoutSettingRegularTarget(
        in configuration: FightConfiguration,
        memory: FightStageMemory,
        clientID: UUID,
        accountID: UUID,
        progress: FightProgress? = nil
    ) -> Bool {
        guard requiresExplicitRegularStage(in: configuration, progress: progress) else { return true }
        let stage = resolve(configuration, memory: memory, clientID: clientID, accountID: accountID, progress: progress)
        if case let .value(value) = stage, regularStage(from: value, times: 1) != nil {
            return true
        }
        return configuration.usesCustomSettings && regularStage(from: configuration.fallbackStage, times: 1) != nil
    }

    public static func isAnnihilation(_ stage: String) -> Bool {
        let value = stage.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return value == "annihilation" || value.hasSuffix("@annihilation")
    }
}

public enum FightStageMemoryStoreError: LocalizedError, Equatable {
    case unsupportedSchema(Int)
    case invalidEntry

    public var errorDescription: String? {
        switch self {
        case let .unsupportedSchema(version):
            "常规关卡记录 schema v\(version) 与当前版本不兼容"
        case .invalidEntry:
            "常规关卡记录包含无效或重复的账号数据"
        }
    }
}

public struct FightStageMemoryStore: Sendable {
    public let directories: AppDirectories

    public init(directories: AppDirectories = .init()) {
        self.directories = directories
    }

    public func load() throws -> FightStageMemory {
        guard FileManager.default.fileExists(atPath: directories.fightStageMemory.path) else {
            return FightStageMemory()
        }
        let data = try Data(contentsOf: directories.fightStageMemory)
        var memory = try decode(data)
        memory.discardInvalidStages()
        return memory
    }

    private func decode(_ data: Data) throws -> FightStageMemory {
        var memory = try Self.decoder.decode(FightStageMemory.self, from: data)
        switch memory.schemaVersion {
        case FightStageMemory.currentSchemaVersion:
            break
        case 1:
            memory.schemaVersion = FightStageMemory.currentSchemaVersion
        default:
            throw FightStageMemoryStoreError.unsupportedSchema(memory.schemaVersion)
        }
        try validate(memory, checkingStages: false)
        return memory
    }

    public func save(_ memory: FightStageMemory) throws {
        try validate(memory)
        try directories.prepare()
        let data = try Self.encoder.encode(memory)
        if FileManager.default.fileExists(atPath: directories.fightStageMemory.path) {
            let original = try Data(contentsOf: directories.fightStageMemory)
            let previous = try decode(original)
            var repaired = previous
            repaired.discardInvalidStages()
            if repaired != previous {
                let backup = directories.fightStageMemory.deletingLastPathComponent()
                    .appending(path: "fight-stage-memory.backup-\(UUID().uuidString).json")
                try original.write(to: backup, options: .atomic)
            }
        }
        try data.write(to: directories.fightStageMemory, options: .atomic)
    }

    private func validate(_ memory: FightStageMemory, checkingStages: Bool = true) throws {
        guard memory.schemaVersion == FightStageMemory.currentSchemaVersion else {
            throw FightStageMemoryStoreError.unsupportedSchema(memory.schemaVersion)
        }
        var keys: Set<String> = []
        for entry in memory.entries {
            let key = "\(entry.clientID.uuidString.lowercased())-\(entry.accountID.uuidString.lowercased())"
            let validStage = entry.stage.map {
                FightStagePolicy.regularStage(from: $0, times: 1) == $0
            } ?? true
            guard keys.insert(key).inserted,
                  (!checkingStages || validStage),
                  (entry.stage == nil) == (entry.updatedAt == nil),
                  entry.stage != nil || entry.recoveryRequiredAt != nil else {
                throw FightStageMemoryStoreError.invalidEntry
            }
        }
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
