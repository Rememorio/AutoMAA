import AutoMAAKit
import SwiftUI

struct AccountEditorView: View {
    @EnvironmentObject private var model: AppModel
    let matching: AccountMatchingDraft
    @Binding var account: AccountConfiguration
    @Binding var supplementarySelectors: [UUID: String]
    @Binding var planIDs: Set<UUID>

    var body: some View {
        let client = matching.client
        VStack(alignment: .leading, spacing: 12) {
            EditorFieldRow(title: "客户端") {
                Text(client.displayName).textSelection(.enabled)
            }
            EditorFieldRow(title: "名称") {
                TextField("账号名称", text: $account.name)
                    .textFieldStyle(.roundedBorder).accessibilityLabel("账号名称")
                    .frame(maxWidth: FormWidth.shortText)
            }
            EditorFieldRow(title: "") {
                Toggle("启用账号", isOn: $account.enabled)
            }
            Divider()
            if client.kind.supportsAccountSwitching {
                EditorFieldRow(title: "匹配片段") {
                    selectorField("账号匹配片段", text: $account.accountSelector)
                }
                if !matching.supplementaryAccounts.isEmpty {
                    Text("同时补填其他已启用账号的匹配片段")
                        .font(.caption).foregroundStyle(.secondary).padding(.leading, 92)
                    ForEach(matching.supplementaryAccounts) { other in
                        EditorFieldRow(title: other.displayName) {
                            selectorField("\(other.displayName)的匹配片段", text: Binding(
                                get: { supplementarySelectors[other.id] ?? "" },
                                set: { supplementarySelectors[other.id] = $0 }
                            ))
                        }
                    }
                }
            } else if !account.accountSelector.isEmpty {
                Button("清空账号片段") { account.accountSelector = "" }
                    .padding(.leading, 92)
            }
            VStack(alignment: .leading, spacing: 6) {
                if let error = matching.error {
                    Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                }
                if let warning = matching.warning {
                    Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                if matching.error == nil && matching.warning == nil {
                    Text(client.kind.supportsAccountSwitching
                         ? "只启用一个账号时可留空，启用多个账号时各自的匹配片段须唯一。"
                         : "使用游戏当前登录账号，此服务器只能启用一个账号。")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption).fixedSize(horizontal: false, vertical: true).padding(.leading, 92)
            Divider()
            Text("参与的自动化方案")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            if model.configuration.plans.isEmpty {
                Text("尚未创建自动化方案").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(model.configuration.plans) { plan in
                Toggle(isOn: Binding(get: { plan.includesAllEnabledAccounts || planIDs.contains(plan.id) }, set: {
                    if $0 { planIDs.insert(plan.id) } else { planIDs.remove(plan.id) }
                })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(plan.displayName)
                        if plan.includesAllEnabledAccounts {
                            Text("自动包含所有已启用账号").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }.disabled(plan.includesAllEnabledAccounts)
            }
        }
        .toggleStyle(.checkbox)
    }

    private func selectorField(_ label: String, text: Binding<String>) -> some View {
        TextField("登录页中的唯一片段", text: text)
            .textFieldStyle(.roundedBorder).accessibilityLabel(label)
            .frame(maxWidth: FormWidth.shortText)
    }
}
