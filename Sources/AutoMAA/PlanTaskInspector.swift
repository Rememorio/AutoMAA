import AppKit
import AutoMAAKit
import SwiftUI
import UniformTypeIdentifiers

private enum TaskFormSpacing {
    static let checkbox: CGFloat = 6
    static let field: CGFloat = 8
    static let section: CGFloat = 16
    static let horizontalInset: CGFloat = 24
}

struct PlanTaskInspector: View {
    @EnvironmentObject private var model: AppModel
    @Binding var plan: AutomationPlan
    let task: TaskKind
    let schedule: InfrastSchedulePreview?
    let reloadSchedule: () -> Void
    @State private var useCustomFightStage: Bool?
    @State private var fightStageEditor: FightStageEditorContext?
    @State private var showsMoreFightSettings = false
    @ScaledMetric(relativeTo: .body) private var standardLabelWidth: CGFloat = 70
    @ScaledMetric(relativeTo: .body) private var fightLabelWidth: CGFloat = 104
    private var fieldLabelWidth: CGFloat { task == .fight ? fightLabelWidth : standardLabelWidth }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(task.title).font(.headline).accessibilityAddTraits(.isHeader)
                    if !plan.isEnabled(task) {
                        Text("已停用").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                parameterMode.disabled(model.isWorkflowRunning)
            }
            .padding(.horizontal, TaskFormSpacing.horizontalInset)
            .padding(.top, 14)

