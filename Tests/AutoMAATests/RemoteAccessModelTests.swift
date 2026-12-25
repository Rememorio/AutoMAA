import Foundation
import Testing
@testable import AutoMAA
@testable import AutoMAAKit

@MainActor
@Suite("Remote access settings")
final class RemoteAccessModelTests {
    private let directories = AppDirectories(root: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    private let model: RemoteAccessModel
    private let endpoint: RemoteEndpoint
    private var store: RemoteAccessStore { RemoteAccessStore(directories: directories) }
    private var agents: URL { directories.root.appending(path: "LaunchAgents") }
    private var plist: URL { agents.appending(path: "com.rememorio.AutoMAA.remote.plist") }
    private var registered: Bool { FileManager.default.fileExists(atPath: plist.path) }

    init() throws {
        endpoint = try RemoteEndpoint(origin: "https://remote.example", port: 62480)
        let manager = LaunchAgentManager(directories: directories,
            launchAgentsDirectory: directories.root.appending(path: "LaunchAgents"), systemIntegrationEnabled: false)
        model = RemoteAccessModel(directories: directories, manager: manager,
                                  runner: URL(filePath: "/usr/bin/true"), systemIntegration: false)
    }

    deinit { try? FileManager.default.removeItem(at: directories.root) }

    private func waitForRegistration(_ installed: Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while (registered != installed || model.busy) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(registered == installed)
        #expect(!model.busy && model.error == nil)
    }

    @Test("disabled startup creates no settings or background job even when another process owns the lock",
          arguments: [true, false])
    func disabledStartup(busy: Bool) async throws {
        try FileManager.default.createDirectory(at: directories.root, withIntermediateDirectories: true)
        let lock = busy ? try ProcessLock(url: directories.lock) : nil
        defer { withExtendedLifetime(lock) {} }
        model.restore()
        await Task.yield()
        #expect(model.endpoint == nil && !model.running && model.error == nil)
        #expect(model.devices.isEmpty && model.invitation == nil)
        #expect(!FileManager.default.fileExists(atPath: agents.path))
        #expect(!FileManager.default.fileExists(atPath: directories.root.appending(path: "Remote").path))
        #expect(ProcessLock.currentIdentity(at: directories.lock) == lock?.identity)
    }

    @Test("isolated settings reject direct TLS before processing any certificate or invoking the Runner")
    func isolatedCertificate() async throws {
        let direct = try RemoteEndpoint(origin: "https://remote.example:62480", port: 62480, certificateID: UUID())
        let certificate = RemoteCertificate(pkcs12: Data(), passphrase: "")
        await model.enable(direct, certificate: certificate)
        #expect(model.error == "当前环境不支持导入证书。")
        #expect(!model.busy && model.endpoint == nil && !registered)
        #expect(try store.endpoint() == nil)
    }

    @Test("access storage and LaunchAgent write failures leave no active endpoint and allow retry", arguments: [true, false])
    func rollback(blockSettings: Bool) async throws {
        try FileManager.default.createDirectory(at: directories.root, withIntermediateDirectories: true)
        let blocked = blockSettings ? directories.root.appending(path: "Remote") : agents
        try Data("keep".utf8).write(to: blocked)
        await model.enable(endpoint, certificate: nil)
        #expect(model.error != nil && !model.busy && !model.running)
        #expect(model.endpoint == nil && !registered)
        #expect(try Data(contentsOf: blocked) == Data("keep".utf8))
        try FileManager.default.removeItem(at: blocked)
        #expect(try store.endpoint() == nil)
        await model.enable(endpoint, certificate: nil)
        #expect(model.error == nil && model.endpoint == endpoint && registered)
        await model.disable()
        #expect(model.endpoint == nil)
        try await waitForRegistration(false)
    }

    @Test("an active workflow blocks activation without writing settings or installing an agent")
    func activationWhileRunning() async throws {
        try FileManager.default.createDirectory(at: directories.root, withIntermediateDirectories: true)
        let lock = try ProcessLock(url: directories.lock)
        defer { withExtendedLifetime(lock) {} }
        await model.enable(endpoint, certificate: nil)
        #expect(model.error == "请等当前任务结束后再开启远程访问。")
        #expect(model.endpoint == nil && !registered)
        #expect(!FileManager.default.fileExists(atPath: directories.root.appending(path: "Remote").path))
        #expect(ProcessLock.currentIdentity(at: directories.lock) == lock.identity)
    }

    @Test("startup restores a missing job for a configured endpoint")
    func restore() async throws {
        try store.configure(endpoint)
        model.refresh()
        model.restore()
        try await waitForRegistration(true)
        #expect(model.endpoint == endpoint && !model.running)
        let data = try Data(contentsOf: plist)
        let job = try #require(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(job["ProgramArguments"] as? [String] == ["/usr/bin/true", "--remote-serve", endpoint.id.uuidString])
    }

    private func enableService() async throws -> ProcessLock {
        await model.enable(endpoint, certificate: nil)
        try #require(model.endpoint == endpoint && registered)
        model.invite(canControl: true)
        #expect(!model.running && model.invitation == nil)
        let lease = try ProcessLock(url: store.lease(for: endpoint.id))
        model.refresh()
        try #require(model.running)
        return lease
    }

    private func pair(canControl: Bool) throws -> String {
        model.invite(canControl: canControl)
        let invitation = try #require(model.invitation)
        let token = try store.pair(endpoint: endpoint, code: invitation.code, name: "Test", now: Date())
        model.refresh()
        #expect(model.invitation == nil)
        return token
    }

    @Test("only a live service can pair, and cancelling an invitation or revoking a device updates both views")
    func pairing() async throws {
        do {
            let lease = try await enableService()
            defer { withExtendedLifetime(lease) {} }
            model.invite(canControl: true)
            let cancelled = try #require(model.invitation)
            model.cancelInvitation()
            #expect(model.invitation == nil)
            #expect(try !store.isPending(cancelled))
            let token = try pair(canControl: false)
            let device = try #require(model.devices.first)
            #expect(!device.canControl && device.name == "Test")
            model.revoke(device)
            #expect(model.devices.isEmpty && model.error == nil)
            #expect(throws: RemoteAccessError.unauthorized) {
                try store.authenticate(endpoint: endpoint, token: token, now: Date())
            }
        }
        model.refresh()
        #expect(!model.running && registered)
    }

