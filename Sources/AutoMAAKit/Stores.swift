import Darwin
import Foundation

public enum ConfigurationStoreError: LocalizedError, Equatable {
    case unsupportedSchema(Int?)

    public var errorDescription: String? {
        switch self {
        case let .unsupportedSchema(version):
            if let version {
                "配置协议 schema v\(version) 与当前版本不兼容"
            } else {
                "配置文件缺少有效的 schema 版本"
            }
        }
    }
}

public struct ConfigurationRecovery: Sendable {
    public let configuration: AppConfiguration
    public let backupURL: URL
}

public struct ApplicationConfigurationLoad: Sendable {
    public let configuration: AppConfiguration
    public let startupNotice: String?
}

public struct AppDirectories: Sendable {
    public let root: URL
    public let maaConfig: URL
    public let logs: URL
    public let configuration: URL
    public let history: URL
    public let executionState: URL
    public let fightStageMemory: URL
    public let weeklyAnnihilation: URL
    public let maaMaintenanceState: URL
    public let generatedManifest: URL
    public let lock: URL

    public init(root: URL? = nil) {
        let resolvedRoot = root ?? FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/AutoMAA", directoryHint: .isDirectory)
        self.root = resolvedRoot
        maaConfig = resolvedRoot.appending(path: "MAA", directoryHint: .isDirectory)
        logs = resolvedRoot.appending(path: "Logs", directoryHint: .isDirectory)
        configuration = resolvedRoot.appending(path: "config.json")
        history = resolvedRoot.appending(path: "history.json")
        executionState = resolvedRoot.appending(path: "execution-state.json")
        fightStageMemory = resolvedRoot.appending(path: "fight-stage-memory.json")
        weeklyAnnihilation = resolvedRoot.appending(path: "weekly-annihilation.json")
        maaMaintenanceState = resolvedRoot.appending(path: "maa-maintenance.json")
        generatedManifest = resolvedRoot.appending(path: "generated-files.json")
        lock = resolvedRoot.appending(path: "runner.lock")
    }

    public func prepare() throws {
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        try manager.createDirectory(at: maaConfig, withIntermediateDirectories: true)
        try manager.createDirectory(at: maaConfig.appending(path: "profiles"), withIntermediateDirectories: true)
        try manager.createDirectory(at: maaConfig.appending(path: "tasks"), withIntermediateDirectories: true)
        try manager.createDirectory(at: logs, withIntermediateDirectories: true)
    }
}

public struct ConfigurationStore: Sendable {
    private struct VersionProbe: Decodable {
        let schemaVersion: Int?
    }

    public let directories: AppDirectories

    public init(directories: AppDirectories = .init()) {
        self.directories = directories
    }

    public func load() throws -> AppConfiguration {
        try directories.prepare()
        guard FileManager.default.fileExists(atPath: directories.configuration.path) else {
            let configuration = AppConfiguration.defaults
            try save(configuration)
            return configuration
        }
        let data = try Data(contentsOf: directories.configuration)
        let version = try Self.decoder.decode(VersionProbe.self, from: data)
        guard version.schemaVersion == AppConfiguration.currentSchemaVersion else {
            throw ConfigurationStoreError.unsupportedSchema(version.schemaVersion)
        }
        return try Self.decoder.decode(AppConfiguration.self, from: data)
    }

    public func loadForApplication() -> ApplicationConfigurationLoad {
        do {
            return ApplicationConfigurationLoad(
                configuration: try load(),
                startupNotice: nil
            )
        } catch ConfigurationStoreError.unsupportedSchema {
            return recoverForApplication(
                successNotice: { "配置协议不兼容；旧配置已备份为 \($0.lastPathComponent)，并恢复为空配置" },
                failureNotice: "旧配置与当前版本不兼容，且无法创建备份；当前使用空配置"
            )
        } catch {
            return recoverForApplication(
                successNotice: { "配置文件无法读取，已备份为 \($0.lastPathComponent) 并恢复空配置" },
                failureNotice: "读取配置失败：\(error.localizedDescription)"
            )
        }
    }

    public func backupAndReset() throws -> ConfigurationRecovery {
        try directories.prepare()
        let data = try Data(contentsOf: directories.configuration)
        let version = try? Self.decoder.decode(VersionProbe.self, from: data).schemaVersion
        let versionLabel = version.map(String.init) ?? "unknown"
        let backupURL = uniqueBackupURL(versionLabel: versionLabel)
        try data.write(to: backupURL, options: .atomic)
        let configuration = AppConfiguration.defaults
        try save(configuration)
        return ConfigurationRecovery(
            configuration: configuration,
            backupURL: backupURL
        )
    }

    public func save(_ configuration: AppConfiguration) throws {
        try directories.prepare()
        let data = try Self.encoder.encode(configuration)
        try data.write(to: directories.configuration, options: .atomic)
    }

