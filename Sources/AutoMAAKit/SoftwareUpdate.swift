import CryptoKit
import Foundation

public enum SoftwareUpdateChannel: String, Codable, Sendable {
    case stable
    case preview

    public func accepts(_ release: SoftwareUpdateRelease) -> Bool {
        self == .preview || !release.version.isPrerelease
    }

    public func allows(_ release: SoftwareUpdateRelease, currentVersion: String) -> Bool {
        guard let current = SoftwareVersion(currentVersion) else { return false }
        return accepts(release) && release.version > current
    }
}

public struct SoftwareUpdateAsset: Codable, Equatable, Sendable {
    public let name: String
    public let size: Int
    public let downloadURL: URL

    public init(name: String, size: Int, downloadURL: URL) {
        self.name = name
        self.size = size
        self.downloadURL = downloadURL
    }
}

public struct SoftwareUpdateRelease: Codable, Equatable, Sendable {
    public let version: SoftwareVersion
    public let tagName: String
    public let releaseNotes: String
    public let pageURL: URL
    public let diskImage: SoftwareUpdateAsset
    public let checksum: SoftwareUpdateAsset
    public let publishedAt: Date?
    public let diskImageSHA256: String?

    public var notes: ReleaseNotes {
        .init(version: version.description, body: releaseNotes, pageURL: pageURL, publishedAt: publishedAt)
    }

    public init(
        version: SoftwareVersion,
        tagName: String,
        releaseNotes: String,
        pageURL: URL,
        diskImage: SoftwareUpdateAsset,
        checksum: SoftwareUpdateAsset,
        publishedAt: Date? = nil,
        diskImageSHA256: String? = nil
    ) {
        self.version = version
        self.tagName = tagName
        self.releaseNotes = releaseNotes
        self.pageURL = pageURL
        self.diskImage = diskImage
        self.checksum = checksum
        self.publishedAt = publishedAt
        self.diskImageSHA256 = diskImageSHA256
    }
}

public struct PreparedSoftwareUpdate: Equatable, Sendable {
    public let release: SoftwareUpdateRelease
    public let applicationURL: URL
    public let workingDirectory: URL

    public init(release: SoftwareUpdateRelease, applicationURL: URL, workingDirectory: URL) {
        self.release = release
        self.applicationURL = applicationURL
        self.workingDirectory = workingDirectory
    }
}

public struct PreparedSoftwareUpdateStore: Sendable {
    private struct Manifest: Codable {
        let release: SoftwareUpdateRelease
        let workingDirectoryName: String
    }

    public let directories: AppDirectories

    private let repository: String

    public init(directories: AppDirectories, repository: String = SoftwareUpdateService.defaultRepository) {
        self.directories = directories
        self.repository = repository
    }

    public func save(_ prepared: PreparedSoftwareUpdate) throws {
        try SoftwareUpdateReleaseResolver.validate(prepared.release, repository: repository)
        try directories.prepare()
        try FileManager.default.createDirectory(at: updatesRoot, withIntermediateDirectories: true)
        let workingDirectory = prepared.workingDirectory.standardizedFileURL
        guard workingDirectory.deletingLastPathComponent() == updatesRoot,
              prepared.applicationURL.standardizedFileURL
                  == workingDirectory.appending(path: "AutoMAA.app", directoryHint: .isDirectory)
        else {
            throw SoftwareUpdateError.invalidDownload("待安装更新不在 AutoMAA 更新目录中")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let manifest = Manifest(
            release: prepared.release,
            workingDirectoryName: workingDirectory.lastPathComponent
        )
        try encoder.encode(manifest).write(to: manifestURL, options: .atomic)
    }

    public func load() throws -> PreparedSoftwareUpdate? {
        guard let data = try? Data(contentsOf: manifestURL) else { return nil }
        let manifest = try JSONDecoder().decode(Manifest.self, from: data)
        try SoftwareUpdateReleaseResolver.validate(manifest.release, repository: repository)
        guard let workingDirectory = workingDirectory(named: manifest.workingDirectoryName) else {
            throw SoftwareUpdateError.invalidDownload("待安装更新目录无效")
        }
        let values = try workingDirectory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw SoftwareUpdateError.invalidDownload("待安装更新目录不是安全的本地目录")
        }
        let applicationURL = workingDirectory.appending(path: "AutoMAA.app", directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: applicationURL.path) else {
            throw SoftwareUpdateError.invalidDownload("待安装的 AutoMAA.app 已不存在")
        }
        return PreparedSoftwareUpdate(
            release: manifest.release,
            applicationURL: applicationURL,
            workingDirectory: workingDirectory
        )
    }

    public func clear() {
        if let data = try? Data(contentsOf: manifestURL),
           let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
           let workingDirectory = workingDirectory(named: manifest.workingDirectoryName) {
            try? FileManager.default.removeItem(at: workingDirectory)
        }
        try? FileManager.default.removeItem(at: manifestURL)
    }

    private var updatesRoot: URL {
        directories.root.appending(path: "Updates", directoryHint: .isDirectory).standardizedFileURL
    }

    private var manifestURL: URL {
        updatesRoot.appending(path: "prepared-update.json")
    }

    private func workingDirectory(named name: String) -> URL? {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\\") else {
            return nil
        }
        let url = updatesRoot.appending(path: name, directoryHint: .isDirectory).standardizedFileURL
        return url.deletingLastPathComponent() == updatesRoot ? url : nil
    }
}

