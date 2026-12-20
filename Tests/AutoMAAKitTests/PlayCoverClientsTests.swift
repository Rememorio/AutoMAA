import Foundation
import Testing
@testable import AutoMAAKit

@Suite("PlayCover client discovery and read-only checks")
struct PlayCoverClientsTests {
    @Test("discovery verifies both the expected filename and the actual application identifier")
    func discovery() async throws {
        let f = Fixture()
        defer { f.remove() }
        #expect(await f.playCover.discover(otherClients: []).isEmpty)
        try f.install(f.first, layout: "Contents/")
        try f.install(f.second, layout: "Wrapper/Game.app/")
        try f.install("org.example.other")
        try f.settings(f.first, enabled: true, port: 61401)
        try f.settings(f.second, enabled: false, port: 61402)
        let found = await f.playCover.discover(otherClients: [f.client])
        #expect(found.map(\.kind) == [.official, .yoStarJP])
        #expect(found.map(\.alreadyAdded) == [true, false])
        #expect(found.map(\.maaTools) == [true, false])
        #expect(found.map(\.port) == [61401, 61402])
        try f.install(f.second, layout: "Wrapper/Other.app/")
        try f.install(f.first, id: "org.example.unexpected", layout: "Contents/")
        #expect(await f.playCover.discover(otherClients: []).isEmpty)
    }

    @Test("selecting candidates fills new drafts without replacing edited values or existing connection settings")
    func choose() async throws {
        let f = Fixture()
        defer { f.remove() }
        try f.install(f.first)
        try f.install(f.second)
        try f.settings(f.first, enabled: true, port: 61411)
        try f.settings(f.second, enabled: true, port: 61412)
        let candidates = await f.playCover.discover(otherClients: [])
        try #require(candidates.count == 2)
        var client = f.client
        var autofill = PlayCoverAutofill(newClient: client)
        autofill.select(candidates[0], for: &client)
        #expect(client.name == ClientKind.official.title)
        #expect(client.address == "127.0.0.1:61411")
        autofill.select(candidates[1], for: &client)
        #expect(client.kind == .yoStarJP)
        #expect(client.bundleIdentifier == f.second)
        #expect(client.appPath == f.application(f.second).path)
        #expect(client.address == "127.0.0.1:61412")
        let unknownPort = PlayCoverCandidate(kind: .official, application: f.application(f.first),
                                             bundleIdentifier: f.first, maaTools: nil, port: nil, alreadyAdded: false)
        autofill.select(unknownPort, for: &client)
        #expect(client.address == f.client.address)
        client.address = "localhost:61413"
        client.name = "自定义"
        autofill.select(candidates[0], for: &client)
        #expect(client.name == "自定义")
        #expect(client.address == "localhost:61413")
        #expect(client.profileName == f.client.profileName)
        autofill = PlayCoverAutofill(newClient: nil)
        autofill.select(candidates[1], for: &client)
        #expect(client.name == "自定义")
        #expect(client.address == "localhost:61413")
        let existing = await f.playCover.discover(otherClients: [f.client])
        let original = client
        try #require(existing.first?.alreadyAdded == true)
        autofill.select(existing[0], for: &client)
        #expect(client == original)
    }

    @Test("a valid setup only inspects the local TCP listener table")
    func check() async throws {
        let f = Fixture()
        defer { f.remove() }
        try f.install(f.first)
        try f.settings(f.first, enabled: true, port: 61401)
        #expect(await f.playCover.check(f.client, otherClients: []).isEmpty)
        let inUse = await f.service(output: "p777\nf3\n").check(f.client, otherClients: [])
        #expect(inUse.count == 1 && inUse.first?.contains("61401 已被占用") == true)
        let unavailable = await f.service(output: "unexpected").check(f.client, otherClients: [])
        #expect(unavailable.first?.contains("无法确认端口") == true)
    }

