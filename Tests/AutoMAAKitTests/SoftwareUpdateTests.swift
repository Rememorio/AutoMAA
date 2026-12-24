import Foundation
import XCTest
@testable import AutoMAAKit

final class SoftwareUpdateTests: XCTestCase {
    func testSoftwareVersionComparison() throws {
        let old = try XCTUnwrap(SoftwareVersion("v0.1.9"))
        let current = try XCTUnwrap(SoftwareVersion("0.2.0"))
        let next = try XCTUnwrap(SoftwareVersion("0.2.1-beta.1"))

        XCTAssertLessThan(old, current)
        XCTAssertLessThan(current, next)
        XCTAssertEqual(next.description, "0.2.1-beta.1")
        XCTAssertNil(SoftwareVersion("latest"))
        XCTAssertNil(SoftwareVersion("1.2"))
    }

    func testReleaseResolverSelectsExactArm64Assets() throws {
        let data = releaseJSON(version: "0.2.0")

        let release = try XCTUnwrap(
            SoftwareUpdateReleaseResolver.newerRelease(from: data, currentVersion: "0.1.1")
        )

        XCTAssertEqual(release.version.description, "0.2.0")
        XCTAssertEqual(release.diskImage.name, "AutoMAA-0.2.0-macOS-arm64.dmg")
        XCTAssertEqual(release.checksum.name, "AutoMAA-0.2.0-macOS-arm64.dmg.sha256")
        XCTAssertEqual(release.releaseNotes, "更新说明")
    }

    func testReleaseResolverIgnoresCurrentOrOlderVersion() throws {
        XCTAssertNil(
            try SoftwareUpdateReleaseResolver.newerRelease(
                from: releaseJSON(version: "0.1.1"),
                currentVersion: "0.1.1"
            )
        )
        XCTAssertNil(
            try SoftwareUpdateReleaseResolver.newerRelease(
                from: releaseJSON(version: "0.1.0"),
                currentVersion: "0.1.1"
            )
        )
    }

    func testReleaseResolverRejectsUntrustedAssetURL() {
        let data = releaseJSON(version: "0.2.0", host: "example.invalid")

        XCTAssertThrowsError(
            try SoftwareUpdateReleaseResolver.newerRelease(from: data, currentVersion: "0.1.1")
        ) { error in
            XCTAssertEqual(error as? SoftwareUpdateError, .invalidDownloadURL)
        }
    }

    func testChecksumParsingAndStreamingHash() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appending(path: "AutoMAA-0.2.0-macOS-arm64.dmg")
        try Data("hello".utf8).write(to: file)
        let expected = "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
        let checksum = Data("\(expected)  \(file.lastPathComponent)\n".utf8)