public enum SoftwareUpdateError: Equatable, LocalizedError, Sendable {
    case invalidCurrentVersion(String)
    case invalidRelease(String)
    case missingAssets(String)
    case invalidDownloadURL
    case network(String)
    case httpStatus(Int)
    case invalidDownload(String)
    case checksumFileInvalid
    case checksumMismatch
    case commandFailed(String, String)
    case invalidApplication(String)
    case localValidationTimedOut(String)
    case unsupportedInstallLocation(String)
    case installerUnavailable
    case installerLaunchFailed(String)
    case workflowRunning
    case updateTimedOut

    public var errorDescription: String? {
        switch self {
        case let .invalidCurrentVersion(version):
            "无法识别当前版本：\(version)"
        case let .invalidRelease(message):
            "Release 信息无效：\(message)"
        case let .missingAssets(version):
            "v\(version) 缺少匹配的 DMG 或 SHA-256 文件"
        case .invalidDownloadURL:
            "更新地址与配置的 GitHub 仓库或发布版本不匹配"
        case let .network(message):
            "连接更新服务失败：\(message)"
        case let .httpStatus(status):
            "更新服务返回了 HTTP \(status)"
        case let .invalidDownload(message):
            "下载的更新文件无效：\(message)"
        case .checksumFileInvalid:
            "Release 中的 SHA-256 文件格式无效"
        case .checksumMismatch:
            "更新包 SHA-256 校验失败，已停止安装"
        case let .commandFailed(command, output):
            "\(command) 执行失败：\(output)"
        case let .invalidApplication(message):
            "更新包中的 AutoMAA.app 无效：\(message)"
        case let .localValidationTimedOut(step):
            "\(step)超时"
        case let .unsupportedInstallLocation(message):
            message
        case .installerUnavailable:
            "当前 AutoMAA.app 中缺少更新辅助程序，请手动安装最新版本"
        case let .installerLaunchFailed(message):
            "无法启动更新辅助程序：\(message)"
        case .workflowRunning:
            "当前有手动或定时流程正在运行，请结束后再安装更新"
        case .updateTimedOut:
            "等待 AutoMAA 退出超时，更新已取消"
        }
    }
}

public enum SoftwareUpdateReleaseResolver {
    static func feedURL(repository: String) throws -> URL {
        let parts = repository.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].wholeMatch(of: /[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?/) != nil,
              parts[1].wholeMatch(of: /[A-Za-z0-9._-]+/) != nil, parts[1] != ".", parts[1] != "..",
              let url = URL(string: "https://\(parts[0].lowercased()).github.io/\(parts[1])/updates/v1.json")
        else { throw SoftwareUpdateError.invalidRelease("更新仓库名称无效") }
        return url
    }

    static func newestFeedRelease(
        from data: Data, repository: String, currentVersion: String, channel: SoftwareUpdateChannel
    ) throws -> SoftwareUpdateRelease? {
        let feed: SoftwareUpdateFeed
        do {
            feed = try JSONDecoder().decode(SoftwareUpdateFeed.self, from: data)
        } catch {
            throw SoftwareUpdateError.invalidRelease("无法读取更新清单")
        }
        guard feed.schemaVersion == 1 else { throw SoftwareUpdateError.invalidRelease("不支持的更新清单版本") }
        guard feed.repository.caseInsensitiveCompare(repository) == .orderedSame else {
            throw SoftwareUpdateError.invalidRelease("更新清单的仓库与本应用不匹配")
        }
        guard let current = SoftwareVersion(currentVersion) else {
            throw SoftwareUpdateError.invalidCurrentVersion(currentVersion)
        }
        var selected: SoftwareUpdateRelease?
        var tags: Set<String> = []
        for response in feed.releases {
            guard !response.draft, let version = SoftwareVersion(response.tagName),
                  response.prerelease == version.isPrerelease, tags.insert(response.tagName).inserted else {
                throw SoftwareUpdateError.invalidRelease("清单中的版本号或发布状态无效")
            }
            let candidate = try release(from: response, version: version, repository: repository)
            guard candidate.diskImageSHA256 != nil else {
                throw SoftwareUpdateError.invalidRelease("更新清单缺少 DMG 的 SHA-256")
            }
            if channel.accepts(candidate), version > current, selected.map({ version > $0.version }) ?? true {
                selected = candidate
            }
        }
        return selected
    }

    public static func newerRelease(
        from data: Data, currentVersion: String, channel: SoftwareUpdateChannel = .stable
    ) throws -> SoftwareUpdateRelease? {
        guard let current = SoftwareVersion(currentVersion) else {
            throw SoftwareUpdateError.invalidCurrentVersion(currentVersion)
        }
        let response: GitHubReleaseResponse
        do {
            response = try JSONDecoder().decode(GitHubReleaseResponse.self, from: data)
        } catch {
            throw SoftwareUpdateError.invalidRelease(error.localizedDescription)
        }
        guard !response.draft, let version = SoftwareVersion(response.tagName),
              !response.prerelease || version.isPrerelease,
              channel == .preview || (!response.prerelease && !version.isPrerelease)
        else {
            throw SoftwareUpdateError.invalidRelease("版本号、草稿或预发布状态不符合要求")
        }
        guard version > current else { return nil }

        return try release(from: response, version: version)
    }

