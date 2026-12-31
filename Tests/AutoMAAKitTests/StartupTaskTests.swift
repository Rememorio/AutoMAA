import Foundation
import Testing
@testable import AutoMAAKit

@Suite("Startup task ownership")
struct StartupTaskTests {
    @Test("another file with the same profile name cannot redirect a client", arguments: ["json", "yaml", "yml"])
    func shadowedProfile(fileExtension: String) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "automaa-profile-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        try directories.prepare()
        let file = directories.maaConfig.appending(path: "profiles/test-client.\(fileExtension)")
        try Data("handwritten".utf8).write(to: file)
        let client = ClientConfiguration(name: "测试客户端", kind: .official, appPath: root.appending(path: "Test.app").path,
            address: "127.0.0.1:61388", profileName: "test client", bundleIdentifier: "dev.automaa.tests.profile",
            accounts: [AccountConfiguration(name: "测试账号")])
        let config = AppConfiguration(cliPath: "/usr/bin/true", clients: [client], plans: [.lightRoutine])
        #expect(throws: MAAConfigurationWriterError.self) {
            try MAAConfigurationWriter(directories: directories).prepare(config)
        }
        #expect(try String(contentsOf: file, encoding: .utf8) == "handwritten")
        #expect(!FileManager.default.fileExists(atPath: directories.generatedManifest.path))
    }

    @Test("client capture choice survives saving and applies to both types of profile")
    func captureChoice() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "automaa-capture-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        let store = ConfigurationStore(directories: directories)
        let client = ClientConfiguration(name: "测试客户端", kind: .official, appPath: root.appending(path: "Test.app").path,
            address: "127.0.0.1:61389", profileName: "capture", bundleIdentifier: "dev.automaa.tests.capture",
            accounts: [AccountConfiguration(name: "测试账号")])
        var configuration = AppConfiguration(cliPath: "/usr/bin/true", clients: [client], plans: [.completeRoutine])
        for enabled in [false, true, false] {
            configuration.clients[0].usesSystemScreenCapture = enabled
            try store.save(configuration)
            let saved = try store.load()
            let restored = try #require(saved.clients.first)
            #expect(restored.usesSystemScreenCapture == enabled)
            try MAAConfigurationWriter(directories: directories).prepare(saved)
            let profile = try String(contentsOf: directories.maaConfig.appending(path: "profiles/capture.toml"), encoding: .utf8)
            #expect(profile.contains("preset = \"PlayCover\""))
            #expect(profile.contains("address = \"\(client.address)\""))
            #expect(profile.contains("config = \"MacSCK\"") == enabled)
            if !enabled { #expect(!profile.contains("config =")) }
            try FightStageInspection.prepare(at: root, client: restored)
            let data = try Data(contentsOf: root.appending(path: "profiles/\(FightStageInspection.taskName).json"))
            let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let connection = try #require(json["connection"] as? [String: String])
            #expect(connection["config"] == (enabled ? "MacSCK" : nil))
            #expect(connection["preset"] == "PlayCover")
            #expect(connection["address"] == client.address)
        }
    }

    @Test("a system capture assertion stops retrying the client before any account action")
    func systemCaptureFailure() throws {
        let error = "Assertion failed: (did_initialize), function CGS_REQUIRE_INIT, file CGInitialization.c, line 44."
        let result = CommandResult(exitCode: 1, standardOutput: "", standardError: error, timedOut: false, cancelled: false)
        guard case let .needsIntervention(diagnosis) = StartupFailureClassifier.commandOutcome(result: result, output: error) else {
            Issue.record("Expected a client-level capture diagnosis")
            return
        }
        #expect(diagnosis.scope == .client)
        #expect(diagnosis.guidance.contains("系统屏幕捕捉"))
    }

    @Test("system capture errors in Core diagnostics distinguish authorization and window selection",
          arguments: ["Cannot get shareable content:", "No window found with bundle ID:", "MacSCK is not built"])
    func captureDiagnostics(issue: String) {
        var result = CommandResult(exitCode: 1, standardOutput: "", standardError: "", timedOut: false)
        let log = MAACoreLog(lines: ["[ERR] unrelated", "[ERR] \(issue)", "[ERR] connection failed"])
        result.diagnosticDetails = MAACommandDiagnostics(log: log, sensitiveValues: []).summary
        #expect(result.diagnosticDetails?.contains(issue) == false)
        result.captureFailure = SystemCaptureFailure.read(log)
        #expect(SystemCaptureFailure.read(.init(lines: ["[TRC] \(issue)"])) == nil)
        guard case let .needsIntervention(diagnosis) = StartupFailureClassifier.commandOutcome(result: result, output: "ScreencapFailed") else {
            Issue.record("A system capture failure should not restart the game")
            return
        }
        #expect(diagnosis.scope == .client)
        let hint = issue.contains("content") ? "录屏" : issue.contains("window") ? "窗口" : "MaaCore"
        #expect(diagnosis.guidance.contains(hint))
    }

    @Test("account preparation and shutdown target the configured server",
          arguments: ClientKind.allCases)
    func parameters(kind: ClientKind) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "automaa-startup-tests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        let account = AccountConfiguration(name: "测试账号", accountSelector: "  fixture-selector  ")
        let client = ClientConfiguration(name: "测试客户端", kind: kind, appPath: root.appending(path: "Test.app").path,
            address: "127.0.0.1:61388", profileName: "startup-test", bundleIdentifier: "dev.automaa.tests.startup",
            accounts: [account])
        let config = AppConfiguration(cliPath: "/usr/bin/true", clients: [client], plans: [.lightRoutine, .completeRoutine])
        try MAAConfigurationWriter(directories: directories).prepare(config)
        let name = "\(client.id.uuidString.lowercased())-\(account.id.uuidString.lowercased())-startup"
        let data = try Data(contentsOf: directories.maaConfig.appending(path: "tasks/\(name).json"))
        let payload = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(payload["client_type"] as? String == kind.maaClientType)
        let tasks = try #require(payload["tasks"] as? [[String: Any]])
        #expect(tasks.count == 1)
        #expect(tasks.first?["type"] as? String == "StartUp")
        let params = try #require(tasks.first?["params"] as? [String: Any])
        #expect(params["start_game_enabled"] as? Bool == false)
        #expect(params["client_type"] as? String == kind.maaTaskClientType)
        #expect(params["account_name"] as? String == (kind.supportsAccountSwitching ? "fixture-selector" : nil))
        #expect(params.count == (kind.supportsAccountSwitching ? 3 : 2))
        let manifest = try JSONDecoder().decode([String].self, from: Data(contentsOf: directories.generatedManifest))
        #expect(manifest.filter { $0.hasSuffix("-startup.json") } == ["tasks/\(name).json"])

        let shutdown = "tasks/\(client.id.uuidString.lowercased())-closedown.json"
        #expect(manifest.filter { $0.hasSuffix("-closedown.json") } == [shutdown])
        let shutdownData = try Data(contentsOf: directories.maaConfig.appending(path: shutdown))
        let file = try #require(JSONSerialization.jsonObject(with: shutdownData) as? [String: Any])
        #expect(file["client_type"] as? String == kind.maaClientType)
        let entries = try #require(file["tasks"] as? [[String: Any]])
        #expect(entries.count == 1)
        #expect(entries.first?["type"] as? String == "CloseDown")
        #expect(entries.first?["params"] as? [String: String] == ["client_type": kind.maaTaskClientType])
    }

    @Test("lifecycle task cleanup preserves handwritten tasks even when the manifest is lost",
          arguments: [false, true])
    func cleanup(missingManifest: Bool) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "automaa-startup-cleanup-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        let client = ClientConfiguration(name: "测试客户端", kind: .official, appPath: root.appending(path: "Test.app").path,
            address: "127.0.0.1:61388", profileName: "startup-test", bundleIdentifier: "dev.automaa.tests.startup",
            accounts: [AccountConfiguration(name: "测试账号")])
        var config = AppConfiguration(cliPath: "/usr/bin/true", clients: [client], plans: [.lightRoutine])
        let writer = MAAConfigurationWriter(directories: directories)
        try writer.prepare(config)
        let taskDirectory = directories.maaConfig.appending(path: "tasks")
        let before = try FileManager.default.contentsOfDirectory(atPath: taskDirectory.path)
        #expect(before.contains { $0.hasSuffix("-startup.json") })
        #expect(before.contains { $0.hasSuffix("-closedown.json") })
        let manual = taskDirectory.appending(path: "my-startup.json")
        try Data("handwritten".utf8).write(to: manual)
        if missingManifest { try FileManager.default.removeItem(at: directories.generatedManifest) }
        config.clients = []
        try writer.prepare(config)
        #expect(try FileManager.default.contentsOfDirectory(atPath: taskDirectory.path) == ["my-startup.json"])
        #expect(try String(contentsOf: manual, encoding: .utf8) == "handwritten")
    }
}

func fixtureCommand(arguments: [String], environment: [String: String]) throws -> String {
    let command = arguments.first ?? ""
    guard command == "run", arguments.count > 1, let config = environment["MAA_CONFIG_DIR"] else { return command }
    let url = URL(filePath: config).appending(path: "tasks/\(arguments[1]).json")
    let payload = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
    switch (payload?["tasks"] as? [[String: Any]])?.first?["type"] as? String {
    case "StartUp": return "startup"
    case "CloseDown": return "closedown"
    default: return command
    }
}
