import Foundation
import Testing
@testable import AutoMAAKit

@Suite("Remote endpoint and device grants")
final class RemoteAccessTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let directories = AppDirectories(root: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    private var store: RemoteAccessStore { RemoteAccessStore(directories: directories) }
    private let endpoint: RemoteEndpoint

    init() throws {
        endpoint = try RemoteEndpoint(origin: "https://remote.example", port: 62480)
    }

    deinit { try? FileManager.default.removeItem(at: directories.root) }

    @Test("plain HTTP only accepts the exact loopback listener and direct TLS binds the advertised port")
    func endpoints() throws {
        let local = try RemoteEndpoint(origin: "http://127.0.0.1:62480", port: 62480)
        #expect(local.localOnly && local.authority == "127.0.0.1:62480")
        let secure = try RemoteEndpoint(origin: " HTTPS://Remote.Example:62480/ ", port: 62480, certificateID: UUID())
        #expect(!secure.localOnly && secure.origin == "https://remote.example:62480")
        #expect(!endpoint.localOnly && endpoint.authority == "remote.example")
        #expect(try RemoteEndpoint(origin: "https://remote.example:443/", port: 62480).origin == endpoint.origin)
        for invalid in ["http://remote.example", "http://127.0.0.1:62481", "https://remote.example/page",
                        "https://user@remote.example", "https://remote.example?query", "https://remote.example#fragment",
                        "https://remote.example:65536", "file:///tmp"] {
            #expect(throws: RemoteAccessError.address) { try RemoteEndpoint(origin: invalid, port: 62480) }
        }
        #expect(throws: RemoteAccessError.address) { try RemoteEndpoint(origin: endpoint.origin, port: 80) }
        #expect(throws: RemoteAccessError.address) {
            try RemoteEndpoint(origin: endpoint.origin, port: 62480, certificateID: UUID())
        }
    }

    private func pair(_ code: String, name: String = "Test", at date: Date? = nil) throws -> String {
        try store.pair(endpoint: endpoint, code: code, name: name, now: date ?? now)
    }

    @Test("an invitation expires in three minutes and a replacement survives cancellation of the old code")
    func invitations() throws {
        #expect(try store.endpoint() == nil)
        #expect(throws: RemoteAccessError.disabled) { try store.invite(for: endpoint, canControl: true, now: now) }
        try store.configure(endpoint)
        let old = try store.invite(for: endpoint, canControl: true, now: now)
        #expect(old.expiresAt == now.addingTimeInterval(180))
        #expect(try store.isPending(old, now: now))
        #expect(try !store.isPending(old, now: old.expiresAt))
        #expect(throws: RemoteAccessError.expired) { try pair(old.code, at: old.expiresAt) }
        let fresh = try store.invite(for: endpoint, canControl: false, now: now)
        try store.cancel(old)
        #expect(try !store.isPending(old, now: now))
        #expect(try store.isPending(fresh, now: now))
        #expect(throws: RemoteAccessError.expired) { try pair(old.code) }
        for name in ["  ", "A\nB", String(repeating: "A", count: 33)] {
            #expect(throws: RemoteAccessError.expired) { try pair(fresh.code, name: name) }
        }
        let token = try pair(fresh.code, name: "  测试设备  ")
        #expect(try !store.isPending(fresh, now: now))
        #expect(throws: RemoteAccessError.expired) { try pair(fresh.code) }
        let device = try store.authenticate(endpoint: endpoint, token: token, now: now)
        #expect(device.name == "测试设备" && !device.canControl)
        let pending = try store.invite(for: endpoint, canControl: false, now: now)
        try store.cancel(pending)
        #expect(throws: RemoteAccessError.expired) { try pair(pending.code) }
    }

    @Test("five wrong codes block even the right one until a fresh invitation is issued")
    func attemptLimit() throws {
        try store.configure(endpoint)
        let invitation = try store.invite(for: endpoint, canControl: true, now: now)
        for _ in 0..<5 {
            #expect(throws: RemoteAccessError.expired) { try pair("wrong") }
        }
        #expect(try !store.isPending(invitation, now: now))
        #expect(throws: RemoteAccessError.limit) { try pair(invitation.code) }
        let next = try store.invite(for: endpoint, canControl: false, now: now)
        _ = try pair(next.code)
        #expect(try store.devices(now: now).count == 1)
    }

    @Test("concurrent stores can consume a code only once")
    func concurrentPair() async throws {
        let (store, endpoint, now) = (store, endpoint, now)
        try store.configure(endpoint)
        let invitation = try store.invite(for: endpoint, canControl: true, now: now)
        let winners = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    (try? store.pair(endpoint: endpoint, code: invitation.code, name: "Device", now: now)) != nil
                }
            }
            return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        #expect(winners == 1)
        #expect(try store.devices(now: now).count == 1)
    }

    @Test("only digests persist, grants are scoped to one endpoint and revocation is selective")
    func grants() throws {
        try store.configure(endpoint)
        let file = directories.root.appending(path: "Remote/access.json")
        let invite = try store.invite(for: endpoint, canControl: true, now: now)
        #expect(invite.code.utf8.count == 12 && invite.code.allSatisfy(\.isNumber))
        #expect(try !String(contentsOf: file, encoding: .utf8).contains(invite.code))
        let token = try pair(invite.code)
        #expect(try !String(contentsOf: file, encoding: .utf8).contains(token))
        let grant = try store.authenticate(endpoint: endpoint, token: token, now: now)
        #expect(grant.canControl)
        let other = try RemoteEndpoint(origin: endpoint.origin, port: endpoint.port)
        #expect(throws: RemoteAccessError.unauthorized) { try store.authenticate(endpoint: other, token: token, now: now) }
        let second = try pair(store.invite(for: endpoint, canControl: false, now: now).code)
        try store.revoke(grant.id)
        #expect(throws: RemoteAccessError.unauthorized) { try store.authenticate(endpoint: endpoint, token: token, now: now) }
        #expect(try !store.authenticate(endpoint: endpoint, token: second, now: now).canControl)
        let pending = try store.invite(for: endpoint, canControl: true, now: now)
        try store.configure(other)
        #expect(try store.devices(now: now).isEmpty)
        #expect(throws: RemoteAccessError.expired) {
            try store.pair(endpoint: other, code: pending.code, name: "Test", now: now)
        }
        try store.configure(nil)
        #expect(try store.endpoint() == nil)
    }

    @Test("only the live endpoint lease indicates readiness and corrupt access files fail closed")
    func serviceState() throws {
        try store.configure(endpoint)
        #expect(!store.isRunning(endpoint))
        do {
            let lock = try ProcessLock(url: store.lease(for: endpoint.id))
            defer { withExtendedLifetime(lock) {} }
            #expect(store.isRunning(endpoint))
            let replacement = try RemoteEndpoint(origin: endpoint.origin, port: endpoint.port)
            #expect(!store.isRunning(replacement))
        }
        #expect(!store.isRunning(endpoint))
        let file = directories.root.appending(path: "Remote/access.json")
        let damaged = Data("invalid".utf8)
        try damaged.write(to: file)
        #expect(throws: RemoteAccessError.storage) { try store.endpoint() }
        #expect(throws: RemoteAccessError.storage) { try store.invite(for: endpoint, canControl: true, now: now) }
        #expect(try Data(contentsOf: file) == damaged)
    }

    @Test("expired devices stop authenticating and free up the sixteen-device quota")
    func deviceLimit() throws {
        try store.configure(endpoint)
        var token = ""
        for _ in 0..<16 {
            token = try pair(store.invite(for: endpoint, canControl: false, now: now).code)
        }
        #expect(throws: RemoteAccessError.limit) { try store.invite(for: endpoint, canControl: false, now: now) }
        let expires = now.addingTimeInterval(90 * 86400)
        #expect(try store.devices(now: expires.addingTimeInterval(-1)).count == 16)
        #expect(try store.devices(now: expires).isEmpty)
        #expect(throws: RemoteAccessError.unauthorized) { try store.authenticate(endpoint: endpoint, token: token, now: expires) }
        _ = try store.invite(for: endpoint, canControl: true, now: expires)
        #expect(try store.devices(now: now).isEmpty)
    }
}
