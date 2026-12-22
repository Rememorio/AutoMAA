import AutoMAAKit
import Foundation
import Testing
@testable import AutoMAA

private actor ControlledEnvironmentCheck {
    private var pending: [Int: CheckedContinuation<CommandResult, any Error>] = [:]
    private var nextID = 0
    private(set) var returned: Set<Int> = []

    func check(_ path: String) async throws -> CommandResult {
        let id = nextID
        nextID += 1
        let result = try await withCheckedThrowingContinuation { pending[id] = $0 }
        returned.insert(id)
        return result
    }

    func isPending(_ id: Int) -> Bool { pending[id] != nil }

    func complete(_ id: Int, output: String, exitCode: Int32 = 0, timedOut: Bool = false) {
        pending.removeValue(forKey: id)?.resume(returning: .init(
            exitCode: exitCode, standardOutput: output, standardError: "", timedOut: timedOut))
    }
}

@Suite("MAA environment feedback")
struct MAAEnvironmentTests {
    @Test("checking screen capture only reads effective access and never changes client settings")
    @MainActor
    func screenCapturePreflight() {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeModel(root: root, checker: ControlledEnvironmentCheck())
        let original = model.configuration
        #expect(model.screenCapturePermission == .unchecked)
        model.refreshScreenCapturePermission(check: { false })
        #expect(model.screenCapturePermission == .notGranted)
        model.refreshScreenCapturePermission(check: { true })
        #expect(model.screenCapturePermission == .granted)
        model.refreshScreenCapturePermission(check: { false })
        #expect(model.screenCapturePermission == .notGranted)
        #expect(model.feedback.notices.isEmpty)
        #expect(model.configuration == original)
    }

    @Test("a request must take effect for the current app before it counts as authorized")
    @MainActor
    func screenCaptureRequest() {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeModel(root: root, checker: ControlledEnvironmentCheck())
        var requests = 0
        model.requestScreenCapturePermission(check: { false }, request: { requests += 1; return true })
        #expect(requests == 1)
        #expect(model.screenCapturePermission == .needsSettings)
        model.refreshScreenCapturePermission(check: { false })
        #expect(model.screenCapturePermission == .needsSettings)
        model.requestScreenCapturePermission(check: { false }, request: { requests += 1; return false })
        #expect(requests == 1)
        model.refreshScreenCapturePermission(check: { true })
        #expect(model.screenCapturePermission == .granted)
        model.requestScreenCapturePermission(check: { true }, request: { requests += 1; return true })
        #expect(requests == 1)
    }

    @Test("an explicit request is suppressed during a workflow and rechecks the result when idle")
    @MainActor
    func screenCaptureRequestWhileBusy() {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeModel(root: root, checker: ControlledEnvironmentCheck())
        var allowed = false
        model.isRunning = true
        model.requestScreenCapturePermission(check: { allowed }, request: { allowed = true; return true })
        #expect(!allowed)
        model.isRunning = false
        model.requestScreenCapturePermission(check: { allowed }, request: { allowed = true; return true })
        #expect(model.screenCapturePermission == .granted)
    }