    public static func newestRelease(
        from data: Data, currentVersion: String, channel: SoftwareUpdateChannel
    ) throws -> SoftwareUpdateRelease? {
        let responses = try JSONDecoder().decode([GitHubReleaseResponse].self, from: data)
        return try newestRelease(from: responses, currentVersion: currentVersion, channel: channel)
    }

    fileprivate static func newestRelease(
        from responses: [GitHubReleaseResponse], currentVersion: String, channel: SoftwareUpdateChannel
    ) throws -> SoftwareUpdateRelease? {
        guard let current = SoftwareVersion(currentVersion) else {
            throw SoftwareUpdateError.invalidCurrentVersion(currentVersion)
        }
        let candidates = responses.compactMap { response -> (GitHubReleaseResponse, SoftwareVersion)? in
            guard !response.draft, let version = SoftwareVersion(response.tagName), version > current,
                  !response.prerelease || version.isPrerelease,
                  channel == .preview || (!response.prerelease && !version.isPrerelease) else { return nil }
            return (response, version)
        }.sorted { $0.1 > $1.1 }
        var missingAssets: SoftwareUpdateError?
        for (response, version) in candidates {
            do { return try release(from: response, version: version) }
            catch let error as SoftwareUpdateError {
                guard case .missingAssets = error else { throw error }
                if missingAssets == nil { missingAssets = error }
            }
        }
        if let missingAssets { throw missingAssets }
        return nil
    }

    private static func release(
        from response: GitHubReleaseResponse, version: SoftwareVersion,
        repository: String = SoftwareUpdateService.defaultRepository
    ) throws -> SoftwareUpdateRelease {
        let diskImageName = "AutoMAA-\(version)-macOS-arm64.dmg"
        let checksumName = "\(diskImageName).sha256"
        guard let diskImage = response.assets.first(where: { $0.name == diskImageName }),
              let checksum = response.assets.first(where: { $0.name == checksumName })
        else {
            throw SoftwareUpdateError.missingAssets(version.description)
        }
        guard response.assets.filter({ $0.name == diskImageName || $0.name == checksumName }).count == 2 else {
            throw SoftwareUpdateError.invalidRelease("同一版本有重名的更新附件")
        }
        guard let pageURL = URL(string: response.htmlURL),
              let diskImageURL = URL(string: diskImage.browserDownloadURL),
              let checksumURL = URL(string: checksum.browserDownloadURL)
        else {
            throw SoftwareUpdateError.invalidDownloadURL
        }
        let sha256 = try diskImage.digest.map { digest in
            guard digest.hasPrefix("sha256:") else {
                throw SoftwareUpdateError.invalidRelease("DMG 摘要格式无效")
            }
            return String(digest.dropFirst("sha256:".count))
        }
        let release = SoftwareUpdateRelease(
            version: version,
            tagName: response.tagName,
            releaseNotes: (response.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            pageURL: pageURL,
            diskImage: SoftwareUpdateAsset(name: diskImage.name, size: diskImage.size, downloadURL: diskImageURL),
            checksum: SoftwareUpdateAsset(name: checksum.name, size: checksum.size, downloadURL: checksumURL),
            publishedAt: response.publishedAt.flatMap { ISO8601DateFormatter().date(from: $0) },
            diskImageSHA256: sha256
        )
        try validate(release, repository: repository)
        return release
    }

    static func validate(_ release: SoftwareUpdateRelease, repository: String = SoftwareUpdateService.defaultRepository) throws {
        _ = try feedURL(repository: repository)
        let diskImageName = "AutoMAA-\(release.version)-macOS-arm64.dmg"
        guard release.tagName == "v\(release.version)",
              release.diskImage.name == diskImageName,
              release.checksum.name == "\(diskImageName).sha256"
        else {
            throw SoftwareUpdateError.invalidRelease("版本号或附件名称不匹配")
        }
        if let sha256 = release.diskImageSHA256, sha256.wholeMatch(of: /[0-9a-f]{64}/) == nil {
            throw SoftwareUpdateError.invalidRelease("DMG 的 SHA-256 格式无效")
        }
        let download = "download/\(release.tagName)/"
        guard matchesReleaseURL(release.pageURL, repository: repository, suffix: "tag/\(release.tagName)"),
              matchesReleaseURL(release.diskImage.downloadURL, repository: repository, suffix: download + diskImageName),
              matchesReleaseURL(release.checksum.downloadURL, repository: repository, suffix: download + release.checksum.name)
        else {
            throw SoftwareUpdateError.invalidDownloadURL
        }
        guard release.diskImage.size > 0, release.diskImage.size <= 250 * 1_024 * 1_024,
              release.checksum.size > 0, release.checksum.size <= 64 * 1_024
        else {
            throw SoftwareUpdateError.invalidRelease("附件大小超出安全范围")
        }
    }

    static func matchesReleaseURL(_ url: URL, repository: String, suffix: String) -> Bool {
        // GitHub percent-encodes the plus in some release URLs with SemVer build metadata.
        let address = url.absoluteString.replacingOccurrences(of: "%2B", with: "+", options: .caseInsensitive)
        let base = "https://github.com/\(repository)/"
        return address.prefix(base.count).caseInsensitiveCompare(base) == .orderedSame
            && address.dropFirst(base.count) == "releases/\(suffix)"
    }
}

public enum SoftwareUpdateVerifier {
    public static func expectedSHA256(from data: Data, fileName: String) throws -> String {
        guard let contents = String(data: data, encoding: .utf8) else {
            throw SoftwareUpdateError.checksumFileInvalid
        }
        for line in contents.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 2 else { continue }
            let hash = String(fields[0]).lowercased()
            let listedName = String(fields[1]).trimmingCharacters(in: CharacterSet(charactersIn: "*"))
            guard listedName == fileName,
                  hash.count == 64,
                  hash.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "0123456789abcdef").contains($0) })
            else { continue }
            return hash
        }
        throw SoftwareUpdateError.checksumFileInvalid
    }

    public static func sha256(of fileURL: URL, observeCancellation: Bool = false) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            if observeCancellation { try Task.checkCancellation() }
            guard let data = try handle.read(upToCount: 1_024 * 1_024), !data.isEmpty else { break }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

