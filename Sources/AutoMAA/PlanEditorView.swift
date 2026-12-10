import AutoMAAKit
import SwiftUI

struct PlanWorkspaceSelection: Equatable {
    private(set) var task: TaskKind

    init(plan: AutomationPlan) {
        task = plan.enabledTasks.first ?? plan.stepOrder.first ?? .fight
    }

    mutating func showSettings(for task: TaskKind) {
        self.task = task
    }
}

struct PlanEditorView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var plan: AutomationPlan
    @State private var showsRename = false
    @State private var confirmsDelete = false
    private var currentSchedule: InfrastSchedulePreview? {
        guard let file = plan.infrast.customScheduleFile else { return nil }
        return model.schedulePreviews[file]
    }

    private var selection: PlanWorkspaceSelection {
        get { model.planWorkspaceSelections[plan.id] ?? .init(plan: plan) }
        nonmutating set { model.planWorkspaceSelections[plan.id] = newValue }
    }

    var body: some View {
        let statuses = model.taskStatuses(for: plan)
        let progress = model.continuation(for: plan.id)
        return WorkspaceColumns {
            taskList(statuses, progress: progress)
        } detail: {
            PlanTaskInspector(plan: $plan, task: selection.task, schedule: currentSchedule,
                              reloadSchedule: model.reloadSchedulePreviews)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .workspaceToolbar(for: .plan(plan.id), title: plan.displayName, actions: toolbarActions)
        .onChange(of: plan.id, initial: true) { _, _ in
            showsRename = false
            confirmsDelete = false
            if model.planWorkspaceSelections[plan.id] == nil { selection = .init(plan: plan) }
        }
        .sheet(isPresented: $showsRename) {
            PlanRenameSheet(name: plan.name) { name in
                guard !model.isWorkflowRunning else { return false }
                plan.name = name
                return true
            }
        }
        .confirmationDialog("删除「\(plan.displayName)」？", isPresented: $confirmsDelete) {
            Button("删除方案", role: .destructive) {
                guard !model.isWorkflowRunning else { return }
                model.deletePlan(plan.id)
            }
        } message: {
            Text("账号和客户端会保留，对应的系统定时任务会一并移除。")
        }
    }

    private var toolbarActions: [WorkspaceToolbarAction] {
        let hasLog = isCurrentPlanRunning || model.activityEntries.contains { $0.planID == plan.id && !$0.isManualFightDecision }
        return [
            .init(id: "plan.arrangement", title: "执行安排 · 设置账号、定时与运行策略", symbol: "calendar.badge.clock",
                  handler: { model.showArrangement(for: plan.id) }),
            .init(id: "plan.more", title: "方案操作", symbol: "ellipsis", menu: [
                .action(isCurrentPlanRunning ? "查看实时日志" : "查看上次运行日志", isEnabled: hasLog) {
                    model.showPlanLog(for: plan.id)
                },
                .separator,
                .action("重命名方案…", isEnabled: !model.isWorkflowRunning) { showsRename = true },
                .action("复制方案", isEnabled: !model.isWorkflowRunning) {
                    guard !model.isWorkflowRunning else { return }
                    model.duplicatePlan(plan.id)
                },
                .separator,
                .action("删除方案…", isEnabled: !model.isWorkflowRunning) { confirmsDelete = true }
            ])
        ]
    }

    private func taskList(_ statuses: PlanTaskStatusSnapshot, progress: PlanContinuation) -> some View {
        let pendingTasks = Set(progress.taskStepsNeedingAttention.map(\.task))
        let canReorder = !model.isWorkflowRunning && statuses.taskOrder == plan.stepOrder
        return VStack(spacing: 0) {
            taskListHeader

            List(selection: taskSelection) {
                ForEach(statuses.taskOrder) { task in
                    let needsRetry = !isCurrentPlanRunning && progress.hasPendingWork && pendingTasks.contains(task)
                    let status = statuses.status(for: task, hasPendingIssue: needsRetry)
                    taskRow(task, status: status, accounts: statuses.accounts(for: task))
                        .tag(task)
                        .moveDisabled(!canReorder)
                        .contextMenu { taskMenu(task, status: status, canReorder: canReorder) }
                }
                .onMove { source, destination in
                    guard !model.isWorkflowRunning, plan.stepOrder == statuses.taskOrder else { return }
                    plan.stepOrder.move(fromOffsets: source, toOffset: destination)
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .accessibilityLabel("执行顺序")
            .accessibilityHint("可在任务菜单中上移或下移")
        }
    }

    private func taskRow(_ task: TaskKind, status: PlanTaskStatus, accounts: [PlanTaskStatusSnapshot.Account]) -> some View {
        let summary = plan.summary(for: task, scheduleShiftName: currentSchedule?.catalog?.name(at: plan.infrast.customSchedulePlanIndex))
        let completed = accounts.filter { $0.status == .success }.count
        let statusDescription = status == .partial ? "\(accounts.count) 个账号中已有 \(completed) 个完成" : status.description
        return HStack(spacing: 8) {
            Toggle("启用\(task.title)", isOn: enabledBinding(for: task))
                .labelsHidden().toggleStyle(.checkbox)
                .frame(width: 18)
                .disabled(model.isWorkflowRunning)
            VStack(alignment: .leading, spacing: 4) {
                Text(task.title).font(.headline)
                    .foregroundStyle(plan.isEnabled(task) ? .primary : .secondary)
                Text(summary).font(.subheadline).foregroundStyle(.secondary).help(summary)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            if status != .none {
                Button {
                    model.showTaskLog(for: plan.id, task: task)
                } label: {
                    PlanTaskFeedback(status: status, completed: completed, total: accounts.count)
                        .frame(minWidth: 26, minHeight: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("查看\(task.title)日志")
                .accessibilityValue(statusDescription)
                .help("\(statusDescription) · 查看日志")
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityActions {
            if status != .none {
                Button("查看\(task.title)日志") { model.showTaskLog(for: plan.id, task: task) }
            }
        }
    }

    @ViewBuilder
    private func taskMenu(_ task: TaskKind, status: PlanTaskStatus, canReorder: Bool) -> some View {
        Button(model.isWorkflowRunning ? "查看参数" : "编辑参数") {
            selection.showSettings(for: task)
        }
        if status != .none && status != .running {
            Button("查看各账号结果") { model.showTaskRecord(for: plan.id, task: task) }
        }
        Button(plan.isEnabled(task) ? "停用任务" : "启用任务") {
            enabledBinding(for: task).wrappedValue.toggle()
        }
        .disabled(model.isWorkflowRunning)
        Divider()
        Button("上移") { move(task, by: -1) }
            .disabled(!canReorder || plan.stepOrder.first == task)
        Button("下移") { move(task, by: 1) }
            .disabled(!canReorder || plan.stepOrder.last == task)
    }

    @ViewBuilder
    private var taskListHeader: some View {
        let scope = PlanAccountScope(plan: plan, clients: model.configuration.clients)
        let schedule = plan.schedule.arrangementSummary(isCurrent: model.isPlanScheduleCurrent(plan),
                                                       isInstalled: model.installedPlanIDs.contains(plan.id),
                                                       isSynchronizing: model.isSynchronizingSchedules)
        let summary = scope.taskListSummary(schedule: schedule)
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(summary).foregroundStyle(.secondary).monospacedDigit()
                .lineLimit(2).fixedSize(horizontal: false, vertical: true).help(summary)
            Spacer(minLength: 0)
            if model.planRunState(planID: plan.id) == .configurationIncomplete {
                ActionTextButton(title: "检查配置", symbol: "exclamationmark.circle", tint: .orange) {
                    model.readinessRequest = PlanReadinessRequest(id: plan.id)
                }
                .fixedSize()
            }
        }
        .font(.caption)
        .padding(.horizontal, 14).padding(.vertical, 6)
        Divider()
    }

    private var isCurrentPlanRunning: Bool {
        model.isWorkflowRunning && model.activePlanID == plan.id
    }

    private var taskSelection: Binding<TaskKind?> {
        Binding(get: { selection.task }, set: { task in
            guard let task, task != selection.task else { return }
            selection.showSettings(for: task)
        })
    }

    private func move(_ task: TaskKind, by offset: Int) {
        guard !model.isWorkflowRunning,
              let index = plan.stepOrder.firstIndex(of: task),
              plan.stepOrder.indices.contains(index + offset)
        else { return }
        plan.stepOrder.swapAt(index, index + offset)
        taskSelection.wrappedValue = task
    }

    private func enabledBinding(for task: TaskKind) -> Binding<Bool> {
        Binding {
            plan.isEnabled(task)
        } set: { enabled in
            guard !model.isWorkflowRunning else { return }
            switch task {
            case .fight: plan.fight.enabled = enabled
            case .recruit: plan.recruit.enabled = enabled
            case .infrast: plan.infrast.enabled = enabled
            case .mall: plan.mall.enabled = enabled
            case .award: plan.award.enabled = enabled
            }
        }
    }
}

extension PlanSchedule {
    func arrangementSummary(isCurrent: Bool, isInstalled: Bool, isSynchronizing: Bool) -> String? {
        if enabled && isCurrent {
            return rules.count > 1 ? "定时 \(rules.count) 个时段" : PlanScheduleFormatter.summary(self)
        }
        guard enabled || isInstalled else { return nil }
        return isSynchronizing ? "定时同步中" : "定时需检查"
    }
}

private struct PlanTaskFeedback: View {
    let status: PlanTaskStatus
    let completed: Int
    let total: Int

    var body: some View {
        Group {
            switch status {
            case .none: Color.clear
            case .running: ProgressView().controlSize(.small)
            case .success: ActivityOutcomeIcon(outcome: .completed)
            case .partial: Text("\(completed)/\(total)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            case .skipped: Image(systemName: "minus.circle").foregroundStyle(.secondary)
            case .failure: ActivityOutcomeIcon(outcome: .failed)
            case .cancelled: ActivityOutcomeIcon(outcome: .cancelled)
            case .attention: ActivityOutcomeIcon(outcome: .awaitingReview)
            }
        }
        .font(.system(size: 14))
        .accessibilityHidden(true)
    }

}

private extension PlanTaskStatus {
    var description: String {
        switch self {
        case .none: ""
        case .running: "正在执行当前账号的任务"
        case .success: "所有目标账号均已完成"
        case .partial: "部分账号已完成"
        case .skipped: "有账号已跳过或无需执行"
        case .failure: "有账号执行失败"
        case .cancelled: "上次已停止"
        case .attention: "有账号需要留意"
        }
    }
}

private struct PlanRenameSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State var name: String
    @FocusState private var isFocused: Bool
    let onSave: (String) -> Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("重命名方案").font(.headline)
            TextField("方案名称", text: $name)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: FormWidth.shortText)
                .focused($isFocused)
                .disabled(model.isWorkflowRunning)
            if model.isWorkflowRunning {
                Text("运行结束后可保存").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            HStack(spacing: 12) {
                Spacer()
                Button { dismiss() } label: {
                    Text("取消").frame(minWidth: 56)
                }
                .keyboardShortcut(.cancelAction)
                Button {
                    if onSave(name.trimmingCharacters(in: .whitespacesAndNewlines)) { dismiss() }
                } label: {
                    Text("保存").frame(minWidth: 56)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent).tint(.maaAction)
                .disabled(model.isWorkflowRunning || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 380, height: 180, alignment: .topLeading)
        .focusedSceneValue(\.workspaceActive, false)
        .onAppear { isFocused = true }
    }
}