    @Test("a failed settings write cannot make a still-authorized service appear disabled")
    func failedDisable() async throws {
        let lease = try await enableService()
        defer { withExtendedLifetime(lease) {} }
        let token = try pair(canControl: true)
        let lock = directories.root.appending(path: "Remote/edit.lock")
        try FileManager.default.removeItem(at: lock)
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        await model.disable()
        #expect(model.error == RemoteAccessError.storage.localizedDescription)
        #expect(model.endpoint == endpoint && model.running && registered)
        #expect(try store.authenticate(endpoint: endpoint, token: token, now: Date()).canControl)
        try FileManager.default.removeItem(at: lock)
        await model.disable()
        try await waitForRegistration(false)
    }

    @Test("disabling during a workflow revokes access immediately and removes the job after the lock is released")
    func deferredRemoval() async throws {
        let lease = try await enableService()
        defer { withExtendedLifetime(lease) {} }
        let token = try pair(canControl: true)
        model.invite(canControl: true)
        let pending = try #require(model.invitation)
        do {
            let workflow = try ProcessLock(url: directories.lock)
            defer { withExtendedLifetime(workflow) {} }
            await model.disable()
            #expect(!model.running && model.endpoint == nil && !model.busy && model.error == nil)
            #expect(model.devices.isEmpty && model.invitation == nil)
            #expect(try store.endpoint() == nil)
            #expect(try !store.isPending(pending))
            #expect(throws: RemoteAccessError.unauthorized) {
                try store.authenticate(endpoint: endpoint, token: token, now: Date())
            }
            await model.enable(endpoint, certificate: nil)
            #expect(model.endpoint == nil && model.error != nil)
            model.error = nil
            await Task.yield()
            #expect(registered)
            #expect(ProcessLock.currentIdentity(at: directories.lock) == workflow.identity)
        }
        try await waitForRegistration(false)
    }
}