        XCTAssertEqual(
            try SoftwareUpdateVerifier.expectedSHA256(from: checksum, fileName: file.lastPathComponent),
            expected
        )
        XCTAssertEqual(try SoftwareUpdateVerifier.sha256(of: file), expected)
    }

    func testAssetTransferUsesDownloadInactivityTimeout() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let service = updateService(routes: ["https://update.invalid/asset": Data([1, 2, 3])])
        let asset = SoftwareUpdateAsset(name: "asset", size: 3, downloadURL: URL(string: "https://update.invalid/asset")!)
        try await service.downloadOnce(asset, to: root.appending(path: "asset")) { _ in }
        XCTAssertEqual(ReleaseUpdateURLProtocol.state.lastRequestTimeout, UpdatePolicy.downloadStallTimeout)
    }

    func testInterruptedAttachmentAlwaysDetachesAnAlreadyMountedVolume() async throws {
        for cancelled in [false, true] {
            let root = temporaryRoot()
            defer { try? FileManager.default.removeItem(at: root) }
            let mounted = root.appending(path: "Mount/AutoMAA")
            let commands = InterruptedMountCommands(mounted: mounted, cancelled: cancelled)
            let service = SoftwareUpdateService(currentVersion: "1.0.0", session: .shared, commandRunner: commands)
            do {
                _ = try await service.stageApplication(from: root.appending(path: "test.dmg"), in: root, expectedVersion: "2.0.0")
                XCTFail("An interrupted attachment must not stage an app")
            } catch is CancellationError {
                XCTAssertTrue(cancelled)
            } catch {
                XCTAssertFalse(cancelled)
                XCTAssertEqual(error as? SoftwareUpdateError, .localValidationTimedOut("挂载磁盘映像"))
            }
            let cleanup = await commands.detachCalls
            XCTAssertEqual(cleanup.map { Array($0.dropLast()) }, [["detach"], ["detach", "-force"]])
            for arguments in cleanup {
                let path = try XCTUnwrap(arguments.last)
                let actual = URL(filePath: path).resolvingSymlinksInPath().standardizedFileURL
                XCTAssertEqual(actual.path, mounted.resolvingSymlinksInPath().standardizedFileURL.path)
            }
        }
    }

    func testUpdateResultStoreConsumesResultOnce() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SoftwareUpdateResultStore(directories: AppDirectories(root: root))
        let result = SoftwareUpdateResult(
            status: .success,
            version: "0.2.0",
            message: "更新成功",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )

        try store.save(result)

        XCTAssertEqual(store.loadAndClear(), result)
        XCTAssertNil(store.loadAndClear())
    }

    func testPreparedUpdateStoreRoundTripsOnlyInsideUpdatesDirectory() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        let release = try XCTUnwrap(
            SoftwareUpdateReleaseResolver.newerRelease(from: releaseJSON(version: "0.2.0"), currentVersion: "0.1.1")
        )
        let workingDirectory = root
            .appending(path: "Updates", directoryHint: .isDirectory)
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let applicationURL = workingDirectory.appending(path: "AutoMAA.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: applicationURL, withIntermediateDirectories: true)
        let prepared = PreparedSoftwareUpdate(
            release: release,
            applicationURL: applicationURL,
            workingDirectory: workingDirectory
        )
        let store = PreparedSoftwareUpdateStore(directories: directories)

        try store.save(prepared)

        XCTAssertEqual(try store.load(), prepared)
    }

    func testPreparedUpdateStoreRejectsWorkingDirectoryOutsideUpdatesRoot() throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        let release = try XCTUnwrap(
            SoftwareUpdateReleaseResolver.newerRelease(from: releaseJSON(version: "0.2.0"), currentVersion: "0.1.1")
        )
        let workingDirectory = root.appending(path: "Outside", directoryHint: .isDirectory)
        let prepared = PreparedSoftwareUpdate(
            release: release,
            applicationURL: workingDirectory.appending(path: "AutoMAA.app", directoryHint: .isDirectory),
            workingDirectory: workingDirectory
        )

        XCTAssertThrowsError(try PreparedSoftwareUpdateStore(directories: directories).save(prepared))
    }

    func testStableChannelRejectsPrereleasesRegardlessOfGitHubFlag() throws {
        for markedPrerelease in [false, true] {
            XCTAssertThrowsError(try SoftwareUpdateReleaseResolver.newerRelease(
                from: releaseJSON(version: "0.16.0-beta.1", prerelease: markedPrerelease), currentVersion: "0.15.10"))
        }
        let releases = [releaseObject(version: "0.16.0-beta.1", prerelease: true), releaseObject(version: "0.15.11")]
        let stable = try SoftwareUpdateReleaseResolver.newestRelease(
            from: JSONSerialization.data(withJSONObject: releases), currentVersion: "0.15.10", channel: .stable)
        XCTAssertEqual(stable?.version.description, "0.15.11")
    }

    func testPreviewChannelSelectsHighestSemanticVersionAndNeverDowngrades() throws {
        let releases = [releaseObject(version: "0.16.0-beta.10", prerelease: true),
                        releaseObject(version: "0.16.0"), releaseObject(version: "0.16.0-rc.1", prerelease: true),
                        releaseObject(version: "0.16.0-beta.2", prerelease: true)]
        let data = try JSONSerialization.data(withJSONObject: releases)
        let newest = try SoftwareUpdateReleaseResolver.newestRelease(from: data, currentVersion: "0.15.10", channel: .preview)
        XCTAssertEqual(newest?.version.description, "0.16.0")
        XCTAssertNil(try SoftwareUpdateReleaseResolver.newestRelease(from: data, currentVersion: "0.16.0", channel: .preview))
        XCTAssertNil(try SoftwareUpdateReleaseResolver.newestRelease(
            from: JSONSerialization.data(withJSONObject: [releaseObject(version: "0.15.10")]),
            currentVersion: "0.16.0-beta.1", channel: .stable))
        let beta = try XCTUnwrap(SoftwareUpdateReleaseResolver.newerRelease(
            from: releaseJSON(version: "0.16.0-beta.10", prerelease: true), currentVersion: "0.16.0-beta.2", channel: .preview))
        XCTAssertFalse(SoftwareUpdateChannel.stable.accepts(beta))
        XCTAssertTrue(SoftwareUpdateChannel.preview.allows(beta, currentVersion: "0.16.0-beta.2"))
        XCTAssertFalse(SoftwareUpdateChannel.preview.allows(beta, currentVersion: "0.16.0"))
    }

    func testPreviewIgnoresDraftsAndInconsistentReleaseMetadata() throws {
        let releases = [releaseObject(version: "99.0.0-beta.1", prerelease: true, draft: true),
                        releaseObject(version: "98.0.0", prerelease: true),
                        releaseObject(version: "invalid"), releaseObject(version: "0.16.0-beta.1", prerelease: true)]
        let selected = try SoftwareUpdateReleaseResolver.newestRelease(
            from: JSONSerialization.data(withJSONObject: releases), currentVersion: "0.15.10", channel: .preview)
        XCTAssertEqual(selected?.version.description, "0.16.0-beta.1")
        XCTAssertThrowsError(try SoftwareUpdateReleaseResolver.newerRelease(
            from: releaseJSON(version: "0.16.0", prerelease: true), currentVersion: "0.15.10", channel: .preview))
    }

    func testMissingAssetsFallBackToNewestCompleteReleaseAndRemainAnErrorWhenAllAreMissing() throws {
        let missing = releaseObject(version: "0.17.0-beta.1", prerelease: true, hasAssets: false)
        let complete = releaseObject(version: "0.16.0-beta.1", prerelease: true)
        let selected = try SoftwareUpdateReleaseResolver.newestRelease(
            from: JSONSerialization.data(withJSONObject: [complete, missing]), currentVersion: "0.15.10", channel: .preview)
        XCTAssertEqual(selected?.version.description, "0.16.0-beta.1")
        XCTAssertThrowsError(try SoftwareUpdateReleaseResolver.newestRelease(
            from: JSONSerialization.data(withJSONObject: [missing]), currentVersion: "0.15.10", channel: .preview)) { error in
            XCTAssertEqual(error as? SoftwareUpdateError, .missingAssets("0.17.0-beta.1"))
        }
    }

    func testPreviewDoesNotHideUntrustedAssetErrorsBehindAnOlderRelease() throws {
        let releases = [releaseObject(version: "0.17.0-beta.1", host: "example.invalid", prerelease: true),
                        releaseObject(version: "0.16.0")]
        XCTAssertThrowsError(try SoftwareUpdateReleaseResolver.newestRelease(
            from: JSONSerialization.data(withJSONObject: releases), currentVersion: "0.15.10", channel: .preview)) { error in
            XCTAssertEqual(error as? SoftwareUpdateError, .invalidDownloadURL)
        }
    }

    func testValidationRequiresExactBuildMetadataIdentity() throws {
        let original = try XCTUnwrap(SoftwareUpdateReleaseResolver.newerRelease(
            from: releaseJSON(version: "0.16.0-beta.1+build.1", prerelease: true), currentVersion: "0.15.10", channel: .preview))
        XCTAssertEqual(original.diskImage.name, "AutoMAA-0.16.0-beta.1+build.1-macOS-arm64.dmg")
        let mismatch = SoftwareUpdateRelease(version: original.version, tagName: "v0.16.0-beta.1+build.2",
            releaseNotes: original.releaseNotes, pageURL: original.pageURL, diskImage: original.diskImage, checksum: original.checksum)
        XCTAssertThrowsError(try SoftwareUpdateReleaseResolver.validate(mismatch))
        XCTAssertNil(try SoftwareUpdateReleaseResolver.newerRelease(
            from: releaseJSON(version: "0.16.0-beta.1+build.2", prerelease: true),
            currentVersion: "0.16.0-beta.1+build.1", channel: .preview))
    }

    func testBothChannelsUseTheConfiguredPagesFeedAndSelectBySemanticVersion() async throws {
        let repo = "Example-Owner/Fork"
        let url = "https://example-owner.github.io/Fork/updates/v1.json"
        let releases = [releaseObject(version: "0.17.0-beta.2", prerelease: true, repository: repo),
                        releaseObject(version: "0.16.0", repository: repo),
                        releaseObject(version: "0.17.0-beta.10", prerelease: true, repository: repo)]
        let service = updateService(routes: [url: try feedData(releases, repository: repo)], repository: repo)
        let stable = try await service.check(channel: .stable)
        let preview = try await service.check(channel: .preview)
        XCTAssertEqual(stable?.version.description, "0.16.0")
        XCTAssertEqual(preview?.version.description, "0.17.0-beta.10")
        XCTAssertEqual(preview?.diskImageSHA256, String(repeating: "a", count: 64))
        XCTAssertEqual(ReleaseUpdateURLProtocol.state.requestedURLs(), [url, url])
    }

    func testFeedRejectsInvalidRepositorySchemaAndReleaseMetadata() throws {
        let valid = releaseObject(version: "0.16.0")
        let invalidDraft = releaseObject(version: "0.16.0", draft: true)
        let invalidChannel = releaseObject(version: "0.16.0-rc.1")
        for data in try [feedData([valid], repository: "Example/Fork"), feedData([valid], schemaVersion: 2),
                         feedData([invalidDraft]), feedData([invalidChannel]), feedData([valid, valid]), Data("{}".utf8)] {
            XCTAssertThrowsError(try SoftwareUpdateReleaseResolver.newestFeedRelease(from: data,
                repository: SoftwareUpdateService.defaultRepository, currentVersion: "1.0.0", channel: .stable))
        }
        for repo in ["Example/..", "Example/other/repo", "Example/R?repo", "invalid.host/Test"] {
            XCTAssertThrowsError(try SoftwareUpdateReleaseResolver.feedURL(repository: repo))
        }
        XCTAssertNil(try SoftwareUpdateReleaseResolver.newestFeedRelease(from: feedData([]),
            repository: SoftwareUpdateService.defaultRepository, currentVersion: "0.1.0", channel: .preview))
    }

    func testFeedRequiresCanonicalReleaseAndAssetLocationsAndSHA256() throws {
        let valid = releaseObject(version: "0.16.0+build.1")
        let assets = try XCTUnwrap(valid["assets"] as? [[String: Any]])
        let location = try XCTUnwrap(assets.first?["browser_download_url"] as? String)
        var cases: [[String: Any]] = []
        for field in ["html_url", "browser_download_url"] {
            let original = field == "html_url" ? try XCTUnwrap(valid[field] as? String) : location
            for address in [original.replacingOccurrences(of: "Rememorio/", with: "AnotherOwner/"),
                            original.replacingOccurrences(of: "v0.16.0", with: "v0.16.1"),
                            original + "?redirect=elsewhere", original + "/other"] {
                var candidate = valid
                if field == "html_url" { candidate[field] = address }
                else {
                    var changed = assets
                    changed[0][field] = address
                    candidate["assets"] = changed
                }
                cases.append(candidate)
            }
        }
        for digest in [nil, "", "sha256:abc", "sha512:" + String(repeating: "a", count: 64),
                       "sha256:" + String(repeating: "A", count: 64)] as [String?] {
            var candidate = valid
            var changed = assets
            changed[0]["digest"] = digest
            candidate["assets"] = changed
            cases.append(candidate)
        }
        for candidate in cases {
            XCTAssertThrowsError(try SoftwareUpdateReleaseResolver.newestFeedRelease(from: feedData([candidate]),
                repository: SoftwareUpdateService.defaultRepository, currentVersion: "0.15.10", channel: .stable))
        }
        var escaped = valid
        var changed = assets
        changed[0]["browser_download_url"] = location.replacingOccurrences(of: "+", with: "%2B")
        escaped["assets"] = changed
        XCTAssertNotNil(try SoftwareUpdateReleaseResolver.newestFeedRelease(from: feedData([escaped]),
            repository: SoftwareUpdateService.defaultRepository, currentVersion: "0.15.10", channel: .stable))
    }

    func testHTTPFailureAndOversizedFeedNeverFallBackToTheRESTAPI() async throws {
        let url = try SoftwareUpdateReleaseResolver.feedURL(repository: SoftwareUpdateService.defaultRepository).absoluteString
        for (routes, expected) in [([String: Data](), SoftwareUpdateError.httpStatus(404)),
                                   ([url: Data(repeating: 0, count: 1_024 * 1_024 + 1)], .invalidRelease("更新清单过大"))] {
            let service = updateService(routes: routes)
            do {
                _ = try await service.check()
                XCTFail("Invalid feed must not be reported as up to date")
            } catch { XCTAssertEqual(error as? SoftwareUpdateError, expected) }
            XCTAssertEqual(ReleaseUpdateURLProtocol.state.requestedURLs(), [url])
        }
    }

    func testPreparationChecksBothTheCompanionChecksumAndTheDownloadedDMGAgainstTheFeed() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        let bytes = Data([1, 2, 3])
        let feedHash = String(repeating: "a", count: 64)
        var candidate = releaseObject(version: "0.16.0")
        var assets = try XCTUnwrap(candidate["assets"] as? [[String: Any]])
        let filename = try XCTUnwrap(assets[0]["name"] as? String)
        let imageURL = try XCTUnwrap(assets[0]["browser_download_url"] as? String)
        let checksumURL = try XCTUnwrap(assets[1]["browser_download_url"] as? String)
        for checksumHash in [String(repeating: "b", count: 64), feedHash] {
            let checksum = Data("\(checksumHash)  \(filename)\n".utf8)
            assets[0]["size"] = bytes.count
            assets[1]["size"] = checksum.count
            candidate["assets"] = assets
            let release = try XCTUnwrap(SoftwareUpdateReleaseResolver.newestFeedRelease(from: feedData([candidate]),
                repository: SoftwareUpdateService.defaultRepository, currentVersion: "0.15.10", channel: .stable))
            let service = updateService(routes: [checksumURL: checksum, imageURL: bytes])
            do {
                _ = try await service.prepare(release, directories: directories) { _ in }
                XCTFail("Feed, checksum attachment and downloaded file must agree")
            } catch { XCTAssertEqual(error as? SoftwareUpdateError, .checksumMismatch) }
            XCTAssertEqual(ReleaseUpdateURLProtocol.state.requestedURLs(), checksumHash == feedHash ? [checksumURL, imageURL] : [checksumURL])
            XCTAssertNil(try PreparedSoftwareUpdateStore(directories: directories).load())
        }
    }

    func testSigningRechecksReleaseAndRejectsReplacedDiskImageEvenWithAStagedApp() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let staged = root.appending(path: "AutoMAA.app")
        try FileManager.default.createDirectory(at: staged, withIntermediateDirectories: true)
        let repo = SoftwareUpdateService.defaultRepository
        let feed = try SoftwareUpdateReleaseResolver.feedURL(repository: repo).absoluteString
        var candidate = releaseObject(version: "0.16.0")
        var assets = try XCTUnwrap(candidate["assets"] as? [[String: Any]])
        let name = try XCTUnwrap(assets[0]["name"] as? String)
        let checksum = Data("\(String(repeating: "a", count: 64))  \(name)\n".utf8)
        assets[1]["size"] = checksum.count
        candidate["assets"] = assets
        let data = try feedData([candidate])
        let release = try XCTUnwrap(SoftwareUpdateReleaseResolver.newestFeedRelease(from: data,
            repository: repo, currentVersion: "0.15.10", channel: .stable))
        let prepared = PreparedSoftwareUpdate(release: release, applicationURL: staged, workingDirectory: root)
        let image = root.appending(path: name)
        try Data(repeating: 0, count: release.diskImage.size).write(to: image)
        let checksumURL = release.checksum.downloadURL.absoluteString
        for changed in [true, false] {
            let directory = root.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let service = updateService(routes: [feed: changed ? try feedData([]) : data, checksumURL: checksum])
            do {
                _ = try await service.restageForSigning(prepared, channel: .stable, in: directory)
                XCTFail("不应使用本地清单或缓存中的应用作为签名依据")
            } catch {
                if changed {
                    guard case SoftwareUpdateError.invalidRelease = error else { throw error }
                } else {
                    XCTAssertEqual(error as? SoftwareUpdateError, .checksumMismatch)
                }
            }
            XCTAssertEqual(ReleaseUpdateURLProtocol.state.requestedURLs(), changed ? [feed] : [feed, checksumURL])
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appending(path: name).path))
        }
    }

    func testSigningRejectsMissingProtocolAndLinkedOrUnexpectedExecutables() throws {
        let app = temporaryRoot().appending(path: "AutoMAA.app")
        let manager = FileManager.default
        defer { try? manager.removeItem(at: app.deletingLastPathComponent()) }
        let macOS = app.appending(path: "Contents/MacOS")
        try manager.createDirectory(at: macOS, withIntermediateDirectories: true)
        for name in ["AutoMAA", "AutoMAARunner", "AutoMAAResourceProbe", "AutoMAAUpdater"] {
            try Data().write(to: macOS.appending(path: name))
        }
        let plist = app.appending(path: "Contents/Info.plist")
        var info: [String: Any] = ["CFBundleIdentifier": "com.rememorio.AutoMAA", "CFBundleExecutable": "AutoMAA"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: plist)
        XCTAssertNil(try LocalUpdateSigning.policy(for: app))
        XCTAssertThrowsError(try LocalUpdateSigning.validateLayout(app, info: info))
        info["AutoMAALocalSigningVersion"] = 1
        try LocalUpdateSigning.validateLayout(app, info: info)
        let extra = macOS.appending(path: "Other")
        try Data().write(to: extra)
        XCTAssertThrowsError(try LocalUpdateSigning.validateLayout(app, info: info))
        try manager.removeItem(at: extra)
        let runner = macOS.appending(path: "AutoMAARunner")
        try manager.removeItem(at: runner)
        try manager.createSymbolicLink(at: runner, withDestinationURL: macOS.appending(path: "AutoMAA"))
        XCTAssertThrowsError(try LocalUpdateSigning.validateLayout(app, info: info))
    }

    func testCachedLegacyManifestUsesConfiguredRepositoryBeforeRevalidation() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        let stored = try storeTestApplication(in: directories)
        let file = root.appending(path: "Updates/prepared-update.json")
        var manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var release = try XCTUnwrap(manifest["release"] as? [String: Any])
        XCTAssertNotNil(release.removeValue(forKey: "diskImageSHA256"))
        manifest["release"] = release
        try JSONSerialization.data(withJSONObject: manifest).write(to: file)
        let restored = try await updateService(routes: [:]).restorePreparedUpdate(directories: directories)
        XCTAssertEqual(restored?.applicationURL, stored.applicationURL)
        XCTAssertNil(restored?.release.diskImageSHA256)
        let fork = updateService(routes: [:], repository: "Other/AutoMAA")
        let rejected = try await fork.restorePreparedUpdate(directories: directories)
        XCTAssertNil(rejected)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stored.workingDirectory.path))
        do {
            _ = try await fork.prepare(stored.release, directories: directories) { _ in }
            XCTFail("A fork must not download another repository's package")
        } catch { XCTAssertEqual(error as? SoftwareUpdateError, .invalidDownloadURL) }
        XCTAssertTrue(ReleaseUpdateURLProtocol.state.requestedURLs().isEmpty)
    }

    func testStableRestorationRemovesPreviouslyPreparedPreview() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        let release = try XCTUnwrap(SoftwareUpdateReleaseResolver.newerRelease(
            from: releaseJSON(version: "0.16.0-beta.1", prerelease: true), currentVersion: "0.15.10", channel: .preview))
        let workingDirectory = root.appending(path: "Updates/candidate")
        let application = workingDirectory.appending(path: "AutoMAA.app")
        try FileManager.default.createDirectory(at: application, withIntermediateDirectories: true)
        let store = PreparedSoftwareUpdateStore(directories: directories)
        try store.save(.init(release: release, applicationURL: application, workingDirectory: workingDirectory))
        let service = updateService(routes: [:])
        let restored = try await service.restorePreparedUpdate(directories: directories, channel: .stable)
        XCTAssertNil(restored)
        XCTAssertNil(try store.load())
        XCTAssertFalse(FileManager.default.fileExists(atPath: workingDirectory.path))
        XCTAssertTrue(ReleaseUpdateURLProtocol.state.requestedURLs().isEmpty)
    }

    func testIncompleteLocalChecksKeepCandidateForSuccessfulRevalidation() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        let prepared = try storeTestApplication(in: directories)
        let store = PreparedSoftwareUpdateStore(directories: directories)
        for (tool, step) in [("lipo", "应用架构校验"), ("codesign", "代码签名校验")] {
            for cancelled in [false, true] {
                let result = CommandResult(exitCode: 0, standardOutput: "arm64", standardError: "", timedOut: !cancelled, cancelled: cancelled)
                let service = updateService(routes: [:], validationCommands: .init(tool: tool, result: result))
                do {
                    _ = try await service.restorePreparedUpdate(directories: directories)
                    XCTFail("An interrupted check must not return an installable application")
                } catch is CancellationError {
                    XCTAssertTrue(cancelled)
                } catch {
                    XCTAssertFalse(cancelled)
                    XCTAssertEqual(error as? SoftwareUpdateError, .localValidationTimedOut(step))
                }
                XCTAssertEqual(try store.load(), prepared)
            }
        }
        let restored = try await updateService(routes: [:]).restorePreparedUpdate(directories: directories)
        XCTAssertEqual(restored, prepared)
        XCTAssertTrue(ReleaseUpdateURLProtocol.state.requestedURLs().isEmpty)
    }

    func testOverallLocalValidationDeadlineKeepsCachedCandidate() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        let prepared = try storeTestApplication(in: directories)
        XCTAssertGreaterThan(UpdatePolicy.cachedApplicationValidationTimeout,
            UpdatePolicy.applicationArchitectureTimeout + UpdatePolicy.applicationSignatureTimeout)
        let service = updateService(routes: [:], cachedValidationTimeout: 0)
        do {
            _ = try await service.restorePreparedUpdate(directories: directories)
            XCTFail("An exhausted local deadline must fail validation")
        } catch {
            XCTAssertEqual(error as? SoftwareUpdateError, .localValidationTimedOut("本地更新校验"))
            XCTAssertFalse(error.localizedDescription.contains("网络"))
        }
        XCTAssertEqual(try PreparedSoftwareUpdateStore(directories: directories).load(), prepared)
    }

    func testCompletedValidationRejectsWrongArchitectureOrBadSignatureAndClearsCache() async throws {
        let root = temporaryRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        for (tool, exitCode, output) in [("lipo", Int32(0), "x86_64"), ("codesign", Int32(1), "invalid signature")] {
            let prepared = try storeTestApplication(in: directories)
            let result = CommandResult(exitCode: exitCode, standardOutput: output, standardError: "", timedOut: false)
            let service = updateService(routes: [:], validationCommands: .init(tool: tool, result: result))
            let restored = try await service.restorePreparedUpdate(directories: directories)
            XCTAssertNil(restored)
            XCTAssertNil(try PreparedSoftwareUpdateStore(directories: directories).load())
            XCTAssertFalse(FileManager.default.fileExists(atPath: prepared.workingDirectory.path))
        }
    }

    private func storeTestApplication(in directories: AppDirectories) throws -> PreparedSoftwareUpdate {
        let release = try XCTUnwrap(SoftwareUpdateReleaseResolver.newerRelease(
            from: releaseJSON(version: "0.16.0"), currentVersion: "0.15.10"))
        let workingDirectory = directories.root.appending(path: "Updates/candidate", directoryHint: .isDirectory)
        let application = workingDirectory.appending(path: "AutoMAA.app", directoryHint: .isDirectory)
        let executable = application.appending(path: "Contents/MacOS/TestApp")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let info = ["CFBundleIdentifier": "com.rememorio.AutoMAA", "CFBundleExecutable": "TestApp",
                    "CFBundleShortVersionString": release.version.description]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: application.appending(path: "Contents/Info.plist"))
        let prepared = PreparedSoftwareUpdate(release: release, applicationURL: application, workingDirectory: workingDirectory)
        try PreparedSoftwareUpdateStore(directories: directories).save(prepared)
        return prepared
    }

    private func feedData(_ releases: [[String: Any]], repository: String = SoftwareUpdateService.defaultRepository,
                          schemaVersion: Int = 1) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["schemaVersion": schemaVersion, "repository": repository, "releases": releases])
    }

    private func releaseJSON(version: String, host: String = "github.com", prerelease: Bool = false) -> Data {
        try! JSONSerialization.data(withJSONObject: releaseObject(version: version, host: host, prerelease: prerelease))
    }

    private func releaseObject(version: String, host: String = "github.com", prerelease: Bool = false,
                               draft: Bool = false, hasAssets: Bool = true, repository: String = SoftwareUpdateService.defaultRepository) -> [String: Any] {
        let fileName = "AutoMAA-\(version)-macOS-arm64.dmg"
        return ["tag_name": "v\(version)", "html_url": "https://github.com/\(repository)/releases/tag/v\(version)",
                "body": "更新说明", "draft": draft, "prerelease": prerelease,
                "assets": hasAssets ? [
                    ["name": fileName, "size": 4096, "digest": "sha256:" + String(repeating: "a", count: 64), "browser_download_url": "https://\(host)/\(repository)/releases/download/v\(version)/\(fileName)"],
                    ["name": "\(fileName).sha256", "size": 96, "browser_download_url": "https://github.com/\(repository)/releases/download/v\(version)/\(fileName).sha256"],
                ] : []]
    }

    private func updateService(routes: [String: Data], repository: String = SoftwareUpdateService.defaultRepository,
                               validationCommands: LocalValidationCommands = .init(),
                               cachedValidationTimeout: TimeInterval = UpdatePolicy.cachedApplicationValidationTimeout) -> SoftwareUpdateService {
        ReleaseUpdateURLProtocol.state.install(routes)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ReleaseUpdateURLProtocol.self]
        return SoftwareUpdateService(currentVersion: "0.15.10", session: URLSession(configuration: configuration), repository: repository,
            applicationValidator: .init(commandRunner: validationCommands), cachedValidationTimeout: cachedValidationTimeout)
    }

    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "automaa-update-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    }
}

