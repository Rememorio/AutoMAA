import Foundation

package struct PlayCoverCandidate: Identifiable, Sendable {
    package var id: String { bundleIdentifier }
    package let kind: ClientKind
    package let application: URL
    package let bundleIdentifier: String
    package let maaTools: Bool?
    package let port: UInt16?
    package let alreadyAdded: Bool
}

package struct PlayCoverAutofill {
    private var suggestedName: String?
    private var suggestedAddress: String?
    private let initialAddress: String?

    package init(newClient: ClientConfiguration?) {
        suggestedName = newClient?.name
        suggestedAddress = newClient?.address
        initialAddress = newClient?.address
    }

    package mutating func select(_ candidate: PlayCoverCandidate, for client: inout ClientConfiguration) {
        guard !candidate.alreadyAdded else { return }
        if client.name.isEmpty || client.name == suggestedName {
            client.name = candidate.kind.title
            suggestedName = client.name
        }
        if client.address.isEmpty || client.address == suggestedAddress {
            client.address = candidate.port.map { "127.0.0.1:\($0)" } ?? initialAddress ?? ""
            suggestedAddress = client.address
        }
        client.appPath = candidate.application.path
        client.kind = candidate.kind
        client.bundleIdentifier = candidate.bundleIdentifier
    }
}

