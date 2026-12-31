import Foundation

public enum ConfigurationProblemSeverity: Equatable, Sendable {
    case warning
    case error
}

public enum ConfigurationProblemScope: Equatable, Sendable {
    case shared
    case plan(UUID)
}

public enum ConfigurationRepairTarget: Equatable, Sendable {
    case settings
    case plan(UUID)
    case client(UUID)
    case account(clientID: UUID, accountID: UUID)
}

public struct ConfigurationProblem: Identifiable, Equatable, Sendable {
    public let id: String
    public let severity: ConfigurationProblemSeverity
    public let message: String
    public let scope: ConfigurationProblemScope
    public let repairTarget: ConfigurationRepairTarget?

    public init(
        id: String,
        severity: ConfigurationProblemSeverity,
        message: String,
        scope: ConfigurationProblemScope = .shared,
        repairTarget: ConfigurationRepairTarget? = nil
    ) {
        self.id = id
        self.severity = severity
        self.message = message
        self.scope = scope
        if let repairTarget {
            self.repairTarget = repairTarget
        } else if case let .plan(id) = scope {
            self.repairTarget = .plan(id)
        } else {
            self.repairTarget = nil
        }
    }
}

public enum MAAProfileName {
    public static func normalize(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let result = value.unicodeScalars.map { allowed.contains($0) ? String($0) : "-" }.joined()
        let trimmed = result.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? "default" : trimmed
    }

    package static func comparisonKey(_ value: String) -> String {
        normalize(value).folding(options: .caseInsensitive, locale: nil)
    }
}

package struct AccountSwitchingCheck: Equatable, Sendable {
    package let requiresSelectors: Bool
    package let multipleAccountsUnsupported: Bool
    package let missingSelectorIDs: Set<UUID>
    package let duplicateSelectorIDs: Set<UUID>
    /// For each ambiguous shorter selector, the enabled accounts that also contain it.
    package let containingAccounts: [UUID: Set<UUID>]

    package init(client: ClientConfiguration) {
        let enabled = client.accounts.filter(\.enabled)
        requiresSelectors = enabled.count > 1 && client.kind.supportsAccountSwitching
        multipleAccountsUnsupported = enabled.count > 1 && !client.kind.supportsAccountSwitching
        guard requiresSelectors else {
            missingSelectorIDs = []
            duplicateSelectorIDs = []
            containingAccounts = [:]
            return
        }
        var groups = Dictionary(grouping: enabled) {
            client.kind.maaAccountSelector(from: $0.accountSelector)?.lowercased() ?? ""
        }
        missingSelectorIDs = Set((groups.removeValue(forKey: "") ?? []).map(\.id))
        duplicateSelectorIDs = Set(groups.values.filter { $0.count > 1 }.flatMap { $0.map(\.id) })
        let selectors = enabled.compactMap { account in
            client.kind.maaAccountSelector(from: account.accountSelector).map { (id: account.id, text: $0) }
        }
        var containing: [UUID: Set<UUID>] = [:]
        for short in selectors {
            for long in selectors where short.text.utf8.count < long.text.utf8.count &&
                long.text.range(of: short.text, options: .literal) != nil {
                containing[short.id, default: []].insert(long.id)
            }
        }
        containingAccounts = containing
    }
}

