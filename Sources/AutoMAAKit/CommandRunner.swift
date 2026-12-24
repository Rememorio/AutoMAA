import Darwin
import Foundation

public enum CommandStopReason: Equatable, Sendable {
    case startupScreenshotFailure
}

public struct CommandResult: Sendable {
    public let exitCode: Int32
    public let standardOutput: String
    public let standardError: String
    public let timedOut: Bool
    public let cancelled: Bool
    public let stopReason: CommandStopReason?
    var diagnosticDetails: String?
    var captureFailure: SystemCaptureFailure?
    var startupNavigationFailed = false
    var startupWaitingForUpdate = false
    var startupUpdateWaitExtended = false
    var effectiveTimeout: TimeInterval?
    var downloadStalled = false

    public var succeeded: Bool { exitCode == 0 && !timedOut && !cancelled && stopReason == nil }

    public init(
        exitCode: Int32,
        standardOutput: String,
        standardError: String,
        timedOut: Bool,
        cancelled: Bool = false,
        stopReason: CommandStopReason? = nil
    ) {
        self.exitCode = exitCode
        self.standardOutput = standardOutput
        self.standardError = standardError
        self.timedOut = timedOut
        self.cancelled = cancelled
        self.stopReason = stopReason
    }

    public var combinedOutput: String {
        [standardOutput, standardError]
            .filter { !$0.isEmpty }
            .joined(separator: standardOutput.isEmpty || standardError.isEmpty ? "" : "\n")
    }
}

public enum CommandRunnerError: LocalizedError {
    case executableNotFound(String)
    case launchFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .executableNotFound(path): "找不到命令：\(path)"
        case let .launchFailed(message): "命令启动失败：\(message)"
        }
    }
}

struct StartupUpdateWait: Sendable {
    let timeout: TimeInterval
    let onExtension: @MainActor @Sendable () async -> Void
}

protocol CommandRunning: Sendable {
    func run(
        executable: String,
        arguments: [String],
        environment: [String: String],
        timeout: TimeInterval,
        observeCancellation: Bool,
        startupScreenshotPolicy: StartupScreenshotPolicy?,
        startupUpdateWait: StartupUpdateWait?
    ) async throws -> CommandResult
}

public struct CommandRunner: CommandRunning, Sendable {
    private let input: Data?

    public init() { input = nil }

    init(standardInput: Data) { input = standardInput }

    public func run(
        executable: String,
        arguments: [String] = [],
        environment: [String: String] = [:],
        timeout: TimeInterval = 7_200,
        observeCancellation: Bool = true
    ) async throws -> CommandResult {
        try await run(executable: executable, arguments: arguments, environment: environment,
                      timeout: timeout, observeCancellation: observeCancellation, startupScreenshotPolicy: nil)
    }

    func run(
        executable: String,
        arguments: [String],
        environment: [String: String],
        timeout: TimeInterval,
        observeCancellation: Bool,
        startupScreenshotPolicy: StartupScreenshotPolicy?,
        startupUpdateWait: StartupUpdateWait? = nil
    ) async throws -> CommandResult {
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            throw CommandRunnerError.executableNotFound(executable)
        }

