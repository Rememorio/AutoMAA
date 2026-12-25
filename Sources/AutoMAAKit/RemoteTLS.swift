import Foundation
import Security

enum RemoteTLS {
    enum Failure: LocalizedError {
        case unsupported, invalidIdentity, size, keychain, unavailable

        var errorDescription: String? {
            switch self {
            case .unsupported: "直接使用 HTTPS 需要 macOS 15 或更高版本。可改用本机反向代理。"
            case .size: "请使用不超过 128 KB 的 PKCS#12 文件。"
            case .keychain: "无法访问 HTTPS 证书，请解锁钥匙串后重试。"
            case .unavailable: "证书处理失败，请检查后台运行工具并重试。"
            case .invalidIdentity: "无法读取 HTTPS 证书，请检查 PKCS#12 文件、私钥和密码。"
            }
        }
    }

    static func identity(pkcs12: Data, passphrase: String) throws -> sec_identity_t {
        // Older systems persist imported identities in the user's default Keychain.
        guard #available(macOS 15, *) else { throw Failure.unsupported }
        guard pkcs12.count <= 128 * 1024 else { throw Failure.size }
        let options: [String: Any] = [
            kSecImportExportPassphrase as String: passphrase,
            kSecImportToMemoryOnly as String: true
        ]
        var items: CFArray?
        guard SecPKCS12Import(pkcs12 as CFData, options as CFDictionary, &items) == errSecSuccess,
              let identities = items as? [[String: Any]], identities.count == 1,
              let item = identities.first, let object = item[kSecImportItemIdentity as String],
              CFGetTypeID(object as CFTypeRef) == SecIdentityGetTypeID() else { throw Failure.invalidIdentity }

        let identity = object as! SecIdentity
        let chain = item[kSecImportItemCertChain as String] as? [SecCertificate] ?? []
        let result = chain.count > 1
            ? sec_identity_create_with_certificates(identity, Array(chain.dropFirst()) as CFArray)
            : sec_identity_create(identity)
        guard let result else { throw Failure.invalidIdentity }
        return result
    }
}

public struct RemoteCertificate: Codable, Sendable {
    private enum Command: Codable {
        case create(UUID, RemoteCertificate)
        case remove(UUID)
    }

    private static let inputLimit = 256 * 1024
    private let pkcs12: Data
    private let passphrase: String

    public init(pkcs12: Data, passphrase: String) {
        self.pkcs12 = pkcs12
        self.passphrase = passphrase
    }

    private func identity() throws -> sec_identity_t {
        try RemoteTLS.identity(pkcs12: pkcs12, passphrase: passphrase)
    }

    public func save(id: UUID, runner: URL) async throws {
        _ = try identity()
        try await Self.perform(.create(id, self), runner: runner)
    }

    public static func remove(id: UUID, runner: URL) async throws {
        try await perform(.remove(id), runner: runner)
    }

    private static func perform(_ command: Command, runner: URL) async throws {
        let data = try JSONEncoder().encode(command)
        guard data.count <= inputLimit else { throw RemoteTLS.Failure.size }
        let result: CommandResult
        do {
            result = try await CommandRunner(standardInput: data).run(
                executable: runner.path, arguments: ["--remote-tls"], timeout: 12)
        } catch { throw RemoteTLS.Failure.unavailable }
        guard result.succeeded, result.standardOutput == "ok" else {
            if result.standardOutput == "failed" { throw RemoteTLS.Failure.keychain }
            throw RemoteTLS.Failure.unavailable
        }
    }

    public static func readRequest(from input: FileHandle = .standardInput) -> Bool {
        var data = Data()
        do {
            while data.count <= inputLimit,
                  let chunk = try input.read(upToCount: inputLimit + 1 - data.count), !chunk.isEmpty {
                data.append(chunk)
            }
        } catch { return false }
        return handle(input: data)
    }

    public static func handle(input: Data) -> Bool {
        guard input.count <= inputLimit, let command = try? JSONDecoder().decode(Command.self, from: input) else {
            return false
        }
        do {
            switch command {
            case let .create(id, certificate):
                _ = try certificate.identity()
                try credential(id).create(certificate)
            case let .remove(id):
                try credential(id).remove()
            }
            return true
        } catch { return false }
    }

    static func loadIdentity(id: UUID) throws -> sec_identity_t {
        do { return try credential(id).load().identity() }
        catch is RunnerCredential<Self>.Failure { throw RemoteTLS.Failure.keychain }
    }

    private static func credential(_ id: UUID) -> RunnerCredential<Self> {
        RunnerCredential(service: "com.rememorio.AutoMAA.RemoteTLS", label: "AutoMAA · HTTPS", id: id)
    }
}
