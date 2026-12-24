import AppKit
import AutoMAAKit
import CoreImage.CIFilterBuiltins
import SwiftUI
import UniformTypeIdentifiers

struct RemoteAccessRow: View {
    @ObservedObject var access: RemoteAccessModel
    @State private var editing = false

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("远程访问").font(.headline)
                Text(access.endpoint == nil ? "在手机或平板上查看运行状态，按需允许控制。" :
                     "已开启 · 已配对 \(access.devices.count) 台设备")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            ActionTextButton(title: "管理…", symbol: "iphone.and.arrow.forward", tint: .maaAccent,
                             help: "管理远程访问和已配对设备") { editing = true }
        }
        .onAppear { access.refresh() }
        .sheet(isPresented: $editing) {
            RemoteAccessView(access: access)
                .focusedSceneValue(\.operationCommandScope, .unavailable)
        }
    }
}

private struct RemoteAccessView: View {
    @ObservedObject var access: RemoteAccessModel
    @Environment(\.dismiss) private var dismiss
    @State private var mode = Mode.local
    @State private var port = "18765"
    @State private var address = ""
    @State private var certificate: URL?
    @State private var passphrase = ""
    @State private var importing = false
    @State private var canControl = false
    @State private var confirmDisable = false
    @State private var removing: RemoteDevice?

    private enum Mode: String, CaseIterable {
        case local = "本机试用", proxy = "反向代理", direct = "直接 HTTPS"