            ScrollView {
                VStack(alignment: .leading, spacing: TaskFormSpacing.section) {
                    if model.isWorkflowRunning {
                        Label("运行结束后可修改参数", systemImage: "lock")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    parameters
                }
                .padding(.horizontal, TaskFormSpacing.horizontalInset)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .toggleStyle(.checkbox)
            }
            .id("\(plan.id.uuidString)-\(task.rawValue)")
        }
        .onChange(of: plan.id) { _, _ in
            useCustomFightStage = nil
            showsMoreFightSettings = false
        }
        .sheet(item: $fightStageEditor) { context in
            FightStageEditorSheet(context: context)
        }
    }

    private var parameterMode: some View {
        Picker("\(task.title)参数模式", selection: usesCustomSettings) {
            Text("MAA 推荐参数").tag(false)
            Text("自定义参数").tag(true)
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .fixedSize(horizontal: true, vertical: false)
        .help("切回推荐参数仍保留自定义值")
    }

    @ViewBuilder
    private var parameters: some View {
        if usesCustomSettings.wrappedValue {
            switch task {
            case .fight: fightParameters
            case .recruit: recruitParameters.disabled(model.isWorkflowRunning)
            case .infrast: infrastParameters.disabled(model.isWorkflowRunning)
            case .mall: mallParameters.disabled(model.isWorkflowRunning)
            case .award: awardParameters.disabled(model.isWorkflowRunning)
            }
        } else {
            Text(recommendedSummary)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if task == .fight {
            weeklyAnnihilation.disabled(model.isWorkflowRunning)
            accountStageSettings
        }
    }

    private var fightParameters: some View {
        VStack(alignment: .leading, spacing: TaskFormSpacing.section) {
            PlanFormSection("常规作战") {
                menuField("关卡策略", selection: fightStageStrategy) {
                    ForEach(FightStageStrategy.allCases) { strategy in
                        Text(strategy.title).tag(strategy)
                    }
                }
                .help(plan.fight.stageStrategy.detail)
                if let stageStrategyHint { parameterHint(stageStrategyHint) }
                if plan.fight.stageStrategy == .fixed {
                    if customFightStage.wrappedValue {
                        fieldRow("关卡") {
                            TextField("如 1-7 或活动关卡", text: $plan.fight.stage)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: FormWidth.stage)
                                .accessibilityLabel("固定关卡")
                        }
                    } else {
                        menuField("关卡", selection: $plan.fight.stage) {
                            if FightStagePreset(rawValue: plan.fight.stage) == nil {
                                Text("自定义：\(plan.fight.stage)").tag(plan.fight.stage)
                            }
                            ForEach(FightStagePreset.allCases.filter { $0 != .currentOrLast }) { preset in
                                Text(preset.title).tag(preset.rawValue)
                            }
                        }
                    }
                    Toggle("手动输入关卡名", isOn: customFightStage)
                    if plan.fight.stage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        parameterHint("填写要执行的固定关卡。", warning: true)
                    }
                }
                optionalStepper("吃理智药", field: .medicine, value: $plan.fight.medicine, defaultValue: 999, range: 0...999, unit: "瓶")
                optionalStepper("吃源石", field: .stone, value: $plan.fight.stone, defaultValue: 0, range: 0...99, unit: "颗")
                optionalStepper("指定次数", field: .times, value: $plan.fight.times, defaultValue: 5, range: 1...9_999, unit: "次")
                parameterHint("次数、理智药和源石都按每个账号单独计算。")
                menuField("连战次数", selection: $plan.fight.series) {
                    Text("MAA 默认（1 次）").tag(Int?.none)
                    Text("保持游戏连战次数").tag(Int?.some(-1))
                    Text("自动").tag(Int?.some(0))
                    ForEach(1...10, id: \.self) { value in
                        Text("\(value) 次").tag(Int?.some(value))
                    }
                }
            }
            .disabled(model.isWorkflowRunning)

            DisclosureGroup(isExpanded: $showsMoreFightSettings) {
                VStack(alignment: .leading, spacing: TaskFormSpacing.field) {
                    fieldRow("备用关卡") {
                        TextField("可选，留空关闭", text: $plan.fight.fallbackStage)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: FormWidth.stage)
                            .accessibilityLabel("备用关卡，留空关闭")
                            .help(fallbackExplanation)
                    }
                    if !plan.fight.fallbackStage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        parameterHint(fallbackExplanation)
                    }
                    optionalStepper("吃临期理智药", field: .medicineExpireDays, value: $plan.fight.medicineExpireDays, defaultValue: 2, range: 1...365, unit: "天内")
                    if plan.fight.medicineExpireDays != nil {
                        parameterHint("临期药不占上面的理智药数量。")
                    }
                    if (plan.fight.stone ?? 0) > 0 {
                        Toggle("博朗台碎石模式", isOn: $plan.fight.drGrandet)
                    }
                }
                .disabled(model.isWorkflowRunning)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("更多作战设置")
                    if !showsMoreFightSettings, let summary = plan.fight.advancedOptionsSummary {
                        Text(summary).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private var weeklyAnnihilation: some View {
        VStack(alignment: .leading, spacing: TaskFormSpacing.field) {
            Toggle("每周优先剿灭", isOn: $plan.fight.weeklyAnnihilation.enabled)
            if plan.fight.weeklyAnnihilation.enabled {
                menuField("本周开始日", selection: $plan.fight.weeklyAnnihilation.startDay) {
                    ForEach(ScheduleWeekday.allCases) { day in Text(day.title).tag(day) }
                }
                parameterHint("剿灭只用自然理智。每个账号按所在服务器结算，每周进度在各方案间共享。")
            }
        }
    }

    private var recruitParameters: some View {
        VStack(alignment: .leading, spacing: TaskFormSpacing.section) {
            PlanFormSection("招募安排") {
                Stepper("每次执行时最大招募次数：\(plan.recruit.times)", value: $plan.recruit.times, in: 0...12)
                    .fixedSize(horizontal: true, vertical: false)
                if plan.recruit.times == 0 {
                    parameterHint("只领已招到的干员。")
                } else {
                    Toggle("自动刷新3星Tags", isOn: $plan.recruit.refresh)
                    Toggle("自动使用加急许可", isOn: $plan.recruit.expedite)
                }
            }
            if plan.recruit.times > 0 {
                PlanFormSection("自动确认星级") {
                    HStack(spacing: 12) {
                        Toggle("3 星", isOn: $plan.recruit.autoConfirm3)
                        Toggle("4 星", isOn: $plan.recruit.autoConfirm4)
                        Toggle("5 星", isOn: $plan.recruit.autoConfirm5)
                        Toggle("6 星", isOn: $plan.recruit.autoConfirm6)
                    }
                    .toggleStyle(.checkbox)
                    if plan.recruit.autoConfirm6 {
                        parameterHint("遇到「高级资深干员」时会自动确认招募。")
                    }
                }
                PlanFormSection("招募标签") {
                    menuField("额外标签", selection: $plan.recruit.extraTagsMode) {
                        ForEach(RecruitExtraTagsMode.allCases) { mode in Text(mode.title).tag(mode) }
                    }
                    listField("三星首选标签", prompt: "可留空", values: $plan.recruit.firstTags)
                    listField("遇到这些标签时跳过", prompt: "例如 支援机械", values: $plan.recruit.preserveTags)
                }
            }
        }
    }

    private var infrastParameters: some View {
        let config = plan.infrast
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: TaskFormSpacing.field) {
                menuField("基建模式", selection: $plan.infrast.mode) {
                    ForEach([InfrastMode.fullShift, .queueRotation, .customSchedule]) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .help(config.mode.detail)
                if config.mode == .queueRotation { parameterHint(config.mode.detail) }
                if config.mode == .customSchedule {
                    scheduleFields
                } else if config.availableDrones.count > 1 {
                    menuField("无人机用途", selection: Binding(get: { config.effectiveDrones }, set: { plan.infrast.drones = $0 })) {
                        ForEach(config.availableDrones) { usage in Text(usage.title).tag(usage) }
                    }
                }
            }
            Divider()
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 18) {
                    facilitySettings.frame(minWidth: facilityColumnWidth, maxWidth: facilityColumnMaxWidth, alignment: .leading)
                    infrastPreferences
                        .frame(minWidth: preferenceColumnWidth, maxWidth: FormWidth.quantityRow, alignment: .leading)
                        .layoutPriority(1)
                }
                VStack(alignment: .leading, spacing: TaskFormSpacing.section) {
                    facilitySettings
                    infrastPreferences
                }
            }
        }
    }

    @ScaledMetric(relativeTo: .body) private var facilityColumnWidth: CGFloat = 125
    @ScaledMetric(relativeTo: .body) private var facilityColumnMaxWidth: CGFloat = 208
    @ScaledMetric(relativeTo: .body) private var preferenceColumnWidth: CGFloat = 186

    private var facilitySettings: some View {
        VStack(alignment: .leading, spacing: 6) {
            InfrastFacilityList(config: $plan.infrast)
            if plan.infrast.mode == .fullShift && plan.infrast.facilities.isEmpty {
                parameterHint("请选择至少一个换班设施。", warning: true)
            }
        }
    }

    private var infrastPreferences: some View {
        let config = plan.infrast
        let facilities = config.effectiveFacilities
        return VStack(alignment: .leading, spacing: TaskFormSpacing.section) {
            if config.mode != .queueRotation {
                let hint = config.mode == .customSchedule
                    ? "排班表挑选候补干员、编组或自动补位时，会参考这个心情值。"
                    : "常规换班时，心情低于阈值的在岗干员会被换下来休息。"
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(InfrastConfiguration.workMoodThresholdTitle).font(.subheadline.weight(.medium))
                        Spacer(minLength: 4)
                        Text(config.threshold, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                    }
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                    Slider(value: moodThreshold, in: 0...1)
                        .accessibilityLabel(InfrastConfiguration.workMoodThresholdTitle)
                        .accessibilityHint(hint)
                        .accessibilityValue(config.threshold.formatted(.percent.precision(.fractionLength(0))))
                        .accessibilityAdjustableAction { direction in
                            switch direction {
                            case .increment: moodThreshold.wrappedValue += 0.01
                            case .decrement: moodThreshold.wrappedValue -= 0.01
                            @unknown default: break
                            }
                        }
                }
                .frame(maxWidth: FormWidth.quantityRow, alignment: .leading)
                .help(hint)
            }
            if facilities.contains(.dorm) {
                PlanFormSection("宿舍", spacing: TaskFormSpacing.checkbox) {
                    Toggle("宿舍空余位置蹭信赖", isOn: $plan.infrast.dormTrust)
                    Toggle("不将已进驻的干员放入宿舍", isOn: $plan.infrast.dormNotStationed)
                }
            }
            if facilities.contains(.reception) {
                PlanFormSection("会客室", spacing: TaskFormSpacing.checkbox) {
                    Toggle("会客室信息板收取信用", isOn: $plan.infrast.receptionMessageBoard)
                    Toggle("进行线索交流", isOn: $plan.infrast.receptionClueExchange)
                    Toggle("赠送线索", isOn: $plan.infrast.receptionSendClue)
                }
            }
            if facilities.contains(.manufacturing) || facilities.contains(.training) {
                VStack(alignment: .leading, spacing: TaskFormSpacing.checkbox) {
                    if facilities.contains(.manufacturing) {
                        Toggle("源石碎片自动补货", isOn: $plan.infrast.replenish)
                    }
                    if facilities.contains(.training) {
                        Toggle("训练完成后继续尝试专精当前技能", isOn: $plan.infrast.continueTraining)
                    }
                }
            }
        }
    }

    private var moodThreshold: Binding<Double> {
        Binding(get: { plan.infrast.threshold }, set: { value in
            plan.infrast.threshold = min(100, max(0, (value * 100).rounded())) / 100
        })
    }

    @ViewBuilder
    private var scheduleFields: some View {
        let path = plan.infrast.customSchedulePath.trimmingCharacters(in: .whitespacesAndNewlines)
        fieldRow("排班文件") {
            if !path.isEmpty {
                Text(URL(filePath: path, directoryHint: .notDirectory).lastPathComponent)
                    .lineLimit(1).truncationMode(.middle).help(path)
            }
            ActionTextButton(title: path.isEmpty ? "选择文件…" : "更换…", symbol: "folder", help: "选择 MAA 排班文件") {
                chooseInfrastSchedule()
            }
        }
        if let catalog = schedule?.catalog {
            let selected = plan.infrast.customSchedulePlanIndex
            menuField("班次", selection: $plan.infrast.customSchedulePlanIndex) {
                if catalog.name(at: selected) == nil { Text("请重选班次").tag(selected).disabled(true) }
                ForEach(catalog.shifts.indices, id: \.self) { index in
                    Text(catalog.shifts[index]).tag(index)
                }
            }
            if case .failure(let error) = Result(catching: { try catalog.validate(shiftAt: selected) }) {
                parameterHint(error.localizedDescription, warning: true)
            }
        } else if let message = schedule?.errorMessage {
            HStack(spacing: 8) {
                parameterHint(message, warning: true)
                ActionTextButton(title: "重新读取", symbol: "arrow.clockwise", action: reloadSchedule)
            }
        } else if !path.isEmpty {
            parameterHint("正在读取班次…")
        }
    }

    private var mallParameters: some View {
        VStack(alignment: .leading, spacing: TaskFormSpacing.section) {
            PlanFormSection("好友与商店") {
                Toggle("访问好友基建", isOn: $plan.mall.visitFriends)
                Toggle("信用购物", isOn: $plan.mall.shopping)
                if plan.mall.shopping {
                    Toggle("信用溢出时无视黑名单", isOn: $plan.mall.forceShoppingIfCreditFull)
                    Toggle("只购买折扣物品", isOn: $plan.mall.onlyBuyDiscount)
                    Toggle("信用点不溢出后停止购买", isOn: $plan.mall.reserveMaxCredit)
                        .help("普通购物时，剩余信用点不超过 300 就停止购买。")
                    if plan.mall.onlyBuyDiscount || plan.mall.reserveMaxCredit {
                        parameterHint("优先购买的商品不受折扣和剩余信用限制。")
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 175), spacing: 12, alignment: .top)], spacing: TaskFormSpacing.field) {
                        ShoppingItemList(title: "优先购买", values: $plan.mall.buyFirst)
                        ShoppingItemList(title: "黑名单", values: $plan.mall.blacklist)
                    }
                    .frame(maxWidth: 520, alignment: .leading)
                }
            }
            PlanFormSection("信用作战") {
                Toggle("借助战赚信用", isOn: $plan.mall.creditFight)
                if plan.mall.creditFight {
                    menuField("编队栏位", selection: $plan.mall.formationIndex) {
                        Text("当前编队").tag(0)
                        ForEach(1...4, id: \.self) { Text("编队 \($0)").tag($0) }
                    }
                    parameterHint("借用助战通关 OF-1，第二天可多领信用。需先解锁该关。")
                }
            }
        }
    }

    private var awardParameters: some View {
        VStack(alignment: .leading, spacing: TaskFormSpacing.checkbox) {
            Toggle("领取每日/每周任务奖励", isOn: $plan.award.dailyWeekly)
            Toggle("领取所有邮件奖励", isOn: $plan.award.mail)
            Toggle("进行每日免费单抽", isOn: $plan.award.freeRecruit)
            Toggle("领取幸运墙合成玉奖励", isOn: $plan.award.orundum)
            Toggle("领取限时开采许可合成玉奖励", isOn: $plan.award.mining)
            Toggle("领取周年庆赠送月卡奖励", isOn: $plan.award.specialAccess)
        }
    }

    @ViewBuilder
    private var accountStageSettings: some View {
        if showsRecoveryStage {
            let targets = accountStageTargets
            if !targets.isEmpty {
                DisclosureGroup("各账号的常规关卡") {
                    VStack(alignment: .leading, spacing: TaskFormSpacing.field) {
                        ForEach(targets) { target in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(target.label).font(.callout.weight(.medium))
                                    Text(target.stage ?? "未设置").font(.caption).foregroundStyle(.secondary)
                                }
                                .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                                ActionTextButton(title: "设置关卡…", symbol: "pencil",
                                                 help: "编辑\(target.label)的常规关卡") {
                                    fightStageEditor = target
                                }
                                .disabled(model.isWorkflowRunning)
                            }
                        }
                    }
                }
            }
        }
    }

    private var accountStageTargets: [FightStageEditorContext] {
        model.configuration.clients.filter(\.enabled).flatMap { client in
            client.accounts.filter(plan.includes).map { account in
                FightStageEditorContext(
                    clientID: client.id,
                    accountID: account.id,
                    label: "\(client.displayName) / \(account.displayName)",
                    stage: model.fightStageMemory.stage(clientID: client.id, accountID: account.id)
                )
            }
        }
    }

    private var showsRecoveryStage: Bool {
        plan.fight.weeklyAnnihilation.enabled
            ? !plan.fight.usesCustomSettings || plan.fight.stageStrategy != .fixed
            : plan.fight.usesCustomSettings && plan.fight.stageStrategy == .rememberedRegular
    }

    private var stageStrategyHint: String? {
        if plan.fight.weeklyAnnihilation.enabled, plan.fight.stageStrategy != .fixed {
            return "识别并记住常规目标，剿灭结束后恢复。"
        }
        switch plan.fight.stageStrategy {
        case .gameCurrentOrLast: return "游戏停在剿灭关卡时，本次也可能进入剿灭。"
        case .rememberedRegular: return "优先游戏中的常规关卡；无法识别或遇到剿灭时使用记录目标。"
        case .fixed: return nil
        }
    }

    private var fallbackExplanation: String {
        "无常规目标或开战前选关失败时使用，沿用剩余额度。"
    }

    private var usesCustomSettings: Binding<Bool> {
        switch task {
        case .fight: $plan.fight.usesCustomSettings
        case .recruit: $plan.recruit.usesCustomSettings
        case .infrast: $plan.infrast.usesCustomSettings
        case .mall: $plan.mall.usesCustomSettings
        case .award: $plan.award.usesCustomSettings
        }
    }

    private var customFightStage: Binding<Bool> {
        Binding {
            useCustomFightStage ?? (FightStagePreset(rawValue: plan.fight.stage) == nil)
        } set: { useCustomFightStage = $0 }
    }

    private var fightStageStrategy: Binding<FightStageStrategy> {
        Binding {
            plan.fight.stageStrategy
        } set: { strategy in
            plan.fight.stageStrategy = strategy
            if strategy == .fixed, plan.fight.stage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                plan.fight.stage = FightStagePreset.oneSeven.rawValue
            }
        }
    }

    private func chooseInfrastSchedule() {
        guard !model.isWorkflowRunning else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.json]
        if !plan.infrast.customSchedulePath.isEmpty {
            panel.directoryURL = URL(filePath: plan.infrast.customSchedulePath).deletingLastPathComponent()
        }
        let planID = plan.id
        if panel.runModal() == .OK, let url = panel.url, !model.isWorkflowRunning,
           plan.id == planID, plan.infrast.effectiveMode == .customSchedule {
            if plan.infrast.customSchedulePath == url.path {
                reloadSchedule()
            } else {
                plan.infrast.customSchedulePath = url.path
                plan.infrast.customSchedulePlanIndex = 0
            }
        }
    }

    private func optionalStepper(
        _ title: String,
        field: FightOptionalParameter,
        value: Binding<Int?>,
        defaultValue: Int,
        range: ClosedRange<Int>,
        unit: String
    ) -> some View {
        let memory = PlanOptionalParameterMemory.shared
        let isEnabled = Binding {
            value.wrappedValue != nil
        } set: { enabled in
            guard !model.isWorkflowRunning else { return }
            if enabled {
                value.wrappedValue = value.wrappedValue ?? memory.value(planID: plan.id, field: field) ?? defaultValue
            } else {
                if let current = value.wrappedValue { memory.remember(current, planID: plan.id, field: field) }
                value.wrappedValue = nil
            }
        }
        let number = Binding {
            value.wrappedValue ?? memory.value(planID: plan.id, field: field) ?? defaultValue
        } set: { current in
            guard !model.isWorkflowRunning else { return }
            memory.remember(current, planID: plan.id, field: field)
            value.wrappedValue = current
        }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Toggle(title, isOn: isEnabled)
                    .toggleStyle(.checkbox)
                    .frame(width: fieldLabelWidth, alignment: .leading)
                if value.wrappedValue != nil {
                    TextField(title, value: number, format: .number.grouping(.never))
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 58)
                        .accessibilityLabel(title)
                    Text(unit).font(.caption).foregroundStyle(.secondary)
                        .frame(width: 24, alignment: .leading)
                    Stepper(title, value: number, in: range)
                        .labelsHidden()
                        .fixedSize()
                        .accessibilityLabel("调整\(title)")
                        .accessibilityValue("\(number.wrappedValue) \(unit)")
                }
            }
            .frame(maxWidth: FormWidth.quantityRow, minHeight: 24, alignment: .leading)
            if let current = value.wrappedValue,
               current < range.lowerBound || (field == .medicineExpireDays && current > range.upperBound) {
                parameterHint(field == .medicineExpireDays
                    ? "到期天数需要在 1 到 365 之间。"
                    : "请输入不小于 \(range.lowerBound) 的整数。", warning: true)
            }
        }
    }

    private func listField(_ title: String, prompt: String, values: Binding<[String]>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.callout)
            DelimitedListField(title, prompt: prompt, values: values)
                .frame(maxWidth: FormWidth.list, alignment: .leading)
        }
    }

    private func fieldRow(_ title: String, @ViewBuilder control: () -> some View) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: fieldLabelWidth, alignment: .leading)
                .accessibilityHidden(true)
            control()
        }
    }

    private func menuField<Value: Hashable>(
        _ title: String, selection: Binding<Value>, @ViewBuilder options: () -> some View
    ) -> some View {
        let picker = Picker(title, selection: selection, content: options)
            .pickerStyle(.menu)
            .labelsHidden()
        return fieldRow(title) {
            ViewThatFits(in: .horizontal) {
                picker.fixedSize()
                picker
            }
        }
    }

    private func parameterHint(_ text: String, warning: Bool = false) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(warning ? Color.orange : .secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var recommendedSummary: String {
        switch task {
        case .fight: plan.fight.weeklyAnnihilation.enabled
            ? "先打剿灭，再打常规关卡。只用自然理智。"
            : "沿用游戏当前或上次的关卡，只用自然理智。"
        case .recruit: "最多招募 4 次。自动确认 3、4、5 星，保留支援机械，不用加急许可。"
        case .infrast: "\(InfrastMode.fullShift.title)，\(InfrastConfiguration.workMoodThresholdTitle) \(InfrastConfiguration.maaDefaultThreshold.formatted(.percent))。不使用无人机，处理会客室并尝试继续专精当前技能。"
        case .mall: "访问好友，优先购买招聘许可和龙门币。信用将溢出时，也可购买平时跳过的加急许可和家具零件。"
        case .award: "领取每日/每周任务奖励。"
        }
    }
}