        let worker = Task.detached(priority: .utility) {
            if observeCancellation { try Task.checkCancellation() }
            let temp = FileManager.default.temporaryDirectory
                .appending(path: "automaa-command-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: temp) }

            let stdoutURL = temp.appending(path: "stdout")
            let stderrURL = temp.appending(path: "stderr")
            FileManager.default.createFile(atPath: stdoutURL.path, contents: nil)
            FileManager.default.createFile(atPath: stderrURL.path, contents: nil)
            let stdoutHandle = try FileHandle(forWritingTo: stdoutURL)
            let stderrHandle = try FileHandle(forWritingTo: stderrURL)
            defer {
                try? stdoutHandle.close()
                try? stderrHandle.close()
            }
            var stdoutTail = try startupScreenshotPolicy.map { _ in try CommandOutputTail(url: stdoutURL) }
            var stderrTail = try startupScreenshotPolicy.map { _ in try CommandOutputTail(url: stderrURL) }
            defer {
                try? stdoutTail?.handle.close()
                try? stderrTail?.handle.close()
            }
            var screenshotMonitor = startupScreenshotPolicy.map { StartupScreenshotMonitor(policy: $0) }

            let process = Process()
            process.executableURL = URL(filePath: executable)
            process.arguments = arguments
            process.standardOutput = stdoutHandle
            process.standardError = stderrHandle
            let pipe = input.map { _ in Pipe() }
            if let pipe {
                _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
                process.standardInput = pipe
            }
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }

            do {
                if observeCancellation { try Task.checkCancellation() }
                try process.run()
                if let input, let pipe {
                    // Keep a blocked writer off the timeout/termination path.
                    DispatchQueue.global(qos: .utility).async {
                        defer { try? pipe.fileHandleForWriting.close() }
                        try? pipe.fileHandleForWriting.write(contentsOf: input)
                    }
                }
            } catch {
                try? stdoutHandle.close()
                try? stderrHandle.close()
                if error is CancellationError { throw CancellationError() }
                throw CommandRunnerError.launchFailed(error.localizedDescription)
            }

            let processID = process.processIdentifier
            // Foundation creates a child process group on macOS. Never signal our own group.
            let signalTarget = getpgid(processID) == processID && processID != getpgrp()
                ? -processID : processID
            let startedAt = ContinuousClock.now
            var effectiveTimeout = timeout
            var deadline = startedAt.advanced(by: .seconds(timeout))
            var updateNotification: Task<Void, Never>?
            var timedOut = false
            var cancelled = false
            var stopReason: CommandStopReason?
            while process.isRunning,
                  (!observeCancellation || !Task.isCancelled) {
                if ContinuousClock.now >= deadline {
                    guard effectiveTimeout == timeout,
                          startupScreenshotPolicy != nil,
                          let startupUpdateWait, startupUpdateWait.timeout > timeout,
                          let root = environment["MAA_STATE_DIR"],
                          StartupUpdateObservation.isWaitingForDownload(MAACoreLog.read(from: URL(filePath: root)))
                    else { break }
                    // Extend this command once, without interrupting the game's download.
                    effectiveTimeout = startupUpdateWait.timeout
                    deadline = startedAt.advanced(by: .seconds(effectiveTimeout))
                    // A busy UI must not delay timeout, cancellation or screenshot monitoring.
                    updateNotification = Task { @MainActor in await startupUpdateWait.onExtension() }
                }
                if screenshotMonitor != nil {
                    let lines = (((try? stdoutTail?.readLines()) ?? []) + ((try? stderrTail?.readLines()) ?? []))
                        .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    // File streams do not preserve their relative ordering. Any other output in
                    // the same batch conservatively resets the streak instead of forcing a restart.
                    if let progress = lines.first(where: { !StartupFailureClassifier.isScreenshotConnectionFailure($0) }) {
                        _ = screenshotMonitor?.consume(progress, at: .now)
                    } else {
                        for line in lines {
                            if screenshotMonitor?.consume(line, at: .now) == true {
                                stopReason = .startupScreenshotFailure
                            }
                        }
                    }
                    if stopReason != nil, process.isRunning { break }
                    stopReason = nil
                }
                try? await Task.sleep(for: .milliseconds(150))
            }
            if process.isRunning {
                cancelled = observeCancellation && Task.isCancelled
                if cancelled { stopReason = nil }
                timedOut = !cancelled && stopReason == nil
                // Git and download helpers must exit before their staging directory is removed.
                await Task.detached {
                    kill(signalTarget, SIGTERM)
                    let terminationDeadline = ContinuousClock.now.advanced(by: .seconds(2))
                    while kill(signalTarget, 0) == 0, ContinuousClock.now < terminationDeadline {
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                    if kill(signalTarget, 0) == 0 { kill(signalTarget, SIGKILL) }
                    let killDeadline = ContinuousClock.now.advanced(by: .seconds(2))
                    while process.isRunning, ContinuousClock.now < killDeadline {
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                }.value
            } else {
                stopReason = nil
            }
            try? stdoutHandle.close()
            try? stderrHandle.close()

            let stdout = String(data: (try? Data(contentsOf: stdoutURL)) ?? Data(), encoding: .utf8) ?? ""
            let stderr = String(data: (try? Data(contentsOf: stderrURL)) ?? Data(), encoding: .utf8) ?? ""
            var result = CommandResult(
                exitCode: process.isRunning ? -Int32(SIGKILL) : process.terminationStatus,
                standardOutput: stdout.trimmingCharacters(in: .whitespacesAndNewlines),
                standardError: stderr.trimmingCharacters(in: .whitespacesAndNewlines),
                timedOut: timedOut,
                cancelled: cancelled,
                stopReason: stopReason
            )
            result.startupUpdateWaitExtended = effectiveTimeout > timeout
            result.effectiveTimeout = effectiveTimeout
            // Deliver the waiting event before the caller publishes the command outcome.
            await updateNotification?.value
            return result
        }
        if observeCancellation {
            return try await withTaskCancellationHandler(
                operation: { try await worker.value },
                onCancel: { worker.cancel() }
            )
        }
        return try await worker.value
    }
}
