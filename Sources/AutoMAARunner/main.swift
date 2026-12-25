import AutoMAAKit
import Darwin
import Foundation

@main
enum AutoMAARunnerMain {
    @MainActor
    static func main() async {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments == ["--remote-tls"] {
            let success = RemoteCertificate.readRequest()
            print(success ? "ok" : "failed")
            exit(success ? EXIT_SUCCESS : EXIT_FAILURE)
        }
        if arguments.first == "--status" {
            let directories: AppDirectories
            if arguments.count == 1 {
                directories = AppDirectories()
            } else if arguments.count == 3, arguments[1] == "--data-directory", arguments[2].hasPrefix("/") {
                directories = AppDirectories(root: URL(filePath: arguments[2], directoryHint: .isDirectory))
            } else {
                exit(EXIT_FAILURE)
            }
            do {
                let status = try RemoteStatus.read(in: directories)
                FileHandle.standardOutput.write(try status.json())
                print()
                return
            } catch {
                fputs("AutoMAA Runner: 无法读取已保存的运行状态\n", stderr)
                exit(EXIT_FAILURE)
            }
        }
        if arguments.first == "--remote-serve" {
            guard arguments.count == 2, let id = UUID(uuidString: arguments[1]) else { exit(EXIT_FAILURE) }
            let webRoot = URL(filePath: CommandLine.arguments[0]).standardizedFileURL
                .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Resources/RemoteWeb")
            do {
                try await RemoteServer.serve(id: id, directories: AppDirectories(), webRoot: webRoot) { config, planID, request in
                    _ = await execute(config, planID: planID, request: request, remote: true)
                }
                return
            } catch {
                fputs("AutoMAA Runner: 无法启动远程访问，请检查证书、监听端口与访问设置。\n", stderr)
                exit(EXIT_FAILURE)
            }
        }
        if arguments == ["--push"] {
            let data = FileHandle.standardInput.readData(ofLength: 16_385)
            let failure = await PushService.handle(input: data)
            print(failure?.rawValue ?? "ok")
            exit(failure == nil ? EXIT_SUCCESS : EXIT_FAILURE)
        }
        if arguments == ["--check-screen-capture"] {
            let granted = ScreenCaptureAccess.isGranted()
            print(granted ? "AutoMAA Runner: 已获得录屏权限" : "AutoMAA Runner: 未获得录屏权限")
            exit(granted ? EXIT_SUCCESS : EXIT_FAILURE)
        }
        if arguments == ["--test-notification"] {
            let result = await ImportantNotificationCenter().postTestNotification()
            if result.wasDelivered {
                print("AutoMAA Runner: 后台测试通知已发送")
                exit(EXIT_SUCCESS)
            }
            fputs("AutoMAA Runner: \(result.failureDescription ?? "后台测试通知未送达")\n", stderr)
            exit(EXIT_FAILURE)
        }

        do {
            guard arguments.count == 2, arguments.first == "--plan", let planID = UUID(uuidString: arguments[1]) else {
                fputs("AutoMAA Runner: 缺少或无效的 --plan 参数\n", stderr)
                exit(EXIT_FAILURE)
            }
            let configuration = try ConfigurationStore().load()
            guard let plan = configuration.plans.first(where: { $0.id == planID }) else {
                fputs("AutoMAA Runner: 缺少或无效的 --plan 参数\n", stderr)
                exit(EXIT_FAILURE)
            }
            guard ScheduledWorkflowPolicy.mayRun(plan, environment: ProcessInfo.processInfo.environment) else {
                print("AutoMAA Runner: 该方案的定时运行已关闭，跳过本次唤起")
                exit(EXIT_SUCCESS)
            }
            let success = await execute(configuration, planID: planID, request: .newRound, remote: false)
            exit(success ? EXIT_SUCCESS : EXIT_FAILURE)
        } catch {
            fputs("AutoMAA Runner: \(error.localizedDescription)\n", stderr)
            exit(EXIT_FAILURE)
        }
    }

    @MainActor
    private static func execute(_ configuration: AppConfiguration, planID: UUID,
                                request: WorkflowRunRequest, remote: Bool) async -> Bool {
        let notificationCenter = ImportantNotificationCenter()
        let formatter = ISO8601DateFormatter()
        var runID: UUID?
        let noticeSink: WorkflowRunner.NoticeSink?
        if configuration.notifications.importantEventsEnabled {
            noticeSink = { @MainActor @Sendable notices, planID in
                await notificationCenter.post(notices: notices, planID: planID)
            }
        } else {
            noticeSink = nil
        }
        let runner = WorkflowRunner(noticeSink: noticeSink) { event in
            runID = event.log.runID
            if let error = event.historyWriteError {
                fputs("AutoMAA Runner: \(error)\n", stderr)
            }
            guard !remote else { return }
            print("[\(formatter.string(from: event.log.timestamp))] \(event.message)")
            fflush(stdout)
        }
        let push = WorkflowPush(configuration: configuration, planID: planID,
                                scheduled: ProcessInfo.processInfo.environment["AUTOMAA_RUNNER_IDENTITY"] != nil,
                                directories: .init(), runner: URL(filePath: CommandLine.arguments[0]))
        let report = await runner.run(configuration, planID: planID, request: request, signal: push?.receive)
        if configuration.notifications.importantEventsEnabled {
            let result = await notificationCenter.post(report: report, planID: planID)
            if let failure = result.failureDescription {
                let message = "重要通知未送达：\(failure)"
                fputs("AutoMAA Runner: \(message)\n", stderr)
                let entry = LogEntry(
                    level: .warning,
                    message: message,
                    runID: runID,
                    phase: .completed,
                    progress: 1,
                    planID: planID
                )
                do {
                    try HistoryStore().append(entry)
                } catch {
                    let details = SensitiveDataRedactor.redact(error.localizedDescription,
                        sensitiveValues: configuration.clients.flatMap { $0.accounts.map(\.accountSelector) })
                    fputs("AutoMAA Runner: 运行记录写入失败：\(details)\n", stderr)
                }
            }
        }
        await push?.finish()
        return report.isSuccess
    }
}