public enum ConfigurationValidator {
    public static func structuralProblems(in configuration: AppConfiguration) -> [ConfigurationProblem] {
        var result: [ConfigurationProblem] = []
        if configuration.schemaVersion != AppConfiguration.currentSchemaVersion {
            result.append(.init(
                id: "schema-version",
                severity: .error,
                message: "配置协议 schema v\(configuration.schemaVersion) 与当前版本不兼容"
            ))
        }
        appendDuplicateProblems(
            configuration.clients.map(\.id),
            id: "duplicate-client-id",
            message: "客户端标识重复，请删除并重新添加重复项",
            to: &result
        )
        appendDuplicateProblems(
            configuration.clients.flatMap { $0.accounts.map(\.id) },
            id: "duplicate-account-id",
            message: "账号标识重复，请删除并重新添加重复项",
            to: &result
        )
        appendDuplicateProblems(
            configuration.plans.map(\.id),
            id: "duplicate-plan-id",
            message: "自动化方案标识重复，请删除并重新添加重复项",
            to: &result
        )

        let profiles = configuration.clients.map { MAAProfileName.comparisonKey($0.profileName) }
        appendDuplicateProblems(
            profiles,
            id: "duplicate-profile",
            message: "每个客户端需要使用不同的 MAA Profile 名称",
            to: &result
        )

        for plan in configuration.plans {
            let prefix = "plan-\(plan.id.uuidString.lowercased())"
            if Set(plan.stepOrder) != Set(TaskKind.allCases) || plan.stepOrder.count != TaskKind.allCases.count {
                result.append(.init(
                    id: "\(prefix)-step-order",
                    severity: .error,
                    message: "「\(plan.displayName)」的步骤顺序已损坏，请重新创建该方案",
                    scope: .plan(plan.id)
                ))
            }
            let retryRange = ExecutionPolicy.retryRange
            if !retryRange.contains(plan.policy.maxRetries) {
                result.append(.init(
                    id: "\(prefix)-max-retries",
                    severity: .error,
                    message: "「\(plan.displayName)」单步骤失败重试次数必须在 \(retryRange.lowerBound) 到 \(retryRange.upperBound) 之间",
                    scope: .plan(plan.id)
                ))
            }
            if plan.fight.enabled, plan.fight.usesCustomSettings {
                validate(plan.fight, prefix: "\(prefix)-fight", plan: plan, into: &result)
            }
            if plan.recruit.enabled, plan.recruit.usesCustomSettings {
                validate(plan.recruit, prefix: "\(prefix)-recruit", plan: plan, into: &result)
            }
            if plan.infrast.enabled, plan.infrast.usesCustomSettings {
                validate(plan.infrast, prefix: "\(prefix)-infrast", plan: plan, into: &result)
            }
            if plan.mall.enabled, plan.mall.usesCustomSettings, !(0...4).contains(plan.mall.formationIndex) {
                result.append(.init(
                    id: "\(prefix)-mall-formation",
                    severity: .error,
                    message: "「\(plan.displayName)」的信用关编队必须在 0 到 4 之间",
                    scope: .plan(plan.id)
                ))
            }
            if let problem = PlanScheduleValidator.problem(in: plan.schedule) {
                result.append(.init(
                    id: "\(prefix)-schedule",
                    severity: .error,
                    message: problem.message(planName: plan.displayName),
                    scope: .plan(plan.id)
                ))
            }
        }
        return result
    }

    public static func readinessProblems(
        in configuration: AppConfiguration,
        planID: UUID?,
        fightStageMemory: FightStageMemory = .init(),
        fileManager: FileManager = .default
    ) -> [ConfigurationProblem] {
        readinessProblems(in: configuration, planID: planID, fightStageMemory: fightStageMemory, fileManager: fileManager) { file, index in
            try InfrastScheduleCatalog.read(from: file).validate(shiftAt: index)
        }
    }

    package static func readinessProblems(
        in configuration: AppConfiguration,
        planID: UUID?,
        fightStageMemory: FightStageMemory,
        fileManager: FileManager = .default,
        validateSchedule: (URL, Int) throws -> Void
    ) -> [ConfigurationProblem] {
        var result = structuralProblems(in: configuration)
        if let planID {
            result.removeAll { problem in
                guard problem.severity == .warning,
                      case let .plan(sourcePlanID) = problem.scope
                else { return false }
                return sourcePlanID != planID
            }
        }
        guard !result.contains(where: { $0.severity == .error && $0.id.hasPrefix("duplicate-") }) else {
            return result
        }
        if !fileManager.isExecutableFile(atPath: configuration.cliPath) {
            result.append(.init(
                id: "maa-cli-missing",
                severity: .error,
                message: "找不到可执行的 maa-cli：\(configuration.cliPath)",
                repairTarget: .settings
            ))
        }
        guard let planID, let plan = configuration.plans.first(where: { $0.id == planID }) else {
            result.append(.init(id: "plan-missing", severity: .error, message: "至少需要创建一个自动化方案"))
            return result
        }
        let planName = plan.displayName
        if plan.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            result.append(.init(
                id: "plan-name-empty",
                severity: .error,
                message: "方案名称不能为空",
                scope: .plan(plan.id)
            ))
        }
        if plan.enabledTasks.isEmpty {
            result.append(.init(
                id: "plan-tasks-empty",
                severity: .error,
                message: "「\(planName)」没有启用任何步骤",
                scope: .plan(plan.id)
            ))
        }
        if let problem = scheduleProblem(for: plan, validateSchedule: validateSchedule) {
            result.append(problem)
        }

