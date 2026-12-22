import AppKit
import AutoMAAKit
import SwiftUI

struct ClientEditorView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var client: ClientConfiguration
    @State private var autofill: PlayCoverAutofill
    @State private var discovering = false
    @State private var checking = false
    @State private var issues: [String]?

    private let playCover = PlayCoverClients(isolatedRoot: AutoMAAApp.developmentDataDirectory())
    private var otherClients: [ClientConfiguration] { model.configuration.clients.filter { $0.id != client.id } }

    init(client: Binding<ClientConfiguration>, isNew: Bool) {
        _client = client
        _autofill = State(initialValue: PlayCoverAutofill(newClient: isNew ? client.wrappedValue : nil))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            EditorFieldRow(title: "名称") {
                TextField("客户端名称", text: $client.name).accessibilityLabel("客户端名称")
                    .frame(maxWidth: FormWidth.shortText)
            }
            EditorFieldRow(title: "服务器") {
                Picker("服务器", selection: kindBinding) {
                    ForEach(ClientKind.allCases) { kind in Text(kind.title).tag(kind) }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize(horizontal: true, vertical: false)
            }
            EditorFieldRow(title: "游戏应用") {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("选择 .app", text: $client.appPath)
                        .accessibilityLabel("应用路径")
                        .help(client.appPath.isEmpty ? "选择要运行的游戏应用" : client.appPath)
                    applicationActions
                    if let issues { checkResult(issues) }
                }
            }
            EditorFieldRow(title: "") {
                Toggle("启用客户端", isOn: $client.enabled)
            }
            Divider()
            DisclosureGroup("连接详情") {
                VStack(alignment: .leading, spacing: 12) {
                    EditorFieldRow(title: "MaaTools") {
                        TextField("连接地址", text: $client.address).accessibilityLabel("MaaTools 地址")
                            .frame(maxWidth: FormWidth.shortText)
                    }
                    EditorFieldRow(title: "截图方式") {
                        VStack(alignment: .leading, spacing: 4) {
                            Toggle("使用系统屏幕捕捉", isOn: $client.usesSystemScreenCapture)
                            Text(client.usesSystemScreenCapture
                                ? "需要支持命令行捕捉的 MaaCore。请在“设置 → MAA 环境”检查录屏权限，运行时保持游戏窗口可见。"
                                : "默认由 MaaTools 截图。macOS 27.3 上若无法识别画面，可尝试系统屏幕捕捉。")
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    EditorFieldRow(title: "Bundle ID") {
                        TextField("选择应用后自动读取", text: $client.bundleIdentifier).accessibilityLabel("Bundle ID")
                    }
                    EditorFieldRow(title: "MAA Profile") {
                        TextField("独立 Profile 名称", text: $client.profileName).accessibilityLabel("MAA Profile")
                            .frame(maxWidth: FormWidth.shortText)
                    }
                }.textFieldStyle(.roundedBorder).padding(.top, 4)
            }
            if !client.kind.supportsAccountSwitching {
                Text("该服务器仅支持游戏当前已登录的单个账号。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .textFieldStyle(.roundedBorder)
        .toggleStyle(.checkbox)
        .onChange(of: client) { checking = false; issues = nil }
        .task(id: checking) {
            guard checking else { return }
            let result = await playCover.check(client, otherClients: otherClients)
            guard !Task.isCancelled else { return }
            issues = result
            checking = false
        }
    }

    private var applicationActions: some View {
        HStack(spacing: 16) {
            ActionTextButton(title: "自动发现…", symbol: "magnifyingglass", help: "查找 PlayCover 中的明日方舟客户端") {
                discovering = true
            }
            .popover(isPresented: $discovering) {
                PlayCoverPicker(playCover: playCover, otherClients: otherClients) { candidate in
                    autofill.select(candidate, for: &client)
                    discovering = false
                }
            }
            ActionTextButton(title: "选择应用…", symbol: "folder", help: "手动选择游戏应用…") {
                if let url = GameApplicationPicker.select(currentPath: client.appPath) { client.chooseApplication(url) }
            }
            ActionTextButton(title: checking ? "检查中…" : issues == nil ? "检查配置" : "重新检查",
                             symbol: "checkmark.circle", help: "核对应用、MaaTools 设置和端口占用，不启动游戏",
                             reservedTitles: ["检查配置"]) {
                issues = nil
                checking = true
            }.disabled(checking)
        }
    }

    private func checkResult(_ issues: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if issues.isEmpty {
                Label("客户端配置检查通过", systemImage: "checkmark.circle").foregroundStyle(.secondary)
            } else {
                ForEach(issues, id: \.self) { message in
                    Label {
                        Text(message).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.circle").foregroundStyle(.orange)
                    }
                }
            }
        }
        .font(.callout)
    }

    private var kindBinding: Binding<ClientKind> {
        Binding(get: { client.kind }, set: { kind in
            let previous = client.kind.defaultBundleIdentifier
            if client.appPath.isEmpty && (client.bundleIdentifier.isEmpty || client.bundleIdentifier == previous) {
                client.bundleIdentifier = kind.defaultBundleIdentifier
            }
            client.kind = kind
        })
    }
}

private struct PlayCoverPicker: View {
    let playCover: PlayCoverClients
    let otherClients: [ClientConfiguration]
    let select: (PlayCoverCandidate) -> Void
    @State private var candidates: [PlayCoverCandidate]?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("PlayCover 客户端").font(.headline)
            if let candidates {
                if candidates.isEmpty {
                    Text("未找到可识别的客户端，请使用“选择应用…”手动添加。")
                } else {
                    ForEach(candidates) { candidate in
                        Divider()
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(candidate.kind.title)
                                Text(detail(candidate)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if candidate.alreadyAdded {
                                Text("已添加").foregroundStyle(.secondary)
                            } else {
                                Button("选择") { select(candidate) }
                                    .accessibilityLabel("选择\(candidate.kind.title)")
                            }
                        }.help(candidate.application.path)
                    }
                    Text("选择后会在草稿中填入游戏应用、服务器和 Bundle ID，保留自定义名称和连接地址。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                ProgressView("正在查找…").controlSize(.small)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 300, alignment: .leading)
        .padding(16)
        .task { candidates = await playCover.discover(otherClients: otherClients) }
    }

    private func detail(_ candidate: PlayCoverCandidate) -> String {
        if candidate.maaTools == false { return "MaaTools 未开启" }
        if candidate.maaTools == true, let port = candidate.port { return "MaaTools 端口 \(port)" }
        return "无法确认 MaaTools 设置"
    }
}

@MainActor
enum GameApplicationPicker {
    static func select(currentPath: String) -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if !currentPath.isEmpty { panel.directoryURL = URL(filePath: currentPath).deletingLastPathComponent() }
        return panel.runModal() == .OK ? panel.url : nil
    }
}

extension ClientConfiguration {
    mutating func chooseApplication(_ url: URL) {
        appPath = url.path
        if let identifier = Bundle(url: url)?.bundleIdentifier { bundleIdentifier = identifier }
    }
}