    @Test("all relevant issues are visible for a misconfigured client, but shared ports alone are valid")
    func issues() async throws {
        let f = Fixture()
        defer { f.remove() }
        let missing = await f.playCover.check(f.client, otherClients: [])
        #expect(missing.first?.contains("找不到") == true)
        try f.install(f.first)
        try f.settings(f.first, enabled: false, port: 61402)
        var client = f.client
        client.bundleIdentifier = f.second
        client.kind = .yoStarJP
        let issues = await f.playCover.check(client, otherClients: [f.client])
        for phrase in ["Bundle ID", "已添加", "核对服务器", "开启 MaaTools", "61402", "61401"] {
            #expect(issues.contains { $0.contains(phrase) })
        }
        let remote = "192.0.2.1:61401"
        client.address = remote
        let invalid = await f.playCover.check(client, otherClients: [])
        #expect(invalid.contains { $0.contains("本机地址") })
        try f.settings(f.first, enabled: true, port: 61401)
        client.appPath = f.application(f.second).path
        client.address = f.client.address
        #expect(await f.playCover.check(f.client, otherClients: [client]).isEmpty)
    }

    @Test("missing or malformed settings are not treated as disabled or verified")
    func unknown() async throws {
        let f = Fixture()
        defer { f.remove() }
        try f.install(f.first)
        for port in [nil, 0, 65536, -1] as [Int?] {
            if let port { try f.settings(f.first, enabled: true, port: port) }
            let result = await f.playCover.check(f.client, otherClients: [])
            #expect(result.count == 1 && result.first?.contains("无法确认 PlayCover") == true)
            let candidate = await f.playCover.discover(otherClients: [])
            #expect(candidate.count == 1 && candidate.first?.port == nil)
        }
    }

    @Test("a missing port cannot hide an explicitly disabled MaaTools switch")
    func partialSettings() async throws {
        let f = Fixture()
        defer { f.remove() }
        try f.install(f.first)
        let settings = f.root.appending(path: "App Settings/\(f.first).plist")
        try f.write(["maaTools": false], to: settings)
        let issues = await f.playCover.check(f.client, otherClients: [])
        #expect(issues.contains { $0.contains("开启 MaaTools") })
        try f.write(["maaToolsPort": 61422], to: settings)
        let portOnly = await f.playCover.check(f.client, otherClients: [])
        #expect(portOnly.contains { $0.contains("61422") })
        #expect(portOnly.contains { $0.contains("无法确认") })
    }

    @Test("symlinked PlayCover metadata is supported inside the isolated root only")
    func symlinks() async throws {
        let f = Fixture()
        let other = Fixture()
        defer { f.remove(); other.remove() }
        try f.install(f.first, layout: "Contents/")
        try other.install(f.second)
        let file = f.application(f.first).appending(path: "Info.plist")
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: file.deletingLastPathComponent().appending(path: "Contents/Info.plist"))
        try FileManager.default.createSymbolicLink(at: f.application(f.second), withDestinationURL: other.application(f.second))
        let found = await f.playCover.discover(otherClients: [])
        #expect(found.map(\.bundleIdentifier) == [f.first])
    }
}

private struct Fixture {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let first = "org.example.first"
    let second = "org.example.second"
    var client: ClientConfiguration {
        ClientConfiguration(name: "测试", kind: .official, appPath: application(first).path, address: "127.0.0.1:61401",
                            profileName: "fixture", bundleIdentifier: first, accounts: [])
    }
    var playCover: PlayCoverClients { service(output: "") }

    func service(output: String) -> PlayCoverClients {
        PlayCoverClients(container: root, identifiers: [.official: first, .yoStarJP: second],
                         probe: PortProbe(commandRunner: ListenerTable(output: output)), isolatedRoot: root)
    }

    func application(_ id: String) -> URL { root.appending(path: "Applications/\(id).app") }

    func install(_ name: String, id: String? = nil, layout: String = "") throws {
        try write(["CFBundleIdentifier": id ?? name], to: application(name).appending(path: layout + "Info.plist"))
    }

    func settings(_ id: String, enabled: Bool, port: Int) throws {
        try write(["maaTools": enabled, "maaToolsPort": port], to: root.appending(path: "App Settings/\(id).plist"))
    }

    func write(_ values: [String: Any], to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0).write(to: file, options: .atomic)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

private struct ListenerTable: CommandRunning {
    let output: String

    func run(executable: String, arguments: [String], environment: [String: String], timeout: TimeInterval,
             observeCancellation: Bool, startupScreenshotPolicy: StartupScreenshotPolicy?,
             startupUpdateWait: StartupUpdateWait?) async throws -> CommandResult {
        #expect(executable == "/usr/sbin/lsof")
        #expect(arguments.contains("-iTCP:61401"))
        return .init(exitCode: output.isEmpty ? 1 : 0, standardOutput: output, standardError: "", timedOut: false)
    }
}