        let activeClients = configuration.clients.filter { client in
            client.enabled && client.accounts.contains(where: plan.includes)
        }
        if activeClients.isEmpty {
            result.append(.init(
                id: "plan-accounts-empty",
                severity: .error,
                message: "「\(planName)」没有可执行的账号",
                scope: .plan(plan.id)
            ))
        }
        for client in activeClients {
            let clientName = client.displayName
            if client.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result.append(.init(
                    id: "client-\(client.id)-name-empty",
                    severity: .error,
                    message: "客户端名称不能为空",
                    scope: .plan(plan.id),
                    repairTarget: .client(client.id)
                ))
            }
            if !fileManager.fileExists(atPath: client.appPath) {
                result.append(.init(
                    id: "client-\(client.id)-app-missing",
                    severity: .warning,
                    message: "\(clientName) 的应用路径不存在，运行时会跳过该客户端",
                    scope: .plan(plan.id),
                    repairTarget: .client(client.id)
                ))
            }
            if client.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result.append(.init(
                    id: "client-\(client.id)-bundle-missing",
                    severity: .warning,
                    message: "\(clientName) 缺少 Bundle Identifier，运行时会跳过该客户端",
                    scope: .plan(plan.id),
                    repairTarget: .client(client.id)
                ))
            }
            if (try? PortAddress(client.address)) == nil {
                result.append(.init(
                    id: "client-\(client.id)-address-invalid",
                    severity: .warning,
                    message: "\(clientName) 的 MaaTools 地址无效，运行时会跳过该客户端",
                    scope: .plan(plan.id),
                    repairTarget: .client(client.id)
                ))
            }

            let switching = AccountSwitchingCheck(client: client)
            let targetAccounts = client.accounts.filter(plan.includes)
            if plan.fight.enabled, !plan.fight.usesCustomSettings || plan.fight.stageStrategy != .fixed {
                for account in targetAccounts where !FightStagePolicy.canResumeWithoutSettingRegularTarget(
                    in: plan.fight, memory: fightStageMemory, clientID: client.id, accountID: account.id
                ) {
                    result.append(.init(
                        id: "plan-\(plan.id)-fight-memory-\(client.id)-\(account.id)",
                        severity: .warning,
                        message: "「\(planName)」还没有「\(clientName) / \(account.displayName)」的常规关卡记录。运行时会先读取游戏里的关卡，识别不到时需要设置账号常规目标或备用关卡。",
                        scope: .plan(plan.id)
                    ))
                }
            }
            for account in targetAccounts where account.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result.append(.init(
                    id: "account-\(account.id)-name-empty",
                    severity: .error,
                    message: "\(clientName) 中的账号名称不能为空",
                    scope: .plan(plan.id),
                    repairTarget: .account(clientID: client.id, accountID: account.id)
                ))
            }
            if !client.kind.supportsAccountSwitching {
                if switching.multipleAccountsUnsupported {
                    result.append(.init(
                        id: "client-\(client.id)-account-switch-unsupported",
                        severity: .error,
                        message: "\(clientName) 的\(client.kind.title)不支持自动切换账号，请只启用一个账号",
                        scope: .plan(plan.id),
                        repairTarget: .client(client.id)
                    ))
                }
                for account in targetAccounts where !account.accountSelector.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    result.append(.init(
                        id: "account-\(account.id)-selector-unsupported",
                        severity: .error,
                        message: "\(account.displayName) 属于\(client.kind.title)，账号片段必须留空",
                        scope: .plan(plan.id),
                        repairTarget: .account(clientID: client.id, accountID: account.id)
                    ))
                }
            } else if switching.requiresSelectors {
                for account in targetAccounts where switching.missingSelectorIDs.contains(account.id) {
                    result.append(.init(
                        id: "account-\(account.id)-selector-empty",
                        severity: .warning,
                        message: "\(account.displayName) 缺少唯一账号片段，运行时会跳过该账号",
                        scope: .plan(plan.id),
                        repairTarget: .account(clientID: client.id, accountID: account.id)
                    ))
                }
                if !switching.duplicateSelectorIDs.isEmpty {
                    result.append(.init(
                        id: "client-\(client.id)-selector-duplicate",
                        severity: .error,
                        message: "\(clientName) 的账号片段不能重复",
                        scope: .plan(plan.id),
                        repairTarget: .client(client.id)
                    ))
                }
                for account in targetAccounts where switching.containingAccounts[account.id] != nil {
                    result.append(.init(
                        id: "account-\(account.id)-selector-contained",
                        severity: .error,
                        message: "此账号的匹配片段被同客户端其他账号的片段包含，请改用唯一片段。",
                        scope: .plan(plan.id),
                        repairTarget: .account(clientID: client.id, accountID: account.id)
                    ))
                }
            }
        }
        return result
    }

    private static func scheduleProblem(
        for plan: AutomationPlan, validateSchedule: (URL, Int) throws -> Void
    ) -> ConfigurationProblem? {
        guard plan.infrast.enabled, plan.infrast.effectiveMode == .customSchedule else { return nil }
        guard let file = plan.infrast.customScheduleFile else {
            return .init(id: "plan-custom-infrast-missing", severity: .error,
                         message: "请为「\(plan.displayName)」选择排班文件。", scope: .plan(plan.id))
        }
        do {
            try validateSchedule(file, plan.infrast.customSchedulePlanIndex)
        } catch {
            return .init(id: "plan-custom-infrast-invalid", severity: .error,
                         message: "「\(plan.displayName)」\(error.localizedDescription)", scope: .plan(plan.id))
        }
        return nil
    }

    private static func validate(
        _ value: FightConfiguration,
        prefix: String,
        plan: AutomationPlan,
        into result: inout [ConfigurationProblem]
    ) {
        let name = plan.displayName
        if !value.fallbackStage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           FightStagePolicy.regularStage(from: value.fallbackStage, times: 1) == nil {
            result.append(.init(id: "\(prefix)-fallback-stage", severity: .error,
                                message: "「\(name)」的备用关卡需要填写常规关卡编号，例如 1-7", scope: .plan(plan.id)))
        }
        if value.weeklyAnnihilation.enabled, value.stageStrategy == .fixed, FightStagePolicy.regularStage(from: value.stage, times: 1) == nil {
            result.append(.init(id: "\(prefix)-regular-stage", severity: .error,
                                message: "「\(name)」启用优先剿灭后，请指定后续常规关卡", scope: .plan(plan.id)))
        }
        if value.stageStrategy == .fixed {
            let stage = value.stage.trimmingCharacters(in: .whitespacesAndNewlines)
            if stage.isEmpty || stage.count > 128 || stage.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) {
                result.append(.init(
                    id: "\(prefix)-stage",
                    severity: .error,
                    message: "「\(name)」的固定关卡名必须为 1 到 128 个有效字符",
                    scope: .plan(plan.id)
                ))
            }
        }
        let checks: [(String, Bool, String)] = [
            ("medicine", value.medicine.map { $0 >= 0 } ?? true, "理智药数量不能为负数"),
            ("medicine-expire-days", value.medicineExpireDays.map { (1...365).contains($0) } ?? true, "临期理智药天数必须在 1 到 365 之间"),
            ("stone", value.stone.map { $0 >= 0 } ?? true, "源石数量不能为负数"),
            ("times", value.times.map { $0 > 0 } ?? true, "作战次数必须大于 0"),
            ("series", value.series.map { (-1...10).contains($0) } ?? true, "连战次数必须在 -1 到 10 之间"),
        ]
        for (field, valid, message) in checks where !valid {
            result.append(.init(
                id: "\(prefix)-\(field)",
                severity: .error,
                message: "「\(name)」的\(message)",
                scope: .plan(plan.id)
            ))
        }
    }

    private static func validate(
        _ value: RecruitConfiguration,
        prefix: String,
        plan: AutomationPlan,
        into result: inout [ConfigurationProblem]
    ) {
        let name = plan.displayName
        if !(0...12).contains(value.times) {
            result.append(.init(
                id: "\(prefix)-times",
                severity: .error,
                message: "「\(name)」的招募次数必须在 0 到 12 之间",
                scope: .plan(plan.id)
            ))
        }
        for (field, values) in [("首选标签", value.firstTags), ("保留标签", value.preserveTags)] {
            let normalized = values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            if normalized.contains(where: \.isEmpty) || Set(normalized).count != normalized.count {
                result.append(.init(
                    id: "\(prefix)-tags-\(field)",
                    severity: .error,
                    message: "「\(name)」的\(field)不能包含空值或重复项",
                    scope: .plan(plan.id)
                ))
            }
        }
    }

    private static func validate(
        _ value: InfrastConfiguration,
        prefix: String,
        plan: AutomationPlan,
        into result: inout [ConfigurationProblem]
    ) {
        let name = plan.displayName
        let facilities = value.effectiveFacilities
        let hasNoSelection = value.mode == .fullShift && value.facilities.isEmpty
        let hasDuplicates = value.mode != .customSchedule && Set(facilities).count != facilities.count
        if hasNoSelection || hasDuplicates {
            result.append(.init(
                id: "\(prefix)-facilities",
                severity: .error,
                message: hasNoSelection ? "「\(name)」至少需要选择一个基建设施" : "「\(name)」选中了重复的基建设施",
                scope: .plan(plan.id)
            ))
        }
        if value.mode != .queueRotation, !(0...1).contains(value.threshold) {
            result.append(.init(
                id: "\(prefix)-threshold",
                severity: .error,
                message: "「\(name)」的\(InfrastConfiguration.workMoodThresholdTitle)必须在 0% 到 100% 之间",
                scope: .plan(plan.id)
            ))
        }
        if value.mode == .customSchedule, value.customSchedulePlanIndex < 0 {
            result.append(.init(
                id: "\(prefix)-plan-index",
                severity: .error,
                message: "「\(name)」需要重新选择班次",
                scope: .plan(plan.id)
            ))
        }
    }

    private static func appendDuplicateProblems<T: Hashable>(
        _ values: [T],
        id: String,
        message: String,
        to result: inout [ConfigurationProblem]
    ) {
        if Set(values).count != values.count {
            result.append(.init(id: id, severity: .error, message: message))
        }
    }

}