private struct LocalValidationCommands: CommandRunning {
    var tool: String?
    var result: CommandResult?

    func run(executable: String, arguments: [String], environment: [String: String], timeout: TimeInterval,
             observeCancellation: Bool, startupScreenshotPolicy: StartupScreenshotPolicy?,
             startupUpdateWait: StartupUpdateWait?) async throws -> CommandResult {
        let name = URL(filePath: executable).lastPathComponent
        XCTAssertTrue(["lipo", "codesign"].contains(name))
        XCTAssertEqual(timeout, name == "lipo" ? UpdatePolicy.applicationArchitectureTimeout : UpdatePolicy.applicationSignatureTimeout)
        XCTAssertTrue(observeCancellation)
        if name == tool, let result { return result }
        return .init(exitCode: 0, standardOutput: name == "lipo" ? "arm64" : "", standardError: "", timedOut: false)
    }
}

private actor InterruptedMountCommands: CommandRunning {
    let mounted: URL
    let cancelled: Bool
    private(set) var detachCalls: [[String]] = []

    init(mounted: URL, cancelled: Bool) {
        self.mounted = mounted
        self.cancelled = cancelled
    }

    func run(executable: String, arguments: [String], environment: [String: String], timeout: TimeInterval,
             observeCancellation: Bool, startupScreenshotPolicy: StartupScreenshotPolicy?,
             startupUpdateWait: StartupUpdateWait?) async throws -> CommandResult {
        XCTAssertEqual(executable, "/usr/bin/hdiutil")
        if arguments.first == "attach" {
            try FileManager.default.createDirectory(at: mounted, withIntermediateDirectories: true)
            if cancelled { throw CancellationError() }
            return .init(exitCode: 0, standardOutput: "", standardError: "", timedOut: true)
        }
        XCTAssertFalse(observeCancellation)
        detachCalls.append(arguments)
        return .init(exitCode: 0, standardOutput: "", standardError: "", timedOut: !arguments.contains("-force"))
    }
}

private final class ReleaseUpdateProtocolState: @unchecked Sendable {
    private let lock = NSLock()
    private var routes: [String: Data] = [:]
    private var requests: [String] = []
    private var timeout: TimeInterval?
    var lastRequestTimeout: TimeInterval? { lock.withLock { timeout } }

    func install(_ values: [String: Data]) { lock.withLock { routes = values; requests = []; timeout = nil } }
    func response(_ request: URLRequest) -> Data? {
        lock.withLock {
            guard let url = request.url else { return nil }
            let key = url.absoluteString
            requests.append(key)
            timeout = request.timeoutInterval
            return routes[key]
        }
    }
    func requestedURLs() -> [String] { lock.withLock { requests } }
}

private final class ReleaseUpdateURLProtocol: URLProtocol, @unchecked Sendable {
    static let state = ReleaseUpdateProtocolState()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        let routed = Self.state.response(request)
        let data = routed ?? Data()
        let response = HTTPURLResponse(url: url, statusCode: routed == nil ? 404 : 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Length": "\(data.count)"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
