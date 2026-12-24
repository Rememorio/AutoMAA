import CryptoKit
import Darwin
import Foundation

/// A single origin is used for the page, cookies and API. Cleartext listeners are always loopback-only.
public struct RemoteEndpoint: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let origin: String
    public let port: UInt16
    public let certificateID: UUID?

    public init(origin: String, port: UInt16, certificateID: UUID? = nil) throws {
        id = UUID()
        let address = origin.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let trimmed = address.hasSuffix("/") ? String(address.dropLast()) : address
        self.origin = trimmed.hasPrefix("https://") && trimmed.hasSuffix(":443") ? String(trimmed.dropLast(4)) : trimmed
        self.port = port
        self.certificateID = certificateID
        guard isValid else { throw RemoteAccessError.address }
    }

    public var localOnly: Bool { origin == "http://127.0.0.1:\(port)" }

    var authority: String { String(origin.dropFirst(localOnly ? 7 : 8)) }

    var isValid: Bool {
        guard port >= 1024 else { return false }
        if localOnly { return certificateID == nil }
        guard let parts = URLComponents(string: origin), parts.scheme == "https",
              let host = parts.host, !host.isEmpty, host.utf8.count <= 253,
              host.wholeMatch(of: /[a-z0-9][a-z0-9.-]*/) != nil,
              !host.contains(".."), !host.hasSuffix("."),
              (1...65535).contains(parts.port ?? 443),
              certificateID == nil || (parts.port ?? 443) == Int(port) else { return false }
        let suffix = parts.port.flatMap { $0 == 443 ? nil : ":\($0)" } ?? ""
        return origin == "https://\(host)\(suffix)"
    }
}

public struct RemoteDevice: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public let name: String
    public let canControl: Bool
    public let expiresAt: Date
    let tokenHash: Data
}

public struct RemoteInvitation: Sendable {
    public let code: String
    public let expiresAt: Date
    public let canControl: Bool
}

public enum RemoteAccessError: LocalizedError {
    case address, disabled, expired, limit, unauthorized, storage, unavailable

    public var errorDescription: String? {
        switch self {
        case .address: "请填写完整的 HTTPS 地址，不含路径。直接连接时地址端口须与监听端口一致。"
        case .disabled: "远程访问已关闭或设置已变化。"
        case .expired: "配对码无效或已过期，请在 Mac 上重新生成。"
        case .limit: "配对次数已达上限，请在 Mac 上检查已配对设备并重新生成配对码。"
        case .unauthorized: "设备尚未配对或授权已失效。"
        case .storage: "无法读写远程访问设置，请检查数据目录。"
        case .unavailable: "服务未就绪，请检查端口、证书和后台项目设置。"
        }
    }
}

/// The settings window and the background Runner update the same grant list.
/// Serialize read-modify-write across processes so a consumed invitation cannot be used twice.
public struct RemoteAccessStore: Sendable {
    private struct Pending: Codable {
        let digest: Data
        let expiresAt: Date
        let canControl: Bool
        var attempts = 5
    }

    private struct Access: Codable {
        var endpoint: RemoteEndpoint?
        var invitation: Pending?
        var devices: [RemoteDevice] = []
    }

    private let root: URL
    public init(directories: AppDirectories) {
        root = directories.root.appending(path: "Remote", directoryHint: .isDirectory)
    }

    private var file: URL { root.appending(path: "access.json") }
    func lease(for id: UUID) -> URL { root.appending(path: "service-\(id).lock") }

    public func isRunning(_ endpoint: RemoteEndpoint) -> Bool {
        ProcessLock.isHeld(at: lease(for: endpoint.id))
    }

    private func read() throws -> Access {
        do { return try JSONDecoder().decode(Access.self, from: Data(contentsOf: file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return Access() }
        catch { throw RemoteAccessError.storage }
    }

    private func edit<T>(_ change: (inout Access) throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let fd = Darwin.open(root.appending(path: "edit.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw RemoteAccessError.storage }
        defer { Darwin.close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw RemoteAccessError.storage }
        var value = try read()
        let result = try change(&value)
        try JSONEncoder().encode(value).write(to: file, options: .atomic)
        return result
    }

    public func endpoint() throws -> RemoteEndpoint? {
        let endpoint = try read().endpoint
        guard endpoint?.isValid != false else { throw RemoteAccessError.address }
        return endpoint
    }

    public func configure(_ endpoint: RemoteEndpoint?) throws {
        guard endpoint?.isValid != false else { throw RemoteAccessError.address }
        try edit { $0 = Access(endpoint: endpoint) }
    }

    public func devices(now: Date = Date()) throws -> [RemoteDevice] {
        try read().devices.filter { $0.expiresAt > now }
    }

    public func revoke(_ id: UUID) throws {
        try edit { $0.devices.removeAll { $0.id == id } }
    }

    private static func hash(_ value: String) -> Data {
        Data(SHA256.hash(data: Data(value.utf8)))
    }

    public func invite(for endpoint: RemoteEndpoint, canControl: Bool, now: Date = Date()) throws -> RemoteInvitation {
        let code = (0..<12).map { _ in String(Int.random(in: 0...9)) }.joined()
        let expires = now.addingTimeInterval(180)
        try edit { access in
            guard access.endpoint == endpoint else { throw RemoteAccessError.disabled }
            access.devices.removeAll { $0.expiresAt <= now }
            guard access.devices.count < 16 else { throw RemoteAccessError.limit }
            access.invitation = Pending(digest: Self.hash(code), expiresAt: expires, canControl: canControl)
        }
        return RemoteInvitation(code: code, expiresAt: expires, canControl: canControl)
    }

    public func isPending(_ invitation: RemoteInvitation, now: Date = Date()) throws -> Bool {
        guard let pending = try read().invitation else { return false }
        return pending.expiresAt > now && pending.attempts > 0 && pending.digest == Self.hash(invitation.code)
    }

    public func cancel(_ invitation: RemoteInvitation) throws {
        try edit { access in
            if access.invitation?.digest == Self.hash(invitation.code) { access.invitation = nil }
        }
    }

    func pair(endpoint: RemoteEndpoint, code: String, name: String, now: Date) throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...32).contains(name.count), name.utf8.count <= 128,
              name.rangeOfCharacter(from: .controlCharacters) == nil else { throw RemoteAccessError.expired }
        let token: String? = try edit { access in
            guard access.endpoint == endpoint, var pending = access.invitation,
                  pending.expiresAt > now else { throw RemoteAccessError.expired }
            guard pending.attempts > 0 else { throw RemoteAccessError.limit }
            guard pending.digest == Self.hash(code) else {
                pending.attempts -= 1
                access.invitation = pending
                return nil
            }
            access.invitation = nil
            let token = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0).base64EncodedString() }
            access.devices.append(RemoteDevice(id: UUID(), name: name, canControl: pending.canControl,
                                               expiresAt: now.addingTimeInterval(endpoint.localOnly ? 3600 : 90 * 86400), tokenHash: Self.hash(token)))
            return token
        }
        guard let token else { throw RemoteAccessError.expired }
        return token
    }

    func authenticate(endpoint: RemoteEndpoint, token: String, now: Date) throws -> RemoteDevice {
        let access = try read()
        let hash = Self.hash(token)
        guard access.endpoint == endpoint,
              let device = access.devices.first(where: { $0.tokenHash == hash && $0.expiresAt > now })
        else { throw RemoteAccessError.unauthorized }
        return device
    }
}
