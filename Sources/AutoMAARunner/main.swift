import AutoMAAKit
import Darwin
import Foundation

@main
enum AutoMAARunnerMain {
    @MainActor
    static func main() async {
        if CommandLine.arguments.dropFirst() == ["--push"] {
            let data = FileHandle.standardInput.readData(ofLength: 16_385)
            let failure = await PushService.handle(input: data)
            print(failure?.rawValue ?? "ok")
            exit(failure == nil ? EXIT_SUCCESS : EXIT_FAILURE)
        }
        if CommandLine.arguments.contains("--check-screen-capture") {
            let granted = ScreenCaptureAccess.isGranted()
            print(granted ? "AutoMAA Runner: 已获得录屏权限" : "AutoMAA Runner: 未获得录屏权限")
            exit(granted ? EXIT_SUCCESS : EXIT_FAILURE)
        }
        let notificationCenter = ImportantNotificationCenter()
        if CommandLine.arguments.contains("--test-notification") {
            let result = await notificationCenter.postTestNotification()
            if result.wasDelivered {
                print("AutoMAA Runner: 后台测试通知已发送")
                exit(EXIT_SUCCESS)
            }
            fputs("AutoMAA Runner: \(result.failureDescription ?? "后台测试通知未送达")\n", stderr)
            exit(EXIT_FAILURE)
        }

        do {
            let configuration = try ConfigurationStore().load()
            guard let planID = requestedPlanID(), let plan = configuration.plans.first(where: { $0.id == planID }) else {
                fputs("AutoMAA Runner: 缺少或无效的 --plan 参数\n", stderr)
                exit(EXIT_FAILURE)
            }
            guard ScheduledWorkflowPolicy.mayRun(plan, environment: ProcessInfo.processInfo.environment) else {
                print("AutoMAA Runner: 该方案的定时运行已关闭，跳过本次唤起")
                exit(EXIT_SUCCESS)
            }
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
                print("[\(formatter.string(from: event.log.timestamp))] \(event.message)")
                fflush(stdout)
            }
            let push = WorkflowPush(configuration: configuration, planID: planID,
                                    scheduled: ProcessInfo.processInfo.environment["AUTOMAA_RUNNER_IDENTITY"] != nil,
                                    directories: .init(), runner: URL(filePath: CommandLine.arguments[0]))
            let report = await runner.run(configuration, planID: planID, signal: push?.receive)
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
            exit(report.isSuccess ? EXIT_SUCCESS : EXIT_FAILURE)
        } catch {
            fputs("AutoMAA Runner: \(error.localizedDescription)\n", stderr)
            exit(EXIT_FAILURE)
        }
    }

    private static func requestedPlanID() -> UUID? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--plan"), arguments.indices.contains(index + 1) else {
            return nil
        }
        return UUID(uuidString: arguments[index + 1])
    }
}
