import AutoMAAKit
import SwiftUI

struct FightRetryReview: Equatable {
    let planID: UUID
    let roundID: UUID
    let items: [FightRecoveryItem]
}

enum FightRecoveryDestination: Identifiable {
    case supplement(FightRetryReview)
    case weeklyReward(FightRecoveryItem)
    case stage(FightStageEditorContext)

    var id: String {
        switch self {
        case let .supplement(request): "supplement/\(request.roundID)"
        case let .weeklyReward(item): "weeklyReward/\(item.id)"
        case let .stage(context): "stage/\(context.id)"
        }
    }
}

extension FightRecoveryItem {
    func usesAccountStageEditor(in fight: FightConfiguration?) -> Bool {
        result.reason == .missingRegularTarget && !(fight?.usesCustomSettings == true && fight?.stageStrategy == .fixed)
    }

    var fightSummary: String {
        let stage = result.stage.flatMap { $0.isEmpty || FightStagePolicy.isAnnihilation($0) ? nil : $0 }
        let target = isWeeklyResult ? "本周剿灭" : stage ?? "常规作战"
        let count = isWeeklyResult ? result.times : retryBudget?.confirmed ?? result.times
        if count > 0 { return "\(target) · 已记录 \(count) 次" }
        if result.reason == .missingRegularTarget { return "这次还没开战" }
        return "\(target) · 没有结算记录"
    }

    var retryDecisionDetail: String {
        if hasUncertainAnnihilation {
            return retryBudget == nil ? "上次剿灭可能已经结算，再打会消耗理智。" : "再次尝试本周剿灭和剩下的常规作战，可能重复消耗理智。"
        }
        if hasUncertainTarget {
            return "没能记下上次进入的关卡，再试可能会进入其他关卡。"
        }
        if let budget = retryBudget, let remaining = budget.remaining, let safe = budget.safeRemaining {
            if safe == 0 { return "剩下的 \(remaining) 次可能已经结算。继续后最多再打 \(remaining) 次。" }
            return "有 \(safe) 次确定还没打，另外 \(remaining - safe) 次可能已经结算。继续后最多再打 \(remaining) 次。"
        }
        return "上次可能已经结算，再打会消耗理智。"
    }
}

struct FightRecoveryRow: View {
    @EnvironmentObject private var model: AppModel
    let item: FightRecoveryItem
    let context: String
    var showsResumeGuidance = true

    var body: some View {
        let progress = model.continuation(for: item.step.planID)
        let sameRound = item.roundID != nil && progress.resumableRoundID == item.roundID && item.belongsToCurrentDay
        let canChooseStage = item.result.reason == .missingRegularTarget || model.canOpenFightStageSettings(for: item.step)
        let canSkip = sameRound && item.canHandleRegularWithoutRetry
        VStack(alignment: .leading, spacing: 4) {
            Text(item.fightSummary).font(.callout).fixedSize(horizontal: false, vertical: true)
            if canChooseStage || item.canConfirmWeeklyCompletion || canSkip {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) { actions(canChooseStage: canChooseStage, canSkip: canSkip) }
                    VStack(alignment: .leading, spacing: 0) { actions(canChooseStage: canChooseStage, canSkip: canSkip) }
                }
            }
            if showsResumeGuidance, sameRound, !model.isFightRecoveryBusy, model.canRun(planID: item.step.planID),
               let hint = progress.supplementGuidance {
                Text(hint).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func actions(canChooseStage: Bool, canSkip: Bool) -> some View {
        if canChooseStage {
            ActionTextButton(title: "设置关卡…", symbol: "pencil", help: "设置\(context)的常规作战关卡") {
                model.reviewFight(item)
            }
            .disabled(model.isFightRecoveryBusy)
        }
        if item.canConfirmWeeklyCompletion {
            WeeklyRewardAction(item: item, context: context)
        }
        if canSkip {
            FightRecoveryMenu(context: context) { model.handleRegularFightWithoutRetry(item) }
                .disabled(model.isFightRecoveryBusy)
        }
    }
}

struct WeeklyRewardAction: View {
    @EnvironmentObject private var model: AppModel
    let item: FightRecoveryItem
    let context: String

    var body: some View {
        ActionTextButton(title: "标记本周已打满…", symbol: "checkmark.circle", help: "确认\(context)的本周剿灭奖励已打满") {
            model.reviewFight(item, weeklyReward: true)
        }
        .disabled(model.isFightRecoveryBusy)
    }
}

private struct FightRecoveryMenu: View {
    let context: String
    let skip: () -> Void

    var body: some View {
        ActionIconMenu(title: "更多作战操作 · \(context)") {
            Button("这次跳过常规作战", action: skip)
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
        let single = review.items.count == 1
        let chosen = single ? Set(review.items.map(\.step)) : included
        VStack(alignment: .leading, spacing: 14) {
            Text(single ? "还要再打吗？" : "哪些账号要再打？").font(.headline).accessibilityAddTraits(.isHeader)
            Text(current ? (single ? "再次作战只使用现有理智。" : "选择要再打的账号。只使用现有理智。") : "作战进度已变化，请关闭后重新选择。")
                .font(.callout).foregroundStyle(.secondary)
            if current {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(review.items) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                if single {
                                    Text(model.pendingWorkContext(item.step)).font(.callout.weight(.medium))
                                } else {
                                    Toggle(model.pendingWorkContext(item.step), isOn: Binding(
                                        get: { included.contains(item.step) },
                                        set: { if $0 { included.insert(item.step) } else { included.remove(item.step) } }))
                                    .toggleStyle(.checkbox)
                                }
                                Text(item.fightSummary).font(.callout)
                                Text(item.retryDecisionDetail).font(.caption).foregroundStyle(.secondary)
                                if item.canHandleRegularWithoutRetry {
                                    FightRecoveryMenu(context: model.pendingWorkContext(item.step)) {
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
                if current && (!chosen.isEmpty || !progress.needsChoiceToContinue) {
                    Button(chosen.isEmpty ? "继续剩下的任务" : "继续作战") {
                        dismiss()
                        model.runPlan(review.planID, request: .resume(roundID: review.roundID),
                                      decision: review, includedSteps: chosen)
                    }
                    .disabled(model.isFightRecoveryBusy || !model.canRun(planID: review.planID))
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

struct WeeklyRewardConfirmation: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let item: FightRecoveryItem

    var body: some View {
        let current = model.continuation(for: item.step.planID).weeklyRewardItems.contains(item)
        VStack(alignment: .leading, spacing: 12) {
            Text("本周剿灭奖励").font(.headline).accessibilityAddTraits(.isHeader)
            Text(model.pendingWorkContext(item.step)).font(.callout).foregroundStyle(.secondary)
            if current {
                Text("在游戏的剿灭作战页面查看本周奖励进度。若已达到周上限，可在这里登记。")
                Text("登记后，此账号的所有方案都会跳过本周剿灭。").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("本周剿灭的记录已变化。").font(.callout)
            }
            Divider()
            HStack {
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                if current {
                    Button("标记本周已打满") { model.confirmWeeklyAnnihilation(item); dismiss() }
                        .disabled(model.isFightRecoveryBusy)
                }
            }
        }.padding(20).frame(width: 440)
    }
}
