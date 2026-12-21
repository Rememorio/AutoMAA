import Foundation
import Testing
@testable import AutoMAAKit

@MainActor
@Suite("Game launch confirmation")
struct GameLaunchConfirmationTests {
    private let client = ClientConfiguration(name: "测试客户端", kind: .official,
        appPath: FileManager.default.temporaryDirectory.appending(path: "\(UUID()).app").path,
        address: "127.0.0.1:61488", profileName: "launch-test", bundleIdentifier: "dev.automaa.tests.launch",
        accounts: [AccountConfiguration(name: "测试账号")])

    @Test("launch metadata and enumeration may arrive on different turns for the same application")
    func delayedIdentity() async throws {
        let callback = Application(client)
        let listed = Application(client, instance: callback.instance)
        callback.launchDate = nil
        callback.bundleURL = nil
        listed.processIdentifier = -1
        var reads = 0
        let result = try await GameProcessController.confirmLaunch(callback, for: client, until: .now + .seconds(3)) {
            reads += 1
            if reads == 1 { return [] }
            if reads == 3 {
                callback.launchDate = listed.launchDate
                callback.bundleURL = listed.bundleURL
                listed.processIdentifier = callback.processIdentifier
            }
            return [listed]
        }
        #expect(result == testGameInstance)
        #expect(reads == 3)
    }

    enum Conflict: CaseIterable { case replaced, duplicate, terminated, changedPID, changedDate, wrongBundle, wrongPath }

    @Test("a conflicting observation permanently rejects the launch", arguments: Conflict.allCases)
    func conflict(_ conflict: Conflict) async throws {
        let callback = Application(client)
        var reads = 0
        do {
            _ = try await GameProcessController.confirmLaunch(callback, for: client, until: .now + .seconds(3)) {
                reads += 1
                if reads == 1 { return [] }
                switch conflict {
                case .replaced: return [Application(client)]
                case .duplicate: return [callback, callback]
                case .terminated: callback.isTerminated = true
                case .changedPID: callback.processIdentifier += 1
                case .changedDate: callback.launchDate = Date(timeIntervalSince1970: 2)
                case .wrongBundle: callback.bundleIdentifier = "dev.automaa.tests.other"
                case .wrongPath:
                    callback.bundleURL = URL(filePath: client.appPath).appending(path: "Other.app")
                    callback.executableURL = callback.bundleURL?.appending(path: "Contents/MacOS/Other")
                }
                return [callback]
            }
            Issue.record("Accepted a conflicting instance")
        } catch RuntimeError.launchUnconfirmed {}
        #expect(reads == 2)
    }

    @Test("an incomplete launch times out without adopting a candidate by PID alone")
    func missingLaunchDate() async throws {
        let callback = Application(client)
        callback.launchDate = nil
        do {
            _ = try await GameProcessController.confirmLaunch(callback, for: client, until: .now + .milliseconds(120)) {
                [callback]
            }
            Issue.record("Accepted an instance without a launch date")
        } catch RuntimeError.launchUnconfirmed {}
    }

    @Test("late callbacks cannot confirm even a complete identity")
    func lateCallback() async throws {
        let callback = Application(client)
        do {
            _ = try await GameProcessController.confirmLaunch(callback, for: client, until: .now) {
                Issue.record("Inspected an expired launch")
                return [callback]
            }
            Issue.record("Accepted a late callback")
        } catch RuntimeError.launchUnconfirmed {}
    }
}

@MainActor
private final class Application: LaunchApplication {
    let instance: UUID
    var isTerminated = false
    var processIdentifier = testGameInstance.pid
    var launchDate = testGameInstance.launchedAt
    var bundleIdentifier: String?
    var bundleURL: URL?
    var executableURL: URL?

    init(_ client: ClientConfiguration, instance: UUID = UUID()) {
        self.instance = instance
        bundleIdentifier = client.bundleIdentifier
        bundleURL = URL(filePath: client.appPath)
    }

    nonisolated static func == (lhs: Application, rhs: Application) -> Bool { lhs.instance == rhs.instance }
}