    @Test("a missing CLI is reported in the environment page without a global notice")
    @MainActor
    func missingCLIIsInline() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeModel(root: root, checker: ControlledEnvironmentCheck())
        model.configuration.cliPath = root.appending(path: "missing-maa").path
        model.refreshMAAStatus()
        #expect(model.maaVersionSummary.contains("未找到"))
        #expect(model.feedback.notices.isEmpty)
        #expect(!model.isCheckingMAAEnvironment)
    }

    @Test("changing the CLI path invalidates its detected version")
    @MainActor
    func pathChangeInvalidatesVersion() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let checker = ControlledEnvironmentCheck()
        let model = makeModel(root: root, checker: checker)
        model.configuration.cliPath = "/usr/bin/true"
        model.refreshMAAStatus()
        try await waitUntil { await checker.isPending(0) }
        await checker.complete(0, output: "测试环境 A")
        try await waitUntil { !model.isCheckingMAAEnvironment }
        #expect(model.maaVersionSummary == "测试环境 A")

        model.configuration.cliPath = "/usr/bin/false"

        #expect(model.maaVersionSummary == "尚未检测")
        #expect(!model.isCheckingMAAEnvironment)
    }

    @Test("checking keeps the previous version visible and a failed check separates its long diagnostic")
    @MainActor
    func environmentCheckDiagnostic() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let checker = ControlledEnvironmentCheck()
        let model = makeModel(root: root, checker: checker)
        model.configuration.cliPath = "/usr/bin/true"
        let versions = "maa-cli v0.8.1\nMaaCore v6.23.2"
        let diagnostic = "无法读取版本\n未收到响应"
        model.refreshMAAStatus()
        try await waitUntil { await checker.isPending(0) }
        await checker.complete(0, output: versions)
        try await waitUntil { !model.isCheckingMAAEnvironment }

        model.refreshMAAStatus()
        try await waitUntil { await checker.isPending(1) }
        #expect(model.maaVersionSummary == versions)
        await checker.complete(1, output: diagnostic, exitCode: 7)
        try await waitUntil { !model.isCheckingMAAEnvironment }
        #expect(model.maaVersionSummary == "检测失败：退出码 7")
        #expect(model.maaEnvironmentDiagnostic == diagnostic)

        model.refreshMAAStatus()
        try await waitUntil { await checker.isPending(2) }
        await checker.complete(2, output: versions)
        try await waitUntil { !model.isCheckingMAAEnvironment }
        #expect(model.maaVersionSummary == versions)
        #expect(model.maaEnvironmentDiagnostic == nil)
    }

    @Test("a superseded check cannot overwrite the active path or a newer result", arguments: [false, true])
    @MainActor
    func lateResultIsIgnored(returnToOriginalPath: Bool) async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let checker = ControlledEnvironmentCheck()
        let model = makeModel(root: root, checker: checker)
        model.configuration.cliPath = "/usr/bin/true"
        model.refreshMAAStatus()
        try await waitUntil { await checker.isPending(0) }

        model.configuration.cliPath = "/usr/bin/false"
        #expect(!model.isCheckingMAAEnvironment)
        #expect(model.maaVersionSummary == "尚未检测")
        if returnToOriginalPath { model.configuration.cliPath = "/usr/bin/true" }
        model.refreshMAAStatus()
        try await waitUntil { await checker.isPending(1) }
        await checker.complete(1, output: "当前环境")
        try await waitUntil { !model.isCheckingMAAEnvironment }
        #expect(model.maaVersionSummary == "当前环境")

        await checker.complete(0, output: "过期环境")
        try await waitUntil { await checker.returned.contains(0) }
        await Task.yield()
        #expect(model.maaVersionSummary == "当前环境")
        #expect(model.feedback.notices.isEmpty)
        #expect(!model.isCheckingMAAEnvironment)
    }

    @Test("a version line printed before timeout remains diagnostic even with a zero exit status")
    @MainActor
    func timedOutPartialVersion() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let checker = ControlledEnvironmentCheck()
        let model = makeModel(root: root, checker: checker)
        model.configuration.cliPath = "/usr/bin/true"
        model.refreshMAAStatus()
        try await waitUntil { await checker.isPending(0) }
        await checker.complete(0, output: "maa-cli v1.0", timedOut: true)
        try await waitUntil { !model.isCheckingMAAEnvironment }
        #expect(model.maaVersionSummary == "检测失败：检测超时")
        #expect(model.maaEnvironmentDiagnostic == "maa-cli v1.0")
    }

    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory.appending(path: "automaa-environment-\(UUID())")
    }

    @MainActor
    private func makeModel(root: URL, checker: ControlledEnvironmentCheck) -> AppModel {
        AppModel(directories: AppDirectories(root: root),
                 launchAgentsDirectory: root.appending(path: "LaunchAgents"),
                 managesSystemLaunchAgents: false, checksForUpdatesAutomatically: false,
                 allowsAutomaticMAAMaintenance: false,
                 maaEnvironmentCheck: { try await checker.check($0) })
    }

    @MainActor
    private func waitUntil(_ condition: () async -> Bool) async throws {
        for _ in 0..<100 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("等待环境检测状态超时")
    }
}