    private func recoverForApplication(
        successNotice: (URL) -> String,
        failureNotice: String
    ) -> ApplicationConfigurationLoad {
        guard let recovery = try? backupAndReset() else {
            return ApplicationConfigurationLoad(
                configuration: .defaults,
                startupNotice: failureNotice
            )
        }
        return ApplicationConfigurationLoad(
            configuration: recovery.configuration,
            startupNotice: successNotice(recovery.backupURL)
        )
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

    private func uniqueBackupURL(versionLabel: String) -> URL {
        let base = directories.root.appending(path: "config-schema-v\(versionLabel).backup.json")
        guard FileManager.default.fileExists(atPath: base.path) else { return base }
        return directories.root.appending(
            path: "config-schema-v\(versionLabel)-\(UUID().uuidString.lowercased()).backup.json"
        )
    }
}

public struct HistoryStore: Sendable {
    public let directories: AppDirectories

    public init(directories: AppDirectories = .init()) {
        self.directories = directories
    }

    public func load() -> [LogEntry] {
        guard let data = try? Data(contentsOf: directories.history),
              let logs = try? Self.decoder.decode([LogEntry].self, from: data)
        else { return [] }
        return logs
    }

    public func append(_ entry: LogEntry) {
        try? withHistoryLock {
            var logs = load()
            logs.append(entry)
            try write(logs)
        }
    }

    /// A process can exit after reserving a fight but before its final history event is written.
    /// Preserve that checkpoint under its original round before replacing the execution state.
    func preserveInterruptedFights(from old: ExecutionState, beforeReplacingWith next: ExecutionState, sensitiveValues: [String]) throws {
        func uncertain(_ state: ExecutionState, _ key: String) -> [FightResult] {
            let progress = state.fightProgress?[key]
            let result = state.needsFightConfirmation(key) ? state.fightResults?[key] : nil
            let phases = [progress?.regular, progress?.annihilation].compactMap { $0 }.filter { $0.status == .unconfirmed }
            return phases.isEmpty ? [result].compactMap { $0 } : phases
        }

        let keys = Set(old.fightResults?.keys.map { $0 } ?? []).union(old.fightProgress?.keys.map { $0 } ?? [])
        var missing: [(WorkflowStep, FightResult)] = []
        for key in keys.sorted() {
            let parts = key.split(separator: "/")
            guard parts.count == 4, parts[3] == TaskKind.fight.rawValue,
                  let plan = UUID(uuidString: String(parts[0])), let client = UUID(uuidString: String(parts[1])),
                  let account = UUID(uuidString: String(parts[2])) else { continue }
            let step = WorkflowStep(planID: plan, clientID: client, accountID: account, task: .fight)
            let kept = uncertain(next, key)
            for result in uncertain(old, key) where !kept.contains(result) { missing.append((step, result)) }
        }
        guard !missing.isEmpty else { return }
        try withHistoryLock {
            var logs: [LogEntry] = []
            if FileManager.default.fileExists(atPath: directories.history.path) {
                logs = try Self.decoder.decode([LogEntry].self, from: Data(contentsOf: directories.history))
            }
            var changed = false
            for (step, original) in missing {
                let result = SensitiveDataRedactor.redact(original, sensitiveValues: sensitiveValues)
                let round = old.currentRound(for: step.planID)
                let history = logs.filter { $0.planID == step.planID && $0.roundID == round?.id && !$0.isManualFightDecision }
                let attempts = history.filter { $0.clientID == step.clientID && $0.accountID == step.accountID && $0.task == .fight }
                guard !attempts.contains(where: { entry in
                    entry.fightResult?.matchesPhase(of: result) == true
                        || entry.executedFightPhases?.contains(where: { $0.matchesPhase(of: result) }) == true
                }) else { continue }
                let source = attempts.last ?? history.last(where: { round != nil && $0.runSummary == nil })
                let timestamp = source?.timestamp ?? round?.startedAt ?? old.updatedAt
                let recovered = LogEntry(timestamp: timestamp, level: .warning, message: "上次作战未记录完整结果",
                    runID: source?.runID, phase: .runningTask, planID: step.planID, clientID: step.clientID,
                    accountID: step.accountID, task: .fight, fightResult: result, roundID: round?.id)
                // History timestamps have second precision. Keep terminal events last even on a tie.
                let index = logs.firstIndex { entry in
                    entry.timestamp > timestamp || (entry.timestamp == timestamp && entry.runID == recovered.runID
                        && [.completed, .cancelled, .failed].contains(entry.phase))
                } ?? logs.endIndex
                logs.insert(recovered, at: index)
                changed = true
            }
            if changed {
                try write(logs)
            }
        }
    }

