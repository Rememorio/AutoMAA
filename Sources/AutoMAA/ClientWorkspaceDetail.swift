import AppKit
import AutoMAAKit
import SwiftUI

struct AccountMonogram: View {
    let name: String
    let isSelected: Bool
    var size: CGFloat = 24

    var body: some View {
        Circle()
            .fill(isSelected ? Color.maaAction : Color.secondary.opacity(0.14))
            .frame(width: size, height: size)
            .overlay {
                Group {
                    if let initial = name.first(where: { !$0.isWhitespace }) {
                        Text(String(initial)).lineLimit(1).minimumScaleFactor(0.7)
                    } else {
                        Image(systemName: "person.fill")
                    }
                }
                .font(.system(size: size * 0.5, weight: .medium, design: .rounded))
                .foregroundStyle(isSelected ? Color.white : .primary)
                .padding(size * 0.1)
            }
            .accessibilityHidden(true)
    }
}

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
                if let account {
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        accountDetails(account, at: context.date)
                    }
                } else {
                    clientDetails
                }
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
            if let account {
                AccountMonogram(name: account.displayName, isSelected: client.enabled && account.enabled, size: 36)
            } else if let icon = application.icon {
                Image(nsImage: icon).resizable().interpolation(.high).scaledToFit()
                    .frame(width: 32, height: 32)
                    .clipShape(.rect(cornerRadius: 7, style: .continuous))
                    .accessibilityHidden(true)
            } else {
                Image(systemName: "desktopcomputer")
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
        if account != nil {
            parts.append(client.displayName)
        } else if client.displayName != client.kind.title {
            parts.append(client.kind.title)
        }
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
                connectionValue("截图方式", client.usesSystemScreenCapture ? "系统屏幕捕捉" : "maa-cli 默认")
                connectionValue("MAA Profile", client.profileName)
                connectionValue("Bundle ID", client.bundleIdentifier.isEmpty ? "尚未设置" : client.bundleIdentifier)
            }
        }
        .padding(.vertical, 4)
    }

    private func accountDetails(_ account: AccountConfiguration, at date: Date) -> some View {
        let summary = AccountWorkspaceSummary(client: client, account: account, plans: plans, at: date,
            memory: model.fightStageMemory, weekly: model.weeklyAnnihilation,
            entries: model.activityEntries, activeRunID: model.activeRunID)
        let matching = AccountSwitchingCheck(client: client)
        return VStack(alignment: .leading, spacing: 0) {
            ClientDetailRow(title: "登录方式") {
                if account.enabled && matching.multipleAccountsUnsupported {
                    ActionTextButton(title: "此服务器仅支持一个账号，调整…", symbol: "exclamationmark.circle", tint: .orange) {
                        openEditor(.account(client.id, account.id))
                    }.disabled(model.isWorkflowRunning)
                } else if matching.duplicateSelectorIDs.contains(account.id) || matching.containingAccounts[account.id] != nil {
                    let title = matching.duplicateSelectorIDs.contains(account.id) ? "匹配片段重复，修改…" : "匹配片段不唯一，修改…"
                    ActionTextButton(title: title, symbol: "exclamationmark.circle", tint: .orange) {
                        openEditor(.account(client.id, account.id))
                    }.disabled(model.isWorkflowRunning)
                } else if matching.missingSelectorIDs.contains(account.id) {
                    ActionTextButton(title: "设置账号匹配片段…", symbol: "pencil",
                                     help: "多账号运行需要唯一的匹配片段") { openEditor(.account(client.id, account.id)) }
                        .disabled(model.isWorkflowRunning)
                } else if client.kind.maaAccountSelector(from: account.accountSelector) != nil {
                    Text("按匹配片段切换账号")
                } else {
                    Text("使用游戏当前登录账号")
                }
            }
            if let stage = summary.stage {
                Divider()
                ClientDetailRow(title: "常规恢复目标") {
                    Text(stage).textSelection(.enabled)
                        .help("跟随常规关卡时，遇到剿灭或无法识别关卡会使用这个目标。")
                }
            }
            if summary.weeklyStatus != .disabled {
                Divider()
                ClientDetailRow(title: "本周剿灭") {
                    Text(summary.weeklyStatus.title)
                        .foregroundStyle(summary.weeklyStatus == .unconfirmed ? Color.orange : .primary)
                }
            }
            Divider()
            SectionHeading(title: "参与的方案").padding(.top, 16).padding(.bottom, 6)
            if plans.isEmpty {
                Text("尚未创建方案").font(.callout).foregroundStyle(.secondary)
            } else if summary.memberships.isEmpty {
                ActionTextButton(title: "选择方案…", symbol: "checklist") { openEditor(.account(client.id, account.id)) }
                    .disabled(model.isWorkflowRunning)
            } else {
                ForEach(summary.memberships) { membership in
                    let schedule = DashboardScheduleState.resolve(plan: membership.plan,
                        isCurrent: model.isPlanScheduleCurrent(membership.plan),
                        isInstalled: model.installedPlanIDs.contains(membership.id),
                        isSynchronizing: model.isSynchronizingSchedules, now: date)
                    let caption = membership.caption(schedule: schedule, at: date)
                    DashboardSummaryRow(title: membership.title, detail: caption.map { Text($0) },
                                        help: "查看方案「\(membership.title)」 · \(membership.detail)") {
                        model.selection = .plan(membership.id)
                    }
                    .accessibilityHint(membership.detail)
                    if membership.id != summary.memberships.last?.id { Divider() }
                }
            }
            if !summary.recentRuns.isEmpty {
                SectionHeading(title: "最近运行").padding(.top, 16).padding(.bottom, 6)
                ForEach(summary.recentRuns) { run in
                    let detail = Text("\(run.detail) · \(run.startedAt, format: .dateTime.month().day().hour().minute())")
                    let help = "查看「\(run.title)」中此账号的" + (run.runID == nil ? "日志" : "运行结果")
                    DashboardSummaryRow(title: run.title, detail: detail, symbol: run.issue?.symbol,
                                        tint: run.issue?.color ?? .secondary, help: help) {
                        if let runID = run.runID {
                            model.showActivity(runID: runID, accountEntryID: run.entryID)
                        } else {
                            model.showActivityLog(sessionID: run.id, entryID: run.entryID)
                        }
                    }
                    .lineLimit(1)
                    .accessibilityHint(help)
                    if run.id != summary.recentRuns.last?.id { Divider() }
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
