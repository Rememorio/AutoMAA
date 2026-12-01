import AppKit
import AutoMAAKit
import SwiftUI

struct ClientWorkspaceDetail: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var application = ClientApplicationAppearance()
    let client: ClientConfiguration
    let account: AccountConfiguration?
    let plans: [AutomationPlan]
    let openEditor: (EntityEditorRequest) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header.padding(.bottom, 12)
                if let account { accountDetails(account) }
                else { clientDetails }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .disclosureGroupStyle(FullWidthDisclosureStyle())
        .task(id: client.appPath) { refreshApplication() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refreshApplication() }
        }
    }

    private func refreshApplication() {
        if account == nil { application = ClientApplicationAppearance.read(at: client.appPath) }
    }

    private var header: some View {
        HStack(spacing: 10) {
            if account == nil, let icon = application.icon {
                Image(nsImage: icon).resizable().interpolation(.high).scaledToFit()
                    .frame(width: 32, height: 32)
                    .clipShape(.rect(cornerRadius: 7, style: .continuous))
                    .accessibilityHidden(true)
            } else {
                Image(systemName: account == nil ? "desktopcomputer" : "person")
                    .font(.system(size: 26, weight: .regular))
                    .foregroundStyle(.secondary).frame(width: 32, height: 32)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(account?.displayName ?? client.displayName)
                    .font(.title3.weight(.semibold)).lineLimit(2)
                    .help(account?.displayName ?? client.displayName)
                    .accessibilityAddTraits(.isHeader)
                if !headerCaption.isEmpty {
                    Text(headerCaption).font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var headerCaption: String {
        var parts: [String] = []
        if account != nil { parts.append(client.displayName) }
        if client.displayName != client.kind.title { parts.append(client.kind.title) }
        if !client.enabled { parts.append("客户端已停用") }
        if account?.enabled == false { parts.append("账号已停用") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var clientDetails: some View {
        let enabledAccounts = client.accounts.filter(\.enabled)
        ClientDetailRow(title: "游戏应用") {
            if client.appPath.isEmpty {
                chooseApplicationButton("选择游戏应用…")
            } else if application.isMissing {
                VStack(alignment: .leading, spacing: 3) {
                    Text("找不到 \(URL(filePath: client.appPath).lastPathComponent)").foregroundStyle(.orange)
                    chooseApplicationButton("重新选择游戏应用…")
                }
            } else {
                Text(URL(filePath: client.appPath).lastPathComponent)
                    .textSelection(.enabled).help(client.appPath)
            }
        }
        Divider()
        ClientDetailRow(title: "登录方式") {
            if client.kind.supportsAccountSwitching && enabledAccounts.count > 1 {
                Text("多账号按匹配片段切换")
            } else if let account = enabledAccounts.first, client.kind.maaAccountSelector(from: account.accountSelector) != nil {
                Text("按匹配片段切换账号")
            } else if client.kind.supportsAccountSwitching && enabledAccounts.isEmpty {
                Text("支持按匹配片段切换账号")
            } else {
                Text("使用游戏当前登录账号")
            }
        }
        Divider()
        ClientDetailRow(title: "账号") {
            if client.accounts.isEmpty {
                ActionTextButton(title: "添加账号…", symbol: "person.badge.plus") { openEditor(.newAccount(client.id)) }
                    .disabled(model.isWorkflowRunning)
            } else {
                let disabledCount = client.accounts.count - enabledAccounts.count
                Text("\(enabledAccounts.count) 个已启用" + (disabledCount > 0 ? " · \(disabledCount) 个已停用" : ""))
                    .monospacedDigit()
            }
        }
        if !client.kind.supportsAccountSwitching, enabledAccounts.count > 1 {
            Label("此服务器只支持一个已启用账号", systemImage: "exclamationmark.circle")
                .font(.callout).foregroundStyle(.orange).padding(.bottom, 8)
        }
        Divider()
        DisclosureGroup("MaaTools 连接") {
            VStack(spacing: 0) {
                if !client.appPath.isEmpty { connectionValue("应用路径", client.appPath) }
                connectionValue("连接地址", client.address)
                connectionValue("MAA Profile", client.profileName)
                connectionValue("Bundle ID", client.bundleIdentifier.isEmpty ? "尚未设置" : client.bundleIdentifier)
            }
        }
        .padding(.vertical, 4)
    }

    private func accountDetails(_ account: AccountConfiguration) -> some View {
        let memberships = plans.compactMap { AccountPlanMembership(plan: $0, clientEnabled: client.enabled, account: account) }
        return Group {
            ClientDetailRow(title: "登录方式") {
                if client.kind.maaAccountSelector(from: account.accountSelector) != nil {
                    Text("按匹配片段切换账号")
                } else if client.kind.supportsAccountSwitching, account.enabled, client.accounts.count(where: \.enabled) > 1 {
                    ActionTextButton(title: "设置账号匹配片段…", symbol: "pencil",
                                     help: "多账号运行需要唯一的匹配片段") { openEditor(.account(client.id, account.id)) }
                        .disabled(model.isWorkflowRunning)
                } else {
                    Text("使用游戏当前登录账号")
                }
            }
            Divider()
            SectionHeading(title: "参与的方案").padding(.top, 16).padding(.bottom, 6)
            if plans.isEmpty {
                Text("尚未创建方案").font(.callout).foregroundStyle(.secondary)
            } else if memberships.isEmpty {
                ActionTextButton(title: "选择方案…", symbol: "checklist") { openEditor(.account(client.id, account.id)) }
                    .disabled(model.isWorkflowRunning)
            } else {
                ForEach(memberships) { membership in
                    Button { model.selection = .plan(membership.id) } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(membership.title)
                                Text(membership.detail).font(.caption).foregroundStyle(.secondary)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right").font(.caption2)
                                .foregroundStyle(.secondary).accessibilityHidden(true)
                        }
                        .padding(.vertical, 9).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help("查看方案「\(membership.title)」")
                    if membership.id != memberships.last?.id { Divider() }
                }
            }
        }
    }

    private func chooseApplicationButton(_ title: String) -> some View {
        ActionTextButton(title: title, symbol: "folder") {
            guard !model.isWorkflowRunning, let url = GameApplicationPicker.select(currentPath: client.appPath) else { return }
            openEditor(.client(client.id, application: url))
        }
        .disabled(model.isWorkflowRunning)
    }

    private func connectionValue(_ title: String, _ value: String) -> some View {
        ClientDetailRow(title: title) { Text(value).textSelection(.enabled) }
            .font(.callout)
    }

}

struct AccountPlanMembership: Identifiable {
    let id: UUID
    let title: String
    let detail: String

    init?(plan: AutomationPlan, clientEnabled: Bool, account: AccountConfiguration) {
        guard plan.includesAllEnabledAccounts || plan.accountIDs.contains(account.id) else { return nil }
        id = plan.id
        title = plan.displayName
        let pending: String
        switch (clientEnabled, account.enabled) {
        case (true, true):
            detail = plan.includesAllEnabledAccounts ? "自动包含所有已启用账号" : "方案已指定此账号"
            return
        case (false, true): pending = "客户端"
        case (true, false): pending = "账号"
        case (false, false): pending = "客户端和账号"
        }
        detail = plan.includesAllEnabledAccounts ? "启用\(pending)后自动参与" : "方案已指定，启用\(pending)后参与"
    }
}

private struct ClientDetailRow<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).foregroundStyle(.secondary).frame(width: 82, alignment: .leading)
            content
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 10)
    }
}

