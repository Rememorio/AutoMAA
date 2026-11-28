import AutoMAAKit
import SwiftUI

struct FightRetryReview: Equatable {
    let planID: UUID
    let roundID: UUID
    let items: [FightRecoveryItem]
}

enum FightRecoveryDestination: Identifiable {
    case supplement(FightRetryReview)
    case review(FightRecoveryItem)
    case stage(FightStageEditorContext)

    var id: String {
        switch self {
        case let .supplement(request): "supplement/\(request.roundID)"
        case let .review(item): "review/\(item.id)"
        case let .stage(context): "stage/\(context.id)"
        }
    }
}

extension FightRecoveryItem {
    var reviewsWeekly: Bool {
        result.reason == .navigationUnavailable || result.kind == .annihilation
            || FightStagePolicy.isAnnihilation(result.stage ?? "")
    }

    var reviewTitle: String {
        if reviewsWeekly { return "核实本周剿灭" }
        return result.status == .failed ? "处理作战" : "核实作战结果"
    }

    func usesAccountStageEditor(in fight: FightConfiguration?) -> Bool {
        result.reason == .missingRegularTarget && !(fight?.usesCustomSettings == true && fight?.stageStrategy == .fixed)
    }

    func actionTitle(in fight: FightConfiguration?) -> String {
        if result.reason == .missingRegularTarget {
            return usesAccountStageEditor(in: fight) ? "设置常规目标" : "调整固定关卡"
        }
        return reviewTitle
    }

    var fightSummary: String {
        let stage = result.stage.flatMap { $0.isEmpty || FightStagePolicy.isAnnihilation($0) ? nil : $0 }
        let target = reviewsWeekly ? "本周剿灭" : stage ?? "常规作战"
        guard result.status == .unconfirmed else { return result.reason?.recordedTitle ?? target }
        let confirmed = retryBudget?.confirmed ?? result.times
        let count = (result.unrecognizedSettlements ?? 0) > 0 ? "至少 \(confirmed)" : "\(confirmed)"
        let cause = result.reason == .interruptedBattle ? "上次中断" : result.reason?.recordedTitle ?? "缺少结算证据"
        return "\(target) · 已确认 \(count) 次，\(cause)"
    }

    var retryDecisionDetail: String {
        if hasUncertainAnnihilation {
            return retryBudget == nil ? "重新尝试本周剿灭可能重复消耗理智。" : "将重新尝试本周剿灭及未完成的常规作战，可能重复消耗理智。"
        }
        if hasUncertainTarget {
            return "上次作战关卡未确认，再次尝试可能进入其他关卡。"
        }
        if let budget = retryBudget, let remaining = budget.remaining, let safe = budget.safeRemaining {
            return "确定可补 \(safe) 次。勾选后最多补 \(remaining) 次。"
        }
        return "上次结算或目标无法确认，再次尝试可能重复消耗理智。"
    }
}

struct FightRecoveryRow: View {
    @EnvironmentObject private var model: AppModel
    let item: FightRecoveryItem
    let context: String

    private var reviewAction: String? {
        if item.result.reason == .missingRegularTarget {
            let fight = model.configuration.plans.first { $0.id == item.step.planID }?.fight
            return item.actionTitle(in: fight)
        }
        if model.canOpenFightStageSettings(for: item.step) { return "调整关卡设置" }
        if item.canConfirmWeeklyCompletion || model.continuation(for: item.step.planID).resumableRoundID == nil {
            return item.reviewTitle + "…"
        }
        return nil
    }

    var body: some View {
        let action = reviewAction
        HStack(spacing: 8) {
            Text(item.fightSummary).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if action != nil || item.canHandleRegularWithoutRetry {
                ActionIconMenu(title: "作战操作 · \(context)") {
                    if let action { Button(action) { model.reviewFight(item) } }
                    if item.canHandleRegularWithoutRetry {
                        Button("本轮不补") { model.handleRegularFightWithoutRetry(item) }
                    }
                }
                .disabled(model.isFightRecoveryBusy)
            }
        }
    }
}

