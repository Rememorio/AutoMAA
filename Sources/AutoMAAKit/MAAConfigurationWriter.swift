import Foundation

extension ClientConfiguration {
    var maaProfileName: String { MAAProfileName.normalize(profileName) }

    var maaConnection: [(String, String)] {
        var fields = [("preset", "PlayCover"), ("address", address)]
        if usesSystemScreenCapture { fields.append(("config", "MacSCK")) }
        return fields
    }
}

public enum MAAConfigurationWriterError: LocalizedError, Equatable {
    case invalidConfiguration(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidConfiguration(message): message
        }
    }
}

public struct MAAConfigurationWriter: Sendable {
    public let directories: AppDirectories

    public init(directories: AppDirectories = .init()) {
        self.directories = directories
    }

    public func prepare(
        _ configuration: AppConfiguration,
        fightStageMemory: FightStageMemory = .init()
    ) throws {
        try directories.prepare()
        try validate(configuration)
        var generated: Set<String> = []
        for client in configuration.clients {
            generated.insert("profiles/\(client.maaProfileName).toml")
            let shutdown = shutdownTaskName(clientID: client.id)
            generated.insert("tasks/\(shutdown).json")
            try writeTaskFile(name: shutdown, title: "退出游戏", type: "CloseDown",
                              parameters: ["client_type": client.kind.maaTaskClientType], client: client)
            for account in client.accounts {
                let name = startupTaskName(clientID: client.id, accountID: account.id)
                generated.insert("tasks/\(name).json")
                var parameters: [String: Any] = [
                    "client_type": client.kind.maaTaskClientType,
                    "start_game_enabled": false,
                ]
                if let selector = client.kind.maaAccountSelector(from: account.accountSelector) {
                    parameters["account_name"] = selector
                }
                try writeTaskFile(name: name, title: "账号准备", type: "StartUp", parameters: parameters, client: client)
            }
            for plan in configuration.plans {
                for account in client.accounts {
                    for task in TaskKind.allCases {
                        let fightStageResolution = task == .fight
                            ? FightStagePolicy.resolve(
                                plan.fight,
                                memory: fightStageMemory,
                                clientID: client.id,
                                accountID: account.id
                            )
                            : .omitted
                        guard fightStageResolution != .unavailable else { continue }
                        generated.insert("tasks/\(taskName(planID: plan.id, clientID: client.id, accountID: account.id, task: task)).json")
                        try writeTask(
                            task,
                            plan: plan,
                            account: account,
                            client: client,
                            fightStageResolution: fightStageResolution
                        )
                    }
                }
            }
        }
        try removeStaleGeneratedFiles(keeping: generated)
        try removeOrphanedTaskFiles(keeping: generated)
        // A case-only rename can refer to the same file as the old manifest entry.
        for client in configuration.clients {
            try writeProfile(for: client)
        }
        let manifest = try JSONEncoder().encode(generated.sorted())
        try manifest.write(to: directories.generatedManifest, options: .atomic)
    }

    public func taskName(planID: UUID, clientID: UUID, accountID: UUID, task: TaskKind) -> String {
        "\(planID.uuidString.lowercased())-\(clientID.uuidString.lowercased())-\(accountID.uuidString.lowercased())-\(task.rawValue)"
    }

    func startupTaskName(clientID: UUID, accountID: UUID) -> String {
        "\(clientID.uuidString.lowercased())-\(accountID.uuidString.lowercased())-startup"
    }

    func shutdownTaskName(clientID: UUID) -> String {
        "\(clientID.uuidString.lowercased())-closedown"
    }

    private func validate(_ configuration: AppConfiguration) throws {
        if let problem = ConfigurationValidator.structuralProblems(in: configuration).first(where: {
            $0.severity == .error
        }) {
            throw MAAConfigurationWriterError.invalidConfiguration(problem.message)
        }
        // maa-cli resolves JSON and YAML before the generated TOML profile.
        let profiles = directories.maaConfig.appending(path: "profiles")
        for client in configuration.clients {
            let name = client.maaProfileName
            if ["json", "yaml", "yml"].contains(where: {
                FileManager.default.fileExists(atPath: profiles.appending(path: "\(name).\($0)").path)
            }) {
                throw MAAConfigurationWriterError.invalidConfiguration(
                    "MAA Profile「\(name)」与已有的 JSON 或 YAML 文件重名，请在连接详情中更换 Profile 名称"
                )
            }
        }
    }

