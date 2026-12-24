import Foundation
import Testing
@testable import AutoMAAKit

@Suite("Remote access LaunchAgent")
struct RemoteLaunchAgentTests {
    private let runner = URL(filePath: "/usr/bin/true")
    private let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private var directories: AppDirectories { AppDirectories(root: root) }
    private var directory: URL { root.appending(path: "LaunchAgents") }
    private var plist: URL { directory.appending(path: "com.rememorio.AutoMAA.remote.plist") }

    private func manager(build: String = "development") -> LaunchAgentManager {
        LaunchAgentManager(directories: directories, launchAgentsDirectory: directory,
                           systemIntegrationEnabled: false, runnerIdentity: build,
                           applicationBundleIdentifier: "test.bundle")
    }

    @Test("disabled access without a registered service needs no files or launchctl commands")
    func disabledByDefault() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = LaunchAgentManager(directories: directories, launchAgentsDirectory: directory) { _ in
            Issue.record("Unexpected launchctl command")
            throw CancellationError()
        }
        try await manager.synchronizeRemote(runnerURL: runner, serviceID: nil)
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test("only one user-session service is registered, independently of scheduled plans")
    func registration() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID()
        try await manager().synchronizeRemote(runnerURL: runner, serviceID: id)
        let updated = manager(build: "new")
        try await updated.synchronizeRemote(runnerURL: runner, serviceID: id)
        #expect(updated.installedPlanIDs.isEmpty)
        var plan = AutomationPlan.lightRoutine
        plan.schedule.enabled = true
        try await updated.synchronize(runnerURL: runner, plans: [plan])
        let data = try Data(contentsOf: plist)
        let job = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(job["Label"] as? String == "com.rememorio.AutoMAA.remote")
        #expect(job["ProgramArguments"] as? [String] == [runner.path, "--remote-serve", id.uuidString])
        #expect(job["EnvironmentVariables"] as? [String: String] == ["AUTOMAA_REMOTE_BUILD": "new"])
        #expect(job["AssociatedBundleIdentifiers"] as? [String] == ["test.bundle"])
        #expect(job["LimitLoadToSessionType"] as? String == "Aqua")
        #expect(job["RunAtLoad"] as? Bool == true)
        #expect(job["KeepAlive"] as? [String: Bool] == ["SuccessfulExit": false])
        #expect(job["ThrottleInterval"] as? Int == 30)
        #expect(job["StartCalendarInterval"] == nil)
        try await updated.synchronizeRemote(runnerURL: runner, serviceID: nil)
        #expect(!FileManager.default.fileExists(atPath: plist.path))
        #expect(updated.installedPlanIDs == [plan.id])
    }

    @Test("an unchanged job is restarted only when it has become unloaded", arguments: [true, false])
    func loadedJob(loaded: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let lock = directories.lock
        let commands = Commands()
        let manager = LaunchAgentManager(directories: directories, launchAgentsDirectory: directory) { arguments in
            await commands.record(arguments[0])
            if arguments[0] == "bootout" {
                #expect(ProcessLock.isHeld(at: lock))
            }
            if arguments[0] == "print" && !loaded {
                let message = "Could not find service \"com.rememorio.AutoMAA.remote\""
                return .init(exitCode: 113, standardOutput: "", standardError: message, timedOut: false)
            }
            return .init(exitCode: 0, standardOutput: "", standardError: "", timedOut: false)
        }
        let id = UUID()
        try await manager.synchronizeRemote(runnerURL: runner, serviceID: id)
        try await manager.synchronizeRemote(runnerURL: runner, serviceID: id)
        try await manager.synchronizeRemote(runnerURL: runner, serviceID: UUID())
        try await manager.synchronizeRemote(runnerURL: runner, serviceID: nil)
        let replace = ["bootout", "bootstrap"]
        let expected = replace + ["print"] + (loaded ? [] : replace) + replace + ["bootout"]
        #expect(await commands.values == expected)
        #expect(!ProcessLock.isHeld(at: lock))
    }

    @Test("an active workflow prevents both replacement and removal")
    func protectActiveWorkflow() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = manager()
        try await manager.synchronizeRemote(runnerURL: runner, serviceID: UUID())
        let before = try Data(contentsOf: plist)
        let lock = try ProcessLock(url: directories.lock)
        defer { withExtendedLifetime(lock) {} }
        for id in [UUID(), nil] {
            await #expect(throws: RuntimeError.self) {
                try await manager.synchronizeRemote(runnerURL: runner, serviceID: id)
            }
            #expect(try Data(contentsOf: plist) == before)
            #expect(ProcessLock.currentIdentity(at: directories.lock) == lock.identity)
        }
    }

    private actor Commands {
        var values: [String] = []
        func record(_ command: String) { values.append(command) }
    }
}