struct FightRetrySelectionView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let initialReview: FightRetryReview
    @State private var included: Set<WorkflowStep> = []

    private var review: FightRetryReview {
        if case let .supplement(latest) = model.fightRecoveryDestination, latest.roundID == initialReview.roundID {
            return latest
        }
        return initialReview
    }

    var body: some View {
        let progress = model.continuation(for: review.planID)
        let current = progress.resumableRoundID == review.roundID && progress.retryDecisionItems == review.items
        VStack(alignment: .leading, spacing: 14) {
            Text("补跑未完成").font(.headline).accessibilityAddTraits(.isHeader)
            Text(current ? "勾选要再次尝试的作战。补跑只使用现有理智。" : "本轮作战已变化，请关闭后重新选择。")
                .font(.callout).foregroundStyle(.secondary)
            if current {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(review.items) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                Toggle(model.pendingWorkContext(item.step), isOn: Binding(
                                    get: { included.contains(item.step) },
                                    set: { if $0 { included.insert(item.step) } else { included.remove(item.step) } }))
                                .toggleStyle(.checkbox)
                                Text(item.fightSummary).font(.callout)
                                Text(item.retryDecisionDetail).font(.caption).foregroundStyle(.secondary)
                                if item.canHandleRegularWithoutRetry {
                                    ActionTextButton(title: "本轮不补", symbol: "forward.end",
                                                     help: "本轮略过该账号的常规作战") {
                                        included.remove(item.step)
                                        model.omitFromRetryReview(item, review: review)
                                    }
                                    .disabled(model.isFightRecoveryBusy)
                                }
                            }
                            .accessibilityElement(children: .contain)
                            if item.id != review.items.last?.id { Divider() }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 280).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Spacer()
                Button(current ? "取消" : "关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                if current {
                    Button(included.isEmpty ? "只补确定未完成的" : "开始补跑") {
                        dismiss()
                        model.runPlan(review.planID, request: .resume(roundID: review.roundID),
                                      decision: review, includedSteps: included)
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.isFightRecoveryBusy || !model.canRun(planID: review.planID)
                        || (included.isEmpty && progress.remainingCount == review.items.count
                            && !review.items.contains(where: \.canRetrySafely)))
                }
            }
        }
        .padding(20).frame(width: 440)
        .onChange(of: review) { previous, latest in
            let unchanged = latest.items.filter { previous.items.contains($0) }.map(\.step)
            included.formIntersection(unchanged)
        }
    }
}

struct FightRecoveryReview: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let item: FightRecoveryItem

    var body: some View {
        let current = model.continuation(for: item.step.planID).fightRecoveryItems.contains(item)
        VStack(alignment: .leading, spacing: 12) {
            Text(item.reviewTitle).font(.headline).accessibilityAddTraits(.isHeader)
            Text(model.pendingWorkContext(item.step)).font(.callout).foregroundStyle(.secondary)
            if current {
                Text(item.fightSummary)
                if item.canConfirmWeeklyCompletion {
                    Button("我已确认本周剿灭奖励已满") { model.confirmWeeklyAnnihilation(item); dismiss() }
                        .disabled(model.isFightRecoveryBusy)
                    Text("此账号的所有参与方案将跳过本周剿灭。").font(.caption).foregroundStyle(.secondary)
                }
                if item.canHandleRegularWithoutRetry {
                    Button("本轮不补常规作战") { model.handleRegularFightWithoutRetry(item); dismiss() }
                        .disabled(model.isFightRecoveryBusy)
                }
                if item.requiresRetryDecision { Text(item.retryDecisionDetail).font(.callout) }
            } else {
                Text("这项作战的状态已变化。").font(.callout)
            }
            Divider()
            HStack {
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                if current {
                    Button("补打这项作战") { model.retryFight(item); dismiss() }
                        .disabled(model.isFightRecoveryBusy || !model.canRun(planID: item.step.planID))
                        .help("仅补打此账号的作战，只用现有理智")
                }
            }
        }.padding(20).frame(width: 440)
    }
}
