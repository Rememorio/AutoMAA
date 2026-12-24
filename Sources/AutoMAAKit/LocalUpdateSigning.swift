import CryptoKit
import Foundation
import Security

/// Only the installed app can opt in and select a certificate. The helper verifies, but never signs.
struct LocalUpdateSigning: Equatable, Sendable {
    private let certificate: Data
    let repository: String

    private static let identifier = "com.rememorio.AutoMAA"
    private static let helpers = [
        ("AutoMAARunner", identifier),
        ("AutoMAAResourceProbe", identifier + ".resource-probe"),
        ("AutoMAAUpdater", identifier + ".updater"),
    ]

    static func policy(for app: URL) throws -> Self? {
        let info = try metadata(at: app)
        guard info["AutoMAALocalSigning"] != nil else { return nil }
        guard info["AutoMAALocalSigning"] as? Bool == true,
              let repository = info["AutoMAAUpdateRepository"] as? String else {
            throw SoftwareUpdateError.invalidApplication("本机签名设置无效")
        }
        try validateLayout(app, info: info)
        let certificate = try developmentCertificate(at: app, identifier: identifier)
        for (name, id) in helpers {
            guard try developmentCertificate(at: app.appending(path: "Contents/MacOS/\(name)"), identifier: id) == certificate else {
                throw SoftwareUpdateError.invalidApplication("辅助程序与主应用的签名证书不一致")
            }
        }
        return Self(certificate: certificate, repository: repository)
    }

    func sign(_ app: URL, using runner: any CommandRunning) async throws {
        var info = try Self.metadata(at: app)
        try Self.validateLayout(app, info: info)
        guard info["AutoMAALocalSigning"] == nil, info["AutoMAAUpdateRepository"] as? String == repository else {
            throw SoftwareUpdateError.invalidApplication("发布包已启用本机签名或更新仓库不匹配")
        }
        info["AutoMAALocalSigning"] = true
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: app.appending(path: "Contents/Info.plist"), options: .atomic)
        // codesign uses the SHA-1 fingerprint as a keychain selector. Verification compares the full certificate.
        let selector = Insecure.SHA1.hash(data: certificate).map { String(format: "%02X", $0) }.joined()
        let components = Self.helpers.map { (app.appending(path: "Contents/MacOS/\($0.0)"), $0.1) }
        for (url, id) in components + [(app, Self.identifier)] {
            try Task.checkCancellation()
            let result = try await runner.run(executable: "/usr/bin/codesign",
                arguments: ["--force", "--sign", selector, "--identifier", id, url.path], environment: [:],
                timeout: 120, observeCancellation: true, startupScreenshotPolicy: nil, startupUpdateWait: nil)
            if result.cancelled { throw CancellationError() }
            if result.timedOut { throw SoftwareUpdateError.localValidationTimedOut("本机签名") }
            guard result.succeeded else {
                throw SoftwareUpdateError.commandFailed("本机签名", "请检查原 Apple Development 证书是否有效，并允许 codesign 访问其私钥")
            }
        }
        try Task.checkCancellation()
        guard try Self.policy(for: app) == self else {
            throw SoftwareUpdateError.invalidApplication("本机签名验证失败，已停止安装")
        }
    }

    private static func metadata(at app: URL) throws -> [String: Any] {
        let url = app.appending(path: "Contents/Info.plist")
        guard let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any] else {
            throw SoftwareUpdateError.invalidApplication("无法读取签名设置")
        }
        return info
    }

    static func validateLayout(_ app: URL, info: [String: Any]) throws {
        guard info["AutoMAALocalSigningVersion"] as? Int == 1,
              info["CFBundleIdentifier"] as? String == identifier,
              info["CFBundleExecutable"] as? String == "AutoMAA" else {
            throw SoftwareUpdateError.invalidApplication("此版本不支持延续本机签名")
        }
        let manager = FileManager.default
        let macOS = app.appending(path: "Contents/MacOS")
        let names = helpers.map(\.0) + ["AutoMAA"]
        let files = names.map { macOS.appending(path: $0) } + [app.appending(path: "Contents/Info.plist")]
        guard try [app, app.appending(path: "Contents"), macOS].allSatisfy({
            try manager.attributesOfItem(atPath: $0.path)[.type] as? FileAttributeType == .typeDirectory
        }), try Set(manager.contentsOfDirectory(atPath: macOS.path)) == Set(names),
              try files.allSatisfy({
                  let attributes = try manager.attributesOfItem(atPath: $0.path)
                  return attributes[.type] as? FileAttributeType == .typeRegular && attributes[.referenceCount] as? Int == 1
              }) else {
            throw SoftwareUpdateError.invalidApplication("待签名文件中含有链接或未知程序")
        }
    }

    private static func developmentCertificate(at url: URL, identifier: String) throws -> Data {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        var signingInfo: CFDictionary?
        let rule = "anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.12] exists and identifier \"\(identifier)\""
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures).union(.considerExpiration)
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &signingInfo) == errSecSuccess,
              let certificates = (signingInfo as? [String: Any])?[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = certificates.first else {
            throw SoftwareUpdateError.invalidApplication("无法验证 Apple Development 签名，请检查证书有效期与应用完整性")
        }
        return SecCertificateCopyData(leaf) as Data
    }
}