package struct PlayCoverClients: Sendable {
    private let container: URL
    private let identifiers: [ClientKind: String]
    private let probe: PortProbe?
    private let isolatedRoot: URL?

    package init(isolatedRoot: URL? = nil) {
        let container = isolatedRoot?.appending(path: "PlayCover") ?? FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Containers/io.playcover.PlayCover")
        self.init(container: container, identifiers: Dictionary(uniqueKeysWithValues: ClientKind.allCases.compactMap {
            $0.defaultBundleIdentifier.isEmpty ? nil : ($0, $0.defaultBundleIdentifier)
        }), probe: isolatedRoot == nil ? PortProbe() : nil, isolatedRoot: isolatedRoot)
    }

    init(container: URL, identifiers: [ClientKind: String], probe: PortProbe?, isolatedRoot: URL?) {
        self.container = container
        self.identifiers = identifiers
        self.probe = probe
        self.isolatedRoot = isolatedRoot
    }

    private struct Settings: Decodable {
        let bundleIdentifier: String?
        let maaTools: Bool?
        let maaToolsPort: Int?

        var port: UInt16? {
            guard let maaToolsPort, maaToolsPort > 0 else { return nil }
            return UInt16(exactly: maaToolsPort)
        }
    }

    private struct AppInfo: Decodable {
        let CFBundleIdentifier: String
    }

    private func allowed(_ url: URL) -> Bool {
        guard let isolatedRoot else { return true }
        return url.resolvingSymlinksInPath().path.hasPrefix(isolatedRoot.resolvingSymlinksInPath().path + "/")
    }

    private func read<T: Decodable>(_ type: T.Type, at url: URL) -> T? {
        let resolved = url.resolvingSymlinksInPath()
        guard allowed(resolved),
              let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, size <= 4 * 1024 * 1024,
              let data = try? Data(contentsOf: resolved) else { return nil }
        return try? PropertyListDecoder().decode(type, from: data)
    }

    private func identifier(at application: URL) -> String? {
        for path in ["Info.plist", "Contents/Info.plist", "WrappedBundle/Info.plist"] {
            if let info = read(AppInfo.self, at: application.appending(path: path)) { return info.CFBundleIdentifier }
        }
        let wrapper = application.appending(path: "Wrapper")
        guard allowed(wrapper),
              wrapper.resolvingSymlinksInPath().deletingLastPathComponent().path == application.resolvingSymlinksInPath().path
        else { return nil }
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: wrapper, includingPropertiesForKeys: nil, options: .skipsHiddenFiles
        ) else { return nil }
        let apps = contents.filter { $0.pathExtension == "app" }
        guard apps.count == 1, let inner = apps.first else { return nil }
        return read(AppInfo.self, at: inner.appending(path: "Info.plist"))?.CFBundleIdentifier
    }

    private func settings(for identifier: String) -> Settings? {
        // Only the known iOS identifiers may name a file in the PlayCover container.
        guard identifiers.values.contains(identifier),
              let settings = read(Settings.self, at: container.appending(path: "App Settings/\(identifier).plist")),
              settings.bundleIdentifier == nil || settings.bundleIdentifier == identifier else { return nil }
        return settings
    }

    private func installedApplication(_ identifier: String) -> URL {
        container.appending(path: "Applications/\(identifier).app")
    }

    @concurrent
    package func discover(otherClients: [ClientConfiguration]) async -> [PlayCoverCandidate] {
        ClientKind.allCases.compactMap { kind in
            guard let id = identifiers[kind] else { return nil }
            let application = installedApplication(id)
            guard identifier(at: application) == id else { return nil }
            let settings = settings(for: id)
            return PlayCoverCandidate(kind: kind, application: application, bundleIdentifier: id,
                                      maaTools: settings?.maaTools, port: settings?.port,
                                      alreadyAdded: duplicate(application, identifier: id, in: otherClients))
        }
    }

    private func duplicate(_ application: URL, identifier: String, in clients: [ClientConfiguration]) -> Bool {
        clients.contains { client in
            if client.bundleIdentifier == identifier { return true }
            guard client.appPath.hasPrefix("/") else { return false }
            let other = URL(filePath: client.appPath)
            return allowed(other) && other.resolvingSymlinksInPath().path == application.resolvingSymlinksInPath().path
        }
    }

    @concurrent
    package func check(_ client: ClientConfiguration, otherClients: [ClientConfiguration]) async -> [String] {
        guard client.appPath.hasPrefix("/"), client.appPath.hasSuffix(".app") else { return ["请选择游戏应用。"] }
        let application = URL(filePath: client.appPath)
        guard allowed(application), FileManager.default.fileExists(atPath: application.path) else {
            return ["找不到游戏应用，请重新选择。"]
        }
        guard let id = identifier(at: application), !id.isEmpty else {
            return ["无法确认应用的 Bundle ID，请检查所选应用。"]
        }
        var issues: [String] = []
        if id != client.bundleIdentifier {
            issues.append("Bundle ID 与应用不一致，请重新选择应用。")
        }
        if duplicate(application, identifier: id, in: otherClients) {
            issues.append("已添加过此应用，请检查其他客户端。")
        }
        if let kind = identifiers.first(where: { $0.value == id })?.key, kind != client.kind {
            issues.append("所选应用对应\(kind.title)，请核对服务器。")
        }
        guard let address = try? PortAddress(client.address), PortProbe.isLocalHost(address.host) else {
            return issues + ["请在连接详情中填写有效的本机地址和端口。"]
        }

        let isInstalled = identifiers.values.contains(id)
            && application.resolvingSymlinksInPath().path == installedApplication(id).resolvingSymlinksInPath().path
        let settings = isInstalled ? settings(for: id) : nil
        if settings?.maaTools == false {
            issues.append("请在 PlayCover 中右键游戏，打开设置并开启 MaaTools。")
        }
        if let port = settings?.port, String(port) != address.port {
            issues.append("PlayCover 端口为 \(port)，当前为 \(address.port)。请在连接详情中核对。")
        }
        if settings?.maaTools == nil || settings?.port == nil {
            issues.append("无法确认 PlayCover 的完整设置，请手动核对 MaaTools 开关和端口。")
        }
        if let probe {
            do {
                if try await !probe.listeningProcesses(address).isEmpty {
                    issues.append("端口 \(address.port) 已被占用，请退出占用该端口的程序后重新检查。")
                }
            } catch {
                issues.append("无法确认端口 \(address.port) 是否被占用，请稍后再试。")
            }
        }
        return issues
    }
}