        var detail: String {
            switch self {
            case .local: "仅在这台 Mac 的浏览器中试用。关闭标签页后需重新配对。"
            case .proxy: "代理须将专用 HTTPS 地址转发到本机 127.0.0.1 的监听端口，并保留 Host。"
            case .direct: "在所有网络接口监听。请使用手机信任且匹配访问地址的证书，限制网络访问范围。"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("远程访问").font(.headline)
                Spacer()
                ActionTextButton(title: "配置指南", symbol: "arrow.up.right.square") {
                    NSWorkspace.shared.open(URL(string: "https://rememorio.github.io/AutoMAA/guide/remote-access")!)
                }
            }
            .padding(.horizontal, 22).padding(.vertical, 14)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let endpoint = access.endpoint {
                        service(endpoint)
                    } else {
                        setup
                    }
                }
                .disabled(access.busy)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(22)
            }
            if let message = access.error {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22).padding(.bottom, 12)
            }
            Divider()
            HStack(spacing: 12) {
                if access.endpoint != nil {
                    ActionTextButton(title: "关闭远程访问…", symbol: "power", tint: .red) { confirmDisable = true }
                }
                Spacer()
                if access.busy { ProgressView().controlSize(.small) }
                Button { dismiss() } label: { Text(access.endpoint == nil ? "取消" : "完成").frame(minWidth: 54) }
                    .keyboardShortcut(.cancelAction)
                if access.endpoint == nil {
                    Button("开启访问") { enable() }
                        .buttonStyle(.borderedProminent).tint(.maaAction)
                        .disabled((mode != .local && address.isEmpty) || (mode == .direct && certificate == nil))
                }
            }
            .padding(.horizontal, 22).padding(.vertical, 15)
            .disabled(access.busy)
        }
        .frame(width: 520, height: 480)
        .tint(.maaAccent)
        .interactiveDismissDisabled(access.busy)
        .onDisappear { access.cancelInvitation() }
        .task {
            while !Task.isCancelled {
                if !access.busy { access.refresh() }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
        .confirmationDialog("关闭远程访问？", isPresented: $confirmDisable, titleVisibility: .visible) {
            Button("关闭并撤销全部授权", role: .destructive) {
                canControl = false
                Task { await access.disable() }
            }
        } message: { Text("所有设备需要重新配对。正在执行的任务会继续运行。") }
        .confirmationDialog("撤销设备授权？", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { device in
            Button("撤销授权", role: .destructive) { access.revoke(device) }
        } message: { Text("「\($0.name)」需要重新配对才能访问。") }
    }

    @ViewBuilder
    private var setup: some View {
        Picker("连接方式", selection: $mode) {
            ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden()
        .onChange(of: mode) { access.error = nil; passphrase = ""; certificate = nil }
        Text(mode.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
            if mode != .local {
                GridRow {
                    Text("访问地址")
                    TextField(mode == .proxy ? "https://maa.example.com" : "https://maa.example.com:\(port)", text: $address)
                        .accessibilityLabel("访问地址")
                }
            }
            GridRow {
                Text("监听端口")
                TextField("18765", text: $port).frame(width: 90).accessibilityLabel("监听端口")
            }
            if mode == .direct {
                if #available(macOS 15, *) {
                    GridRow {
                        Text("证书及私钥")
                        HStack {
                            Button("选择文件…") { importing = true }
                            Text(certificate?.lastPathComponent ?? "PKCS#12 (.p12)").lineLimit(1).truncationMode(.middle)
                        }
                    }
                    GridRow {
                        Text("导入密码")
                        SecureField("证书密码", text: $passphrase).accessibilityLabel("证书导入密码")
                    }
                } else {
                    Text("直接 HTTPS 需要 macOS 15 或更高版本。").gridCellColumns(2)
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.pkcs12]) { result in
            do { certificate = try result.get() }
            catch { access.error = "无法打开证书文件。" }
        }
        Divider()
        Text("开启后，后台服务随登录启动，退出 AutoMAA 后仍可访问。设备须先配对，默认仅可查看。")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func service(_ endpoint: RemoteEndpoint) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label(access.running ? "服务已就绪" : "服务未就绪", systemImage: access.running ? "checkmark.circle" : "clock")
                    .font(.headline)
                Spacer()
                ClipboardCopyButton(subject: "访问地址") { endpoint.origin }
                ActionTextButton(title: "打开", symbol: "arrow.up.right.square") {
                    if let url = URL(string: endpoint.origin) { NSWorkspace.shared.open(url) }
                }.disabled(!access.running)
            }
            Text(endpoint.origin).textSelection(.enabled).foregroundStyle(.secondary)
            if !access.running {
                Text("启动可能需要几秒。如果持续未就绪，请检查端口、证书和系统的后台项目设置。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        Divider()
        if let invitation = access.invitation {
            HStack(spacing: 20) {
                if !endpoint.localOnly, let qr = qrCode(endpoint.origin + "/#pair=" + invitation.code) {
                    Image(nsImage: qr).interpolation(.none).resizable().frame(width: 134, height: 134)
                        .padding(12).background(.white).accessibilityLabel("一次性配对二维码")
                }
                VStack(alignment: .leading, spacing: 7) {
                    Text(invitation.canControl ? "允许查看和控制" : "仅可查看").font(.headline)
                    Text(endpoint.localOnly ? "打开上方地址，在浏览器输入配对码。" : "用手机扫码，或打开地址输入配对码。")
                        .font(.callout).foregroundStyle(.secondary)
                    Text(invitation.code).font(.title2.monospacedDigit()).textSelection(.enabled).privacySensitive()
                    HStack {
                        Text(invitation.expiresAt, style: .timer).monospacedDigit().frame(width: 45)
                        ActionTextButton(title: "取消配对", symbol: "xmark.circle") { access.cancelInvitation() }
                    }
                }
            }
        } else {
            HStack {
                Toggle("允许控制", isOn: $canControl).toggleStyle(.checkbox)
                Spacer()
                Button("配对设备") {
                    access.invite(canControl: canControl)
                    canControl = false
                }.disabled(!access.running)
            }
            Text(canControl ? "设备可以立即运行、继续上次和安全停止。只向可信设备授权。" : "设备可查看方案、进度、理智与最近记录。")
                .font(.caption).foregroundStyle(.secondary)
        }
        Divider()
        Text("已配对设备").font(.headline)
        if access.devices.isEmpty { Text("暂无设备").foregroundStyle(.secondary) }
        ForEach(access.devices) { device in
            HStack {
                Text(device.name).lineLimit(1)
                Spacer()
                Text(device.canControl ? "可控制" : "只读")
                Text("\(device.expiresAt, format: .dateTime.month().day().hour().minute()) 到期")
                    .font(.caption).fixedSize()
                ActionTextButton(title: "撤销…", symbol: "minus.circle", tint: .red) { removing = device }
            }.foregroundStyle(.secondary)
        }
    }

    private func enable() {
        do {
            guard let port = UInt16(port), port >= 1024 else {
                access.error = "请输入 1024 到 65535 之间的监听端口。"
                return
            }
            let origin = mode == .local ? "http://127.0.0.1:\(port)" : address
            let endpoint = try RemoteEndpoint(origin: origin, port: port, certificateID: mode == .direct ? UUID() : nil)
            guard mode == .local || !endpoint.localOnly else { throw RemoteAccessError.address }
            var identity: RemoteCertificate?
            if mode == .direct {
                guard let certificate, let data = try? Data(contentsOf: certificate, options: .mappedIfSafe),
                      data.count <= 128 * 1024 else {
                    access.error = "请选择可读取的 PKCS#12 文件，大小不超过 128 KB。"
                    return
                }
                identity = RemoteCertificate(pkcs12: data, passphrase: passphrase)
                passphrase = ""
            }
            Task { await access.enable(endpoint, certificate: identity) }
        } catch { access.error = error.localizedDescription }
    }

    private func qrCode(_ value: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(value.utf8)
        guard let output = filter.outputImage else { return nil }
        let rep = NSCIImageRep(ciImage: output)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}
