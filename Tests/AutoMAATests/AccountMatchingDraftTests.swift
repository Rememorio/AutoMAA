import AutoMAAKit
import Foundation
import Testing
@testable import AutoMAA

@Suite("Account matching drafts")
struct AccountMatchingDraftTests {
    private func client(_ accounts: [AccountConfiguration], kind: ClientKind = .official) -> ClientConfiguration {
        ClientConfiguration(name: "测试客户端", kind: kind, appPath: "", address: "127.0.0.1:61457",
                            profileName: "matching-draft", bundleIdentifier: "dev.automaa.tests.matching", accounts: accounts)
    }

    @Test("a second enabled account can fill a previous blank without changing the source or hiding the field")
    func fillPreviousBlank() {
        let first = AccountConfiguration(name: "甲", accountSelector: "  ")
        let disabled = AccountConfiguration(name: "停用", enabled: false)
        let original = client([first, disabled])
        let second = AccountConfiguration(name: "乙", accountSelector: "beta")
        let empty = AccountMatchingDraft(client: original, account: second, supplementarySelectors: [:])
        #expect(empty.supplementaryAccounts == [first])
        #expect(empty.warning?.contains("甲") == true)
        #expect(empty.error == nil)
        let filled = AccountMatchingDraft(client: original, account: second, supplementarySelectors: [first.id: " alpha "])
        #expect(filled.supplementaryAccounts == [first])
        #expect(filled.client.accounts.map(\.accountSelector) == ["alpha", "", "beta"])
        #expect(filled.warning == nil && filled.error == nil)
        #expect(original.accounts == [first, disabled])
    }

    @Test("edits replace their own account, ignore disabled accounts and never echo conflicting selectors")
    func checkConflicts() {
        let first = AccountConfiguration(name: "甲", accountSelector: "sample-token")
        var second = AccountConfiguration(name: "乙", accountSelector: "other")
        let original = client([first, second])
        second.accountSelector = "  SAMPLE-token\n"
        let conflict = AccountMatchingDraft(client: original, account: second, supplementarySelectors: [:])
        #expect(conflict.error?.contains("甲") == true)
        #expect(conflict.error?.contains("乙") == true)
        #expect(conflict.error?.lowercased().contains("sample-token") == false)
        #expect(conflict.client.accounts == [first, second])
        second.enabled = false
        let disabled = AccountMatchingDraft(client: original, account: second, supplementarySelectors: [:])
        #expect(disabled.warning == nil && disabled.error == nil)
        #expect(disabled.supplementaryAccounts.isEmpty)
    }

    @Test("servers using the current login allow saving the additional account disabled")
    func unsupportedSwitching() {
        let first = AccountConfiguration(name: "甲")
        let original = client([first], kind: .yoStarEN)
        var second = AccountConfiguration(name: "乙")
        let conflict = AccountMatchingDraft(client: original, account: second, supplementarySelectors: [:])
        #expect(conflict.error?.contains("甲") == true)
        #expect(conflict.supplementaryAccounts.isEmpty)
        second.enabled = false
        let disabled = AccountMatchingDraft(client: original, account: second, supplementarySelectors: [first.id: "unused"])
        #expect(disabled.error == nil)
        #expect(disabled.client.accounts == [first, second])
    }

    @Test("an enabled login can contain another account’s selector even outside the selected plan")
    func containedSelectors() {
        let short = AccountConfiguration(name: "甲", accountSelector: "星队")
        let long = AccountConfiguration(name: "乙", accountSelector: "白星队长")
        let partial = AccountConfiguration(name: "丙", accountSelector: "队长官")
        for kind in ClientKind.allCases where kind.supportsAccountSwitching {
            let original = client([short, long, partial], kind: kind)
            let draft = AccountMatchingDraft(client: original, account: long, supplementarySelectors: [:])
            #expect(draft.error?.contains("包含") == true)
            #expect(draft.error?.contains(short.accountSelector) == false)

            func unsafe(_ selected: AccountConfiguration, in client: ClientConfiguration) -> Bool {
                var plan = AutomationPlan.lightRoutine
                plan.includesAllEnabledAccounts = false
                plan.accountIDs = [selected.id]
                let config = AppConfiguration(cliPath: "/usr/bin/true", clients: [client], plans: [plan])
                return ConfigurationValidator.readinessProblems(in: config, planID: plan.id).contains {
                    $0.severity == .error && $0.repairTarget == .account(clientID: client.id, accountID: selected.id)
                        && $0.message.contains("包含")
                }
            }
            #expect(unsafe(short, in: original))
            #expect(!unsafe(long, in: original))
            #expect(!unsafe(partial, in: original))
            var disabled = original
            disabled.accounts[1].enabled = false
            #expect(!unsafe(short, in: disabled))
        }
        let distinct = ["A*b", "Axxb", "a*bx", "ab*", "bare"].map { AccountConfiguration(name: "测试", accountSelector: $0) }
        #expect(AccountSwitchingCheck(client: client(distinct)).containingAccounts.isEmpty)
    }

    @Test("a changed selector, conflict or failed write leaves all accounts and plan membership intact")
    @MainActor
    func atomicSave() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "matching-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let directories = AppDirectories(root: root)
        let model = AppModel(directories: directories, launchAgentsDirectory: root.appending(path: "LaunchAgents"),
                             managesSystemLaunchAgents: false, checksForUpdatesAutomatically: false,
                             allowsAutomaticMAAMaintenance: false, runnerExecutableURL: URL(filePath: "/usr/bin/true"))
        let first = AccountConfiguration(name: "甲")
        let second = AccountConfiguration(name: "乙", accountSelector: "east")
        let original = client([first])
        model.configuration.clients = [original]
        model.configuration.plans[0].includesAllEnabledAccounts = false
        model.configuration.plans[0].accountIDs = [first.id]
        let planID = model.configuration.plans[0].id
        func save(_ selector: String) -> String? {
            model.saveAccountDraft(second, clientID: original.id, isNew: true, planIDs: [planID],
                                   supplementarySelectors: [first.id: selector])
        }
        model.configuration.clients[0].accounts[0].accountSelector = "previous"
        #expect(save("west") != nil)
        #expect(model.configuration.clients[0].accounts[0].accountSelector == "previous")
        model.configuration.clients = [original]
        #expect(model.saveNow(showConfirmation: false))
        let before = model.configuration
        #expect(save("EAST")?.contains("重复") == true)
        #expect(model.configuration == before)
        #expect(try ConfigurationStore(directories: directories).load() == before)

        try FileManager.default.removeItem(at: directories.configuration)
        try FileManager.default.createDirectory(at: directories.configuration, withIntermediateDirectories: false)
        #expect(save("west") != nil)
        #expect(model.configuration == before)
        try FileManager.default.removeItem(at: directories.configuration)
        #expect(save("west") == nil)
        let stored = try ConfigurationStore(directories: directories).load()
        #expect(stored == model.configuration)
        #expect(stored.clients[0].accounts.map(\.accountSelector) == ["west", "east"])
        #expect(stored.plans[0].accountIDs == [first.id, second.id])
    }
}
