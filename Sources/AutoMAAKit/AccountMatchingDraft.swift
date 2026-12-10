import Foundation

package struct AccountMatchingDraft: Sendable {
    package let client: ClientConfiguration
    package let supplementaryAccounts: [AccountConfiguration]
    package let error: String?
    package let warning: String?

    package init(client: ClientConfiguration, account: AccountConfiguration, supplementarySelectors: [UUID: String]) {
        var candidate = client
        if let index = candidate.accounts.firstIndex(where: { $0.id == account.id }) {
            candidate.accounts[index] = account
        } else {
            candidate.accounts.append(account)
        }

        // Keep the same fields visible while the user fills them in.
        let blanks = AccountSwitchingCheck(client: candidate).missingSelectorIDs
        supplementaryAccounts = candidate.accounts.filter { account.enabled && $0.id != account.id && blanks.contains($0.id) }
        var pending = account.enabled ? supplementarySelectors : [:]
        for index in candidate.accounts.indices {
            let id = candidate.accounts[index].id
            guard id != account.id, blanks.contains(id), let value = pending.removeValue(forKey: id) else { continue }
            if let selector = client.kind.maaAccountSelector(from: value) {
                candidate.accounts[index].accountSelector = selector
            }
        }
        self.client = candidate
        let check = AccountSwitchingCheck(client: candidate)
        func names(_ ids: Set<UUID>) -> String {
            let names = candidate.accounts.filter { ids.contains($0.id) }.map { "「\($0.displayName)」" }.joined(separator: "、")
            return SensitiveDataRedactor.redact(names, sensitiveValues: candidate.accounts.map(\.accountSelector))
        }

        let editedIDs = Set(supplementarySelectors.keys).union([account.id])
        let overlaps = check.containingAccounts.filter { editedIDs.contains($0.key) || !$0.value.isDisjoint(with: editedIDs) }
        if !pending.isEmpty {
            error = "其他账号的配置已变化，请重新打开编辑窗口。"
        } else if account.enabled && check.multipleAccountsUnsupported {
            let others = Set(candidate.accounts.filter { $0.enabled && $0.id != account.id }.map(\.id))
            error = "\(names(others))已启用。此服务器不支持切换，请取消勾选“启用账号”或先停用其他账号。"
        } else if account.enabled && !client.kind.supportsAccountSwitching &&
                    !account.accountSelector.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            error = "此服务器使用当前登录账号，请清空匹配片段。"
        } else if account.enabled && !check.duplicateSelectorIDs.isDisjoint(with: editedIDs) {
            error = "\(names(check.duplicateSelectorIDs))的匹配片段重复，请改用不同的片段。"
        } else if account.enabled && !overlaps.isEmpty {
            error = "其他已启用账号的片段包含\(names(Set(overlaps.keys)))的匹配片段，请改用能区分账号的片段。"
        } else {
            error = nil
        }

        if account.enabled && !check.duplicateSelectorIDs.isEmpty && check.duplicateSelectorIDs.isDisjoint(with: editedIDs) {
            warning = "\(names(check.duplicateSelectorIDs))的匹配片段重复，请编辑这些账号后再运行。"
        } else if account.enabled && overlaps.isEmpty && !check.containingAccounts.isEmpty {
            warning = "\(names(Set(check.containingAccounts.keys)))的匹配片段可能选中其他账号，请编辑后再运行这些账号。"
        } else if account.enabled && !check.missingSelectorIDs.isEmpty {
            warning = "\(names(check.missingSelectorIDs))还缺少匹配片段，留空会跳过对应账号。"
        } else {
            warning = nil
        }
    }
}