    private func writeProfile(for client: ClientConfiguration) throws {
        let fields = client.maaConnection.map { key, value in "\(key) = \"\(escaped(value))\"" }
        let lines = ["[connection]"] + fields + [""]
        let url = directories.maaConfig
            .appending(path: "profiles")
            .appending(path: "\(client.maaProfileName).toml")
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    func writeTask(
        _ task: TaskKind,
        plan: AutomationPlan,
        account: AccountConfiguration,
        client: ClientConfiguration,
        fightStageResolution: FightStageResolution
    ) throws {
        let parameters: [String: Any]
        switch task {
        case .fight:
            var value: [String: Any] = [
                "server": client.kind.serverCode,
                "client_type": client.kind.maaTaskClientType,
            ]
            if case let .value(stage) = fightStageResolution { value["stage"] = stage }
            if plan.fight.usesCustomSettings {
                guard case .value = fightStageResolution else {
                    throw MAAConfigurationWriterError.invalidConfiguration(
                        "「\(plan.displayName)」缺少\(client.displayName) / \(account.displayName)的常规关卡记录"
                    )
                }
                if let medicine = plan.fight.medicine { value["medicine"] = medicine }
                if let medicineExpireDays = plan.fight.medicineExpireDays {
                    value["medicine_expire_days"] = medicineExpireDays
                }
                if let stone = plan.fight.stone { value["stone"] = stone }
                if let times = plan.fight.times { value["times"] = times }
                if let series = plan.fight.series { value["series"] = series }
                value["DrGrandet"] = plan.fight.drGrandet
            }
            parameters = value
        case .recruit:
            if plan.recruit.usesCustomSettings {
                let confirm = [
                    plan.recruit.autoConfirm3 ? 3 : nil,
                    plan.recruit.autoConfirm4 ? 4 : nil,
                    plan.recruit.autoConfirm5 ? 5 : nil,
                    plan.recruit.autoConfirm6 ? 6 : nil,
                ].compactMap { $0 }
                parameters = [
                    "refresh": plan.recruit.refresh,
                    "select": plan.recruit.autoConfirm6 ? [4, 5, 6] : [4, 5],
                    "confirm": confirm,
                    "first_tags": plan.recruit.firstTags,
                    "extra_tags_mode": plan.recruit.extraTagsMode.rawValue,
                    "times": plan.recruit.effectiveTimes,
                    "set_time": true,
                    "expedite": plan.recruit.expedite,
                    "preserve_tags": plan.recruit.preserveTags,
                    "recruitment_time": ["3": 540, "4": 540, "5": 540, "6": 540],
                    "server": client.kind.serverCode,
                ]
            } else {
                parameters = [
                    "refresh": false,
                    "select": [4, 5],
                    "confirm": [3, 4, 5],
                    "first_tags": [],
                    "extra_tags_mode": 0,
                    "times": plan.recruit.effectiveTimes,
                    "set_time": true,
                    "expedite": false,
                    "preserve_tags": ["支援机械"],
                    "recruitment_time": ["3": 540, "4": 540, "5": 540, "6": 540],
                    "report_to_penguin": false,
                    "penguin_id": "",
                    "report_to_yituliu": false,
                    "yituliu_id": "",
                    "server": client.kind.serverCode,
                ]
            }
        case .infrast:
            parameters = infrastParameters(plan.infrast)
        case .mall:
            if plan.mall.usesCustomSettings {
                parameters = [
                    "visit_friends": plan.mall.visitFriends,
                    "shopping": plan.mall.shopping,
                    "buy_first": plan.mall.buyFirst,
                    "blacklist": plan.mall.blacklist,
                    "force_shopping_if_credit_full": plan.mall.forceShoppingIfCreditFull,
                    "only_buy_discount": plan.mall.onlyBuyDiscount,
                    "reserve_max_credit": plan.mall.reserveMaxCredit,
                    "credit_fight": plan.mall.creditFight,
                    "formation_index": plan.mall.formationIndex,
                ]
            } else {
                parameters = [
                    "visit_friends": true,
                    "shopping": true,
                    "buy_first": ["招聘许可", "龙门币"],
                    "blacklist": ["加急许可", "家具零件"],
                    "force_shopping_if_credit_full": true,
                    "only_buy_discount": false,
                    "reserve_max_credit": false,
                    "credit_fight": false,
                    "formation_index": 0,
                ]
            }
        case .award:
            if plan.award.usesCustomSettings {
                parameters = [
                    "award": plan.award.dailyWeekly,
                    "mail": plan.award.mail,
                    "recruit": plan.award.freeRecruit,
                    "orundum": plan.award.orundum,
                    "mining": plan.award.mining,
                    "specialaccess": plan.award.specialAccess,
                ]
            } else {
                parameters = [
                    "award": true,
                    "mail": false,
                    "recruit": false,
                    "orundum": false,
                    "mining": false,
                    "specialaccess": false,
                ]
            }
        }

        try writeTaskFile(name: taskName(planID: plan.id, clientID: client.id, accountID: account.id, task: task),
                          title: task.title, type: maaTaskType(task), parameters: parameters, client: client)
    }

    private func infrastParameters(_ configuration: InfrastConfiguration) -> [String: Any] {
        let mode = configuration.effectiveMode
        let facilities = configuration.effectiveFacilities
        var result: [String: Any] = ["mode": mode.rawValue, "facility": facilities.map(\.rawValue)]
        guard configuration.usesCustomSettings else {
            result["threshold"] = InfrastConfiguration.maaDefaultThreshold
            result["continue_training"] = true
            return result
        }

        if mode == .customSchedule {
            result["filename"] = configuration.customSchedulePath.trimmingCharacters(in: .whitespacesAndNewlines)
            result["plan_index"] = configuration.customSchedulePlanIndex
        } else if configuration.effectiveDrones != .notUse {
            result["drones"] = configuration.effectiveDrones.rawValue
        }
        if mode != .queueRotation { result["threshold"] = configuration.threshold }
        if facilities.contains(.dorm) {
            if configuration.dormTrust { result["dorm_trust_enabled"] = true }
            if configuration.dormNotStationed { result["dorm_notstationed_enabled"] = true }
        }
        if configuration.replenish, facilities.contains(.manufacturing) { result["replenish"] = true }
        if configuration.continueTraining, facilities.contains(.training) { result["continue_training"] = true }
        if facilities.contains(.reception) {
            result["reception_message_board"] = configuration.receptionMessageBoard
            result["reception_clue_exchange"] = configuration.receptionClueExchange
            result["reception_send_clue"] = configuration.receptionSendClue
        }
        return result
    }

    private func writeTaskFile(name: String, title: String, type: String,
                               parameters: [String: Any], client: ClientConfiguration) throws {
        let payload: [String: Any] = [
            "client_type": client.kind.maaClientType,
            "tasks": [[
                "name": title,
                "type": type,
                "params": parameters,
            ]],
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
        let url = directories.maaConfig
            .appending(path: "tasks")
            .appending(path: "\(name).json")
        try data.write(to: url, options: .atomic)
    }

    private func maaTaskType(_ task: TaskKind) -> String {
        switch task {
        case .fight: "Fight"
        case .recruit: "Recruit"
        case .infrast: "Infrast"
        case .mall: "Mall"
        case .award: "Award"
        }
    }

    private func escaped(_ value: String) -> String {
        value.unicodeScalars.map { scalar in
            switch scalar.value {
            case 0x08: "\\b"
            case 0x09: "\\t"
            case 0x0A: "\\n"
            case 0x0C: "\\f"
            case 0x0D: "\\r"
            case 0x22: "\\\""
            case 0x5C: "\\\\"
            case 0x00...0x1F, 0x7F: String(format: "\\u%04X", scalar.value)
            default: String(scalar)
            }
        }.joined()
    }

    private func removeStaleGeneratedFiles(keeping generated: Set<String>) throws {
        guard let data = try? Data(contentsOf: directories.generatedManifest),
              let previous = try? JSONDecoder().decode([String].self, from: data)
        else { return }
        for relativePath in Set(previous).subtracting(generated) {
            guard relativePath.hasPrefix("profiles/") || relativePath.hasPrefix("tasks/"),
                  !relativePath.contains("..")
            else { continue }
            let url = directories.maaConfig.appending(path: relativePath)
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        }
    }

    private func removeOrphanedTaskFiles(keeping generated: Set<String>) throws {
        let tasksDirectory = directories.maaConfig.appending(path: "tasks")
        let uuid = #"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}"#
        let workflow = "(?:\(uuid)-){2,3}(?:fight|recruit|infrast|mall|award)"
        let pattern = "^(?:\(workflow)|\(uuid)-\(uuid)-startup|\(uuid)-closedown)\\.json$"
        let expression = try NSRegularExpression(pattern: pattern)
        let files = try FileManager.default.contentsOfDirectory(at: tasksDirectory, includingPropertiesForKeys: nil)
        for url in files {
            let name = url.lastPathComponent
            let range = NSRange(name.startIndex..<name.endIndex, in: name)
            guard expression.firstMatch(in: name, range: range) != nil,
                  !generated.contains("tasks/\(name)")
            else { continue }
            try FileManager.default.removeItem(at: url)
        }
    }
}