    private func write(_ logs: [LogEntry]) throws {
        try Self.encoder.encode(logs.suffix(1_000)).write(to: directories.history, options: .atomic)
    }

    public func clear() throws {
        try withHistoryLock {
            try Data("[]".utf8).write(to: directories.history, options: .atomic)
        }
    }

    public enum Scope: Sendable {
        case runs, maintenance
    }

    @discardableResult
    public func clear(_ scope: Scope) throws -> [LogEntry] {
        try withHistoryLock {
            guard !ProcessLock.isHeld(at: directories.lock) else { throw RuntimeError.alreadyRunning }
            guard FileManager.default.fileExists(atPath: directories.history.path) else { return [] }
            let data = try Data(contentsOf: directories.history)
            let logs = try Self.decoder.decode([LogEntry].self, from: data)
            let removed = ActivityHistory.sessions(from: logs).filter {
                $0.isStandaloneMaintenance == (scope == .maintenance)
            }
            var ids = Set(removed.flatMap { $0.entries.map(\.id) })
            if scope == .runs { ids.formUnion(logs.lazy.filter(\.isManualFightDecision).map(\.id)) }
            let kept = logs.filter { !ids.contains($0.id) }
            if !ids.isEmpty { try Self.encoder.encode(kept).write(to: directories.history, options: .atomic) }
            return kept
        }
    }

    // Both the GUI and the scheduled runner append to the same atomic file.
    private func withHistoryLock<T>(_ body: () throws -> T) throws -> T {
        try directories.prepare()
        let url = directories.root.appending(path: "history.lock")
        let fd = Darwin.open(url.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { Darwin.close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            if errno != EINTR { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        }
        return try body()
    }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}

public struct DiagnosticLogStore: Sendable {
    public let directories: AppDirectories

    public init(directories: AppDirectories = .init()) {
        self.directories = directories
    }

    public func begin(runID: UUID, keeping limit: Int = 30) {
        try? directories.prepare()
        prune(keeping: limit)
        let header = "AutoMAA diagnostic session \(runID.uuidString.lowercased())\n"
        try? Data(header.utf8).write(to: url(for: runID), options: .atomic)
    }

    public func append(
        _ result: CommandResult,
        command: String,
        runID: UUID,
        sensitiveValues: [String] = []
    ) {
        let command = SensitiveDataRedactor.redact(command, sensitiveValues: sensitiveValues)
        let output = SensitiveDataRedactor.redact(result.combinedOutput, sensitiveValues: sensitiveValues)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let body = output.isEmpty ? "(no output)" : output
        let earlyStop = result.stopReason == .startupScreenshotFailure ? " · stopped after repeated screenshot failures" : ""
        let record = "\n[\(timestamp)] \(command) · exit \(result.exitCode)\(result.timedOut ? " · timed out" : "")\(result.cancelled ? " · cancelled" : "")\(earlyStop)\n\(body)\n"
        let url = url(for: runID)
        guard let data = record.data(using: .utf8) else { return }
        if !FileManager.default.fileExists(atPath: url.path) {
            try? data.write(to: url, options: .atomic)
            return
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        do {
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } catch {}
    }

    public func url(for runID: UUID) -> URL {
        directories.logs.appending(path: "maa-\(runID.uuidString.lowercased()).log")
    }

    private func prune(keeping limit: Int) {
        guard limit > 0,
              let urls = try? FileManager.default.contentsOfDirectory(
                  at: directories.logs,
                  includingPropertiesForKeys: [.contentModificationDateKey],
                  options: [.skipsHiddenFiles]
              )
        else { return }
        let candidates = urls.filter {
            $0.lastPathComponent.hasPrefix("maa-") && $0.pathExtension == "log"
        }
        .sorted {
            let lhs = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rhs = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return lhs > rhs
        }
        for url in candidates.dropFirst(limit - 1) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

public struct ExecutionStateStore: Sendable {
    public let directories: AppDirectories

    public init(directories: AppDirectories = .init()) {
        self.directories = directories
    }

    public func loadSnapshot() -> ExecutionState {
        (try? loadForExecution()) ?? ExecutionState(dateKey: Self.todayKey)
    }

    public func loadForExecution() throws -> ExecutionState {
        guard FileManager.default.fileExists(atPath: directories.executionState.path) else {
            return ExecutionState(dateKey: Self.todayKey)
        }
        let data = try Data(contentsOf: directories.executionState)
        return try Self.decoder.decode(ExecutionState.self, from: data)
    }

    public func save(_ state: ExecutionState) throws {
        try directories.prepare()
        let data = try Self.encoder.encode(state)
        try data.write(to: directories.executionState, options: .atomic)
    }

    public static var todayKey: String { dateKey(for: Date()) }

    public static func dateKey(for date: Date, calendar: Calendar = .current) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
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