public protocol SoftwareUpdateServing: Sendable {
    var requiresLocalSigning: Bool { get }
    func prepareSignedApplication(_ prepared: PreparedSoftwareUpdate, channel: SoftwareUpdateChannel) async throws -> PreparedSoftwareUpdate
    func check(channel: SoftwareUpdateChannel) async throws -> SoftwareUpdateRelease?
    func prepare(
        _ release: SoftwareUpdateRelease, directories: AppDirectories, channel: SoftwareUpdateChannel,
        progress: @escaping @Sendable (UpdateProgress) async -> Void
    ) async throws -> PreparedSoftwareUpdate
    func restorePreparedUpdate(directories: AppDirectories, channel: SoftwareUpdateChannel) async throws -> PreparedSoftwareUpdate?
}

public actor SoftwareUpdateService: SoftwareUpdateServing {
    public static let defaultRepository = "Rememorio/AutoMAA"

    private let currentVersion: String
    private let repository: String
    private let session: URLSession
    private let commandRunner: any CommandRunning
    private let applicationValidator: SoftwareUpdateApplicationValidator
    private let cachedValidationTimeout: TimeInterval

    public nonisolated var requiresLocalSigning: Bool {
        Bundle.main.object(forInfoDictionaryKey: "AutoMAALocalSigning") != nil
    }

    public init(currentVersion: String, repository: String = defaultRepository) {
        self.currentVersion = currentVersion
        self.repository = repository
        applicationValidator = SoftwareUpdateApplicationValidator()
        commandRunner = CommandRunner()
        cachedValidationTimeout = UpdatePolicy.cachedApplicationValidationTimeout
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = UpdatePolicy.downloadStallTimeout
        configuration.timeoutIntervalForResource = UpdatePolicy.packageTimeout
        session = URLSession(configuration: configuration)
    }

    init(currentVersion: String, session: URLSession, repository: String = defaultRepository,
         applicationValidator: SoftwareUpdateApplicationValidator = .init(),
         commandRunner: any CommandRunning = CommandRunner(),
         cachedValidationTimeout: TimeInterval = UpdatePolicy.cachedApplicationValidationTimeout) {
        self.currentVersion = currentVersion
        self.repository = repository
        self.session = session
        self.applicationValidator = applicationValidator
        self.commandRunner = commandRunner
        self.cachedValidationTimeout = cachedValidationTimeout
    }

    public func check(channel: SoftwareUpdateChannel = .stable) async throws -> SoftwareUpdateRelease? {
        try await UpdateDeadline(timeout: UpdatePolicy.checkTimeout).perform(operation: "检查 AutoMAA 更新") {
            try await self.checkRelease(channel: channel)
        }
    }

    private func checkRelease(channel: SoftwareUpdateChannel) async throws -> SoftwareUpdateRelease? {
        let url = try SoftwareUpdateReleaseResolver.feedURL(repository: repository)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: UpdatePolicy.checkTimeout)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("AutoMAA/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        let data = try await fetchFeed(for: request)
        return try SoftwareUpdateReleaseResolver.newestFeedRelease(
            from: data, repository: repository, currentVersion: currentVersion, channel: channel
        )
    }

    public func prepare(
        _ release: SoftwareUpdateRelease, directories: AppDirectories, channel: SoftwareUpdateChannel = .stable,
        progress: @escaping @Sendable (UpdateProgress) async -> Void
    ) async throws -> PreparedSoftwareUpdate {
        try SoftwareUpdateReleaseResolver.validate(release, repository: repository)
        guard let digest = release.diskImageSHA256 else {
            throw SoftwareUpdateError.invalidRelease("更新清单缺少 DMG 的 SHA-256")
        }
        guard channel.allows(release, currentVersion: currentVersion) else {
            throw SoftwareUpdateError.invalidRelease("候选版本不符合当前更新通道或没有更新")
        }
        try Task.checkCancellation()
        try directories.prepare()
        let updatesRoot = directories.root.appending(path: "Updates", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: updatesRoot, withIntermediateDirectories: true)
        for previous in (try? FileManager.default.contentsOfDirectory(
            at: updatesRoot,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )) ?? [] {
            try? FileManager.default.removeItem(at: previous)
        }
        let workingDirectory = updatesRoot.appending(
            path: "\(release.version)-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)

        do {
            let diskImageURL = workingDirectory.appending(path: release.diskImage.name)
            try await UpdateDeadline(timeout: UpdatePolicy.packageTimeout).perform(operation: "下载 AutoMAA 更新附件") {
                try await self.verifyChecksumAsset(release, in: workingDirectory, progress: progress)
                try await self.download(release.diskImage, to: diskImageURL, message: "正在下载 AutoMAA 更新包…", progress: progress)
            }
            await progress(.init(message: "下载完成，正在校验更新包…"))

            let actual = try SoftwareUpdateVerifier.sha256(of: diskImageURL, observeCancellation: true)
            guard digest == actual else { throw SoftwareUpdateError.checksumMismatch }

            try await verifyDiskImage(diskImageURL)
            await progress(.init(message: "正在检查应用版本、架构与代码签名…"))
            let stagedApplication = try await stageApplication(
                from: diskImageURL,
                in: workingDirectory,
                expectedVersion: release.version.description
            )
            try Task.checkCancellation()
            let prepared = PreparedSoftwareUpdate(
                release: release,
                applicationURL: stagedApplication,
                workingDirectory: workingDirectory
            )
            try PreparedSoftwareUpdateStore(directories: directories, repository: repository).save(prepared)
            return prepared
        } catch {
            try? FileManager.default.removeItem(at: workingDirectory)
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
    }

    public func restorePreparedUpdate(directories: AppDirectories, channel: SoftwareUpdateChannel = .stable) async throws -> PreparedSoftwareUpdate? {
        try Task.checkCancellation()
        let store = PreparedSoftwareUpdateStore(directories: directories, repository: repository)
        let prepared: PreparedSoftwareUpdate
        do {
            guard let stored = try store.load() else { return nil }
            prepared = stored
        } catch {
            try Task.checkCancellation()
            store.clear()
            return nil
        }
        try Task.checkCancellation()
        guard channel.allows(prepared.release, currentVersion: currentVersion) else {
            store.clear()
            return nil
        }
        do {
            try await UpdateDeadline(timeout: cachedValidationTimeout).perform(operation: "本地更新校验") {
                try await self.applicationValidator.validate(
                    prepared.applicationURL,
                    expectedVersion: prepared.release.version.description
                )
            }
            try Task.checkCancellation()
            return prepared
        } catch {
            try Task.checkCancellation()
            switch error {
            case let timeout as UpdateTimeoutError:
                throw SoftwareUpdateError.localValidationTimedOut(timeout.operation)
            case SoftwareUpdateError.invalidApplication:
                store.clear()
                return nil
            default:
                throw error
            }
        }
    }

    private func verifyChecksumAsset(_ release: SoftwareUpdateRelease, in directory: URL,
                                     progress: @escaping @Sendable (UpdateProgress) async -> Void) async throws {
        let url = directory.appending(path: release.checksum.name)
        try await download(release.checksum, to: url, message: "正在下载校验文件…", progress: progress)
        let expected = try SoftwareUpdateVerifier.expectedSHA256(from: Data(contentsOf: url), fileName: release.diskImage.name)
        guard release.diskImageSHA256 == expected else { throw SoftwareUpdateError.checksumMismatch }
    }

    public func prepareSignedApplication(
        _ prepared: PreparedSoftwareUpdate, channel: SoftwareUpdateChannel
    ) async throws -> PreparedSoftwareUpdate {
        guard requiresLocalSigning, let signing = try LocalUpdateSigning.policy(for: Bundle.main.bundleURL),
              signing.repository == repository else {
            throw SoftwareUpdateError.invalidApplication("无法确认当前应用的本机签名设置")
        }
        let directory = prepared.workingDirectory.appending(path: "Signing-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            let app = try await restageForSigning(prepared, channel: channel, in: directory)
            try await signing.sign(app, using: commandRunner)
            try await applicationValidator.validate(app, expectedVersion: prepared.release.version.description)
            return PreparedSoftwareUpdate(release: prepared.release, applicationURL: app, workingDirectory: directory)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    // The persisted manifest and staged .app are not proof of origin. Recheck the feed and release
    // asset, then extract a private copy from the verified disk image without touching the cached app.
    func restageForSigning(_ prepared: PreparedSoftwareUpdate, channel: SoftwareUpdateChannel, in directory: URL) async throws -> URL {
        guard let release = try await check(channel: channel),
              release.tagName == prepared.release.tagName, release.diskImage == prepared.release.diskImage,
              release.checksum == prepared.release.checksum, let digest = release.diskImageSHA256,
              digest == prepared.release.diskImageSHA256 else {
            throw SoftwareUpdateError.invalidRelease("更新清单已变化，请重新检查更新")
        }
        try await UpdateDeadline(timeout: UpdatePolicy.checkTimeout).perform(operation: "重新核对发布校验文件") {
            try await self.verifyChecksumAsset(release, in: directory) { _ in }
        }
        try Task.checkCancellation()
        let source = prepared.workingDirectory.appending(path: release.diskImage.name)
        let image = directory.appending(path: release.diskImage.name)
        guard let values = try? source.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink == false, values.fileSize == release.diskImage.size else {
            throw SoftwareUpdateError.invalidDownload("本地磁盘映像缺失或大小不符，请重新下载")
        }
        try FileManager.default.copyItem(at: source, to: image)
        defer { try? FileManager.default.removeItem(at: image) }
        guard try SoftwareUpdateVerifier.sha256(of: image, observeCancellation: true) == digest else {
            throw SoftwareUpdateError.checksumMismatch
        }
        try await verifyDiskImage(image)
        return try await stageApplication(from: image, in: directory, expectedVersion: release.version.description)
    }

    private func download(
        _ asset: SoftwareUpdateAsset, to destination: URL, message: String,
        progress: @escaping @Sendable (UpdateProgress) async -> Void
    ) async throws {
        var lastError: Error = SoftwareUpdateError.network("未知网络错误")
        for attempt in 0..<UpdatePolicy.maximumAttempts {
            do {
                try Task.checkCancellation()
                let title = attempt == 0 ? message : "重试下载（\(attempt)/\(UpdatePolicy.maximumAttempts - 1)）· \(message)"
                await progress(.init(message: title, download: .init(receivedBytes: 0, totalBytes: Int64(asset.size))))
                try await downloadOnce(asset, to: destination) { download in
                    await progress(.init(message: title, download: download))
                }
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                guard attempt + 1 < UpdatePolicy.maximumAttempts, isRetryable(error) else { throw error }
                await progress(.init(message: "下载中断，正在等待重试…"))
                try await Task.sleep(for: UpdatePolicy.retryDelay)
            }
        }
        throw lastError
    }

    func downloadOnce(
        _ asset: SoftwareUpdateAsset, to destination: URL,
        progress: @escaping @Sendable (DownloadProgress) async -> Void
    ) async throws {
        var request = URLRequest(url: asset.downloadURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: UpdatePolicy.downloadStallTimeout)
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        request.setValue("AutoMAA/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        let temporaryURL: URL
        let response: URLResponse
        let (updates, continuation) = AsyncStream<DownloadProgress>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let observer = Task {
            for await update in updates {
                guard !Task.isCancelled else { break }
                await progress(update)
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        let delegate = UpdateDownloadDelegate(updates: continuation, expectedSize: Int64(asset.size))
        do {
            (temporaryURL, response) = try await session.download(for: request, delegate: delegate)
            delegate.stopObserving()
            continuation.finish()
            await observer.value
        } catch {
            delegate.stopObserving()
            continuation.finish()
            observer.cancel()
            await observer.value
            if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            throw SoftwareUpdateError.network(error.localizedDescription)
        }
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode)
        else {
            throw SoftwareUpdateError.httpStatus((response as? HTTPURLResponse)?.statusCode ?? -1)
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: temporaryURL.path)
        let downloadedSize = (attributes[.size] as? NSNumber)?.intValue ?? 0
        guard downloadedSize == asset.size else {
            throw SoftwareUpdateError.invalidDownload("\(asset.name) 大小不一致")
        }
        try FileManager.default.moveItem(at: temporaryURL, to: destination)
    }

    private func fetchFeed(for request: URLRequest) async throws -> Data {
        var lastError: Error = SoftwareUpdateError.network("未知网络错误")
        for attempt in 0..<UpdatePolicy.maximumAttempts {
            do {
                let (bytes, response) = try await session.bytes(for: request)
                defer { bytes.task.cancel() }
                guard let http = response as? HTTPURLResponse else { throw SoftwareUpdateError.network("未收到 HTTP 响应") }
                guard (200..<300).contains(http.statusCode) else { throw SoftwareUpdateError.httpStatus(http.statusCode) }
                let limit = 1_024 * 1_024
                guard http.expectedContentLength <= limit else { throw SoftwareUpdateError.invalidRelease("更新清单过大") }
                var body = Data()
                for try await byte in bytes {
                    guard body.count < limit else { throw SoftwareUpdateError.invalidRelease("更新清单过大") }
                    body.append(byte)
                }
                return body
            } catch let error as SoftwareUpdateError {
                throw error
            } catch {
                if Task.isCancelled || (error as? URLError)?.code == .cancelled {
                    throw CancellationError()
                }
                lastError = SoftwareUpdateError.network(error.localizedDescription)
                guard attempt + 1 < UpdatePolicy.maximumAttempts else { break }
                try await Task.sleep(for: UpdatePolicy.retryDelay)
            }
        }
        throw lastError
    }

    private func isRetryable(_ error: Error) -> Bool {
        switch error {
        case SoftwareUpdateError.network:
            true
        case let SoftwareUpdateError.httpStatus(status):
            status == 408 || status == 429 || (500...599).contains(status)
        case SoftwareUpdateError.invalidDownload:
            true
        default:
            false
        }
    }

    private func verifyDiskImage(_ diskImageURL: URL) async throws {
        let result = try await runLocalCommand("/usr/bin/hdiutil", ["verify", diskImageURL.path], timeout: 120)
        try result.requireUpdateSuccess("校验磁盘映像")
    }

    func stageApplication(
        from diskImageURL: URL,
        in workingDirectory: URL,
        expectedVersion: String
    ) async throws -> URL {
        let mountRoot = workingDirectory.appending(path: "Mount", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: mountRoot, withIntermediateDirectories: true)
        let destination = workingDirectory.appending(path: "AutoMAA.app", directoryHint: .isDirectory)
        do {
            let attach = try await runLocalCommand("/usr/bin/hdiutil", [
                "attach", "-nobrowse", "-readonly", "-plist", "-mountroot", mountRoot.path, diskImageURL.path
            ], timeout: 120)
            try attach.requireUpdateSuccess("挂载磁盘映像")
            let mountedURL = try mountPoint(from: attach.standardOutput, under: mountRoot)
            let source = mountedURL.appending(path: "AutoMAA.app", directoryHint: .isDirectory)
            try await applicationValidator.validate(source, expectedVersion: expectedVersion)
            let copy = try await runLocalCommand("/usr/bin/ditto", [source.path, destination.path], timeout: 180)
            try copy.requireUpdateSuccess("暂存 AutoMAA.app")
            try await applicationValidator.validate(destination, expectedVersion: expectedVersion)
        } catch {
            try await detachVolumes(in: mountRoot)
            throw error
        }
        try await detachVolumes(in: mountRoot)
        return destination
    }

    private func mountPoint(from output: String, under mountRoot: URL) throws -> URL {
        guard let data = output.data(using: .utf8),
              let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let entities = plist["system-entities"] as? [[String: Any]],
              let mountPath = entities.compactMap({ $0["mount-point"] as? String }).last
        else {
            throw SoftwareUpdateError.invalidDownload("无法读取磁盘映像挂载点")
        }
        let mountURL = URL(filePath: mountPath).resolvingSymlinksInPath().standardizedFileURL
        let rootPath = mountRoot.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        guard mountURL.path.hasPrefix(rootPath) else {
            throw SoftwareUpdateError.invalidDownload("磁盘映像挂载到了意外位置")
        }
        return mountURL
    }

    private func detachVolumes(in mountRoot: URL) async throws {
        let volumes = try FileManager.default.contentsOfDirectory(at: mountRoot, includingPropertiesForKeys: nil)
        var cleanupError: Error?
        for volume in volumes {
            let result = try? await runLocalCommand("/usr/bin/hdiutil", ["detach", volume.path],
                                                    timeout: 30, observeCancellation: false)
            if result?.succeeded == true || !FileManager.default.fileExists(atPath: volume.path) { continue }
            do {
                let forced = try await runLocalCommand("/usr/bin/hdiutil", ["detach", "-force", volume.path],
                                                       timeout: 30, observeCancellation: false)
                try forced.requireUpdateSuccess("卸载磁盘映像")
            } catch {
                cleanupError = error
            }
        }
        if let cleanupError { throw cleanupError }
    }

    private func runLocalCommand(_ executable: String, _ arguments: [String], timeout: TimeInterval,
                                 observeCancellation: Bool = true) async throws -> CommandResult {
        try await commandRunner.run(executable: executable, arguments: arguments, environment: [:],
            timeout: timeout, observeCancellation: observeCancellation, startupScreenshotPolicy: nil, startupUpdateWait: nil)
    }
}

private extension CommandResult {
    func requireUpdateSuccess(_ action: String) throws {
        if cancelled { throw CancellationError() }
        if timedOut { throw SoftwareUpdateError.localValidationTimedOut(action) }
        guard succeeded else {
            let details = combinedOutput.isEmpty ? "退出码 \(exitCode)" : String(combinedOutput.prefix(300))
            throw SoftwareUpdateError.commandFailed(action, details)
        }
    }
}

public struct SoftwareUpdateApplicationValidator: Sendable {
    private let commandRunner: any CommandRunning

    public init() { self.init(commandRunner: CommandRunner()) }

    init(commandRunner: any CommandRunning) { self.commandRunner = commandRunner }

    public func validate(_ applicationURL: URL, expectedVersion: String?) async throws {
        try Task.checkCancellation()
        let values = try applicationURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        let infoURL = applicationURL.appending(path: "Contents/Info.plist")
        guard values.isDirectory == true, values.isSymbolicLink != true,
              applicationURL.pathExtension == "app",
              let infoData = try? Data(contentsOf: infoURL),
              let info = try? PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == "com.rememorio.AutoMAA"
        else {
            throw SoftwareUpdateError.invalidApplication("Bundle ID 或目录结构不正确")
        }
        try ApplicationReleaseVersion.validate(info: info, expectedVersion: expectedVersion)
        guard let executableName = info["CFBundleExecutable"] as? String,
              !executableName.isEmpty,
              !executableName.contains("/"),
              !executableName.contains("\\")
        else {
            throw SoftwareUpdateError.invalidApplication("缺少主执行文件")
        }
        let executableURL = applicationURL.appending(path: "Contents/MacOS/\(executableName)")
        guard FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            throw SoftwareUpdateError.invalidApplication("主执行文件不可执行")
        }

        let architecture = try await runCheck("应用架构校验",
            executable: "/usr/bin/lipo",
            arguments: ["-archs", executableURL.path],
            timeout: UpdatePolicy.applicationArchitectureTimeout
        )
        guard architecture.exitCode == 0,
              architecture.standardOutput.split(whereSeparator: \.isWhitespace).contains("arm64")
        else {
            throw SoftwareUpdateError.invalidApplication("不包含 arm64 可执行文件")
        }

        let signature = try await runCheck("代码签名校验",
            executable: "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", "--verbose=2", applicationURL.path],
            timeout: UpdatePolicy.applicationSignatureTimeout
        )
        guard signature.exitCode == 0 else {
            let output = signature.combinedOutput.isEmpty ? "代码签名校验失败" : String(signature.combinedOutput.prefix(300))
            throw SoftwareUpdateError.invalidApplication(output)
        }
    }

    private func runCheck(_ step: String, executable: String, arguments: [String], timeout: TimeInterval) async throws -> CommandResult {
        let result = try await commandRunner.run(executable: executable, arguments: arguments, environment: [:],
            timeout: timeout, observeCancellation: true, startupScreenshotPolicy: nil, startupUpdateWait: nil)
        try Task.checkCancellation()
        if result.cancelled { throw CancellationError() }
        if result.timedOut { throw SoftwareUpdateError.localValidationTimedOut(step) }
        return result
    }
}

public struct SoftwareUpdateInstallationRequest: Sendable {
    public let currentApplicationURL: URL
    public let stagedApplicationURL: URL
    public let expectedVersion: String
    public let relaunch: Bool

    public init(
        currentApplicationURL: URL,
        stagedApplicationURL: URL,
        expectedVersion: String,
        relaunch: Bool = true
    ) {
        self.currentApplicationURL = currentApplicationURL
        self.stagedApplicationURL = stagedApplicationURL
        self.expectedVersion = expectedVersion
        self.relaunch = relaunch
    }
}

public struct SoftwareUpdateInstaller: Sendable {
    private let commandRunner = CommandRunner()
    private let validator = SoftwareUpdateApplicationValidator()

    public init() {}

    public static func validateInstallLocation(_ applicationURL: URL) throws {
        guard applicationURL.pathExtension == "app",
              applicationURL.lastPathComponent == "AutoMAA.app"
        else {
            throw SoftwareUpdateError.unsupportedInstallLocation("请先将 AutoMAA.app 放入“应用程序”文件夹并重新打开")
        }
        let values = try applicationURL.resourceValues(forKeys: [.volumeIsReadOnlyKey, .isSymbolicLinkKey])
        guard values.volumeIsReadOnly != true, values.isSymbolicLink != true else {
            throw SoftwareUpdateError.unsupportedInstallLocation("当前 App 位于只读磁盘映像中，请先拖入“应用程序”文件夹")
        }
        let parent = applicationURL.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            throw SoftwareUpdateError.unsupportedInstallLocation("AutoMAA 所在目录不可写，请手动从 DMG 更新")
        }
    }

    public func install(
        _ request: SoftwareUpdateInstallationRequest,
        beforeRelaunch: @Sendable () throws -> Void = {}
    ) async throws {
        try Self.validateInstallLocation(request.currentApplicationURL)
        try await validator.validate(request.currentApplicationURL, expectedVersion: nil)
        let signing = try LocalUpdateSigning.policy(for: request.currentApplicationURL)
        func validateCandidate(_ app: URL) async throws {
            try await validator.validate(app, expectedVersion: request.expectedVersion)
            guard try LocalUpdateSigning.policy(for: app) == signing else {
                throw SoftwareUpdateError.invalidApplication("更新未延续原签名模式、证书或仓库，已停止安装")
            }
        }
        try await validateCandidate(request.stagedApplicationURL)

        let manager = FileManager.default
        let parent = request.currentApplicationURL.deletingLastPathComponent()
        let token = UUID().uuidString
        let replacement = parent.appending(path: ".AutoMAA-update-\(token).app", directoryHint: .isDirectory)
        let backup = parent.appending(path: ".AutoMAA-backup-\(token).app", directoryHint: .isDirectory)
        defer { try? manager.removeItem(at: replacement) }

        let copy = try await commandRunner.run(
            executable: "/usr/bin/ditto",
            arguments: [request.stagedApplicationURL.path, replacement.path],
            timeout: 180,
            observeCancellation: false
        )
        try copy.requireUpdateSuccess("复制新版本")
        try await validateCandidate(replacement)

        try manager.moveItem(at: request.currentApplicationURL, to: backup)
        do {
            try manager.moveItem(at: replacement, to: request.currentApplicationURL)
            try await validateCandidate(request.currentApplicationURL)
            try beforeRelaunch()
            if request.relaunch {
                let opened = try await commandRunner.run(
                    executable: "/usr/bin/open",
                    arguments: [request.currentApplicationURL.path],
                    timeout: 30,
                    observeCancellation: false
                )
                try opened.requireUpdateSuccess("重新打开 AutoMAA")
            }
            try? manager.removeItem(at: backup)
        } catch {
            try? manager.removeItem(at: request.currentApplicationURL)
            try? manager.moveItem(at: backup, to: request.currentApplicationURL)
            throw error
        }
    }
}

public struct SoftwareUpdateResult: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case success
        case failure
    }

    public let status: Status
    public let version: String
    public let message: String
    public let createdAt: Date

    public init(status: Status, version: String, message: String, createdAt: Date = .now) {
        self.status = status
        self.version = version
        self.message = message
        self.createdAt = createdAt
    }
}

public struct SoftwareUpdateResultStore: Sendable {
    public let url: URL

    public init(directories: AppDirectories) {
        url = directories.root.appending(path: "update-result.json")
    }

    public init(url: URL) {
        self.url = url
    }

    public func save(_ result: SoftwareUpdateResult) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(result).write(to: url, options: .atomic)
    }

    public func loadAndClear() -> SoftwareUpdateResult? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let result = try? decoder.decode(SoftwareUpdateResult.self, from: data)
        try? FileManager.default.removeItem(at: url)
        return result
    }
}

private struct SoftwareUpdateFeed: Decodable {
    let schemaVersion: Int
    let repository: String
    let releases: [GitHubReleaseResponse]
}

private struct GitHubReleaseResponse: Decodable {
    struct Asset: Decodable {
        let name: String
        let size: Int
        let browserDownloadURL: String
        let digest: String?

        enum CodingKeys: String, CodingKey {
            case name
            case size
            case digest
            case browserDownloadURL = "browser_download_url"
        }
    }

    let tagName: String
    let htmlURL: String
    let body: String?
    let draft: Bool
    let prerelease: Bool
    let assets: [Asset]
    let publishedAt: String?

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case htmlURL = "html_url"
        case body
        case draft
        case prerelease
        case assets
        case publishedAt = "published_at"
    }
}