struct ClientApplicationAppearance {
    var icon: NSImage?
    var isMissing = false

    @MainActor static func read(at path: String) -> Self {
        guard path.hasPrefix("/") else { return Self() }
        let url = URL(filePath: path)
        let resource: URLResourceValues
        do {
            resource = try url.resourceValues(forKeys: [.isDirectoryKey, .isReadableKey])
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return Self(isMissing: true)
        } catch {
            return Self()
        }
        guard url.pathExtension.lowercased() == "app", resource.isDirectory == true, resource.isReadable == true,
              let bundle = Bundle(url: url), let info = bundle.infoDictionary, info["CFBundlePackageType"] as? String == "APPL"
        else { return Self() }
        let primaryIcons = ["CFBundleIcons", "CFBundleIcons~ipad"].compactMap { key in
            (info[key] as? [String: Any])?["CFBundlePrimaryIcon"] as? [String: Any]
        }
        let definitions = [info] + primaryIcons
        var files = [info["CFBundleIconFile"] as? String].compactMap { $0 }
        for definition in definitions {
            if let names = definition["CFBundleIconFiles"] as? [String] { files.append(contentsOf: names.reversed()) }
        }
        // Finder can superimpose launch-status badges. Prefer the game's original art when available.
        for file in files {
            if let icon = bundledIcon(named: file, in: bundle) { return Self(icon: icon) }
        }
        if let customIcon = (try? url.resourceValues(forKeys: [.customIconKey]))?.customIcon as? NSImage,
           customIcon.isValid { return Self(icon: customIcon) }
        if definitions.contains(where: { $0["CFBundleIconName"] as? String != nil }),
           let catalog = bundle.url(forResource: "Assets", withExtension: "car"),
           FileManager.default.isReadableFile(atPath: catalog.path) {
            let icon = NSWorkspace.shared.icon(forFile: path)
            if icon.isValid { return Self(icon: icon) }
        }
        return Self()
    }

    private static func bundledIcon(named name: String, in bundle: Bundle) -> NSImage? {
        guard !name.isEmpty else { return nil }
        let resource = name as NSString
        let base = resource.deletingPathExtension
        let extensions = resource.pathExtension.isEmpty ? ["icns", "png"] : [resource.pathExtension]
        let bundlePath = bundle.bundleURL.resolvingSymlinksInPath().path + "/"
        for ext in extensions {
            let variants = ext.lowercased() == "png" ? [base + "@3x", base + "@2x", base] : [base]
            for variant in variants {
                guard let url = bundle.url(forResource: variant, withExtension: ext),
                      url.resolvingSymlinksInPath().path.hasPrefix(bundlePath),
                      let image = NSImage(contentsOf: url), image.isValid else { continue }
                return image
            }
        }
        return nil
    }
}