extension FightConfiguration {
    var advancedOptionsSummary: String? {
        guard usesCustomSettings else { return nil }
        var values: [String] = []
        if let medicineExpireDays { values.append("用 \(medicineExpireDays) 天内到期的理智药") }
        if drGrandet, (stone ?? 0) > 0 { values.append("博朗台碎石") }
        let fallback = fallbackStage.trimmingCharacters(in: .whitespacesAndNewlines)
        if !fallback.isEmpty { values.append("备用关卡 \(fallback)") }
        return values.isEmpty ? nil : values.joined(separator: " · ")
    }
}

struct PlanFormSection<Content: View>: View {
    let title: String
    let spacing: CGFloat
    @ViewBuilder let content: Content

    init(_ title: String, spacing: CGFloat = TaskFormSpacing.field, @ViewBuilder content: () -> Content) {
        self.title = title
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

enum FightOptionalParameter: Hashable {
    case medicine, medicineExpireDays, stone, times
}

@MainActor
final class PlanOptionalParameterMemory {
    static let shared = PlanOptionalParameterMemory()
    private var values: [UUID: [FightOptionalParameter: Int]] = [:]

    func value(planID: UUID, field: FightOptionalParameter) -> Int? {
        values[planID]?[field]
    }

    func remember(_ value: Int, planID: UUID, field: FightOptionalParameter) {
        values[planID, default: [:]][field] = value
    }
}

struct FightStageEditorContext: Identifiable {
    let clientID: UUID
    let accountID: UUID
    let label: String
    let stage: String?

    var id: String { "\(clientID.uuidString)-\(accountID.uuidString)" }
}

struct FightStageEditorSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @FocusState private var fieldFocused: Bool
    @State private var stage: String
    @State private var saveError: String?
    let context: FightStageEditorContext
    init(context: FightStageEditorContext) {
        self.context = context
        _stage = State(initialValue: context.stage ?? "")
    }

    private var normalizedStage: String? { FightStagePolicy.regularStage(from: stage, times: 1) }

    var body: some View {
        VStack(spacing: 0) {
            Text("设置常规目标").font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24).padding(.top, 24).padding(.bottom, 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(context.label).font(.callout).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Text("关卡")
                        TextField("如 1-7 或 PR-A-1", text: $stage)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: FormWidth.stage)
                            .focused($fieldFocused)
                            .accessibilityLabel("常规目标关卡")
                            .disabled(model.isWorkflowRunning)
                    }
                    Text("选择 MAA 可进入的已解锁常规关卡。游戏内的新常规目标优先。")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !stage.isEmpty, normalizedStage == nil {
                        Text(FightStagePolicy.regularStageHint)
                            .font(.caption).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let saveError {
                        Label(saveError, systemImage: "exclamationmark.circle")
                            .font(.caption).foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if model.isWorkflowRunning {
                        Text("运行结束后可保存").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24).padding(.bottom, 20)
            }
            Divider()
            HStack(spacing: 12) {
                Spacer()
                Button { dismiss() } label: {
                    Text("取消").frame(minWidth: 56)
                }
                .keyboardShortcut(.cancelAction)
                Button {
                    guard let normalizedStage else { return }
                    guard !model.isWorkflowRunning else {
                        saveError = "运行结束后可保存。"
                        return
                    }
                    saveError = model.saveFightRecoveryStage(normalizedStage, clientID: context.clientID, accountID: context.accountID)
                    if saveError == nil { dismiss() }
                } label: {
                    Text("保存").frame(minWidth: 56)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent).tint(.maaAction)
                .disabled(model.isWorkflowRunning || normalizedStage == nil)
            }
            .padding(.horizontal, 24).padding(.vertical, 16)
        }
        .frame(width: 440, height: 320)
        .focusedSceneValue(\.workspaceActive, false)
        .onChange(of: stage) { _, _ in saveError = nil }
        .onAppear { fieldFocused = true }
    }
}
