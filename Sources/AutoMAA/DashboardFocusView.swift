import AppKit
import AutoMAAKit
import SwiftUI

struct DashboardFocusView: View {
    @EnvironmentObject private var model: AppModel
    let summary: DashboardPlanSummary?
    let blocker: String?
    let date: Date

    var body: some View {
        if model.configuration.clients.isEmpty {
            HStack(spacing: 18) {
                DashboardIllustration().frame(width: 72, height: 72)
                VStack(alignment: .leading, spacing: 8) {
                    Text("选择要运行的游戏客户端").font(.title3.weight(.semibold))
                    ActionTextButton(title: "添加客户端…", symbol: "plus", tint: .maaAction) {
                        model.selection = .clients
                        model.entityEditor = .newClient
                    }
                }
                Spacer()
            }
        } else if let summary {
            HStack(alignment: .center, spacing: 16) {
                DashboardIllustration().frame(width: 68, height: 68)
                VStack(alignment: .leading, spacing: 7) {
                    DashboardHeading {
                        planPicker(summary)
                    } actions: {
                        planActions(summary)
                    }
                    DashboardHeading {
                        Text(summary.scope)
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } actions: {
                        if summary.accountCount == 0 {
                            DashboardScheduleButton(summary: summary, date: date)
                        }
                    }
                    if let blocker {
                        Text(blocker).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if case let .warnings(count) = summary.readiness.state {
                        ActionTextButton(title: "\(count) 项运行提醒", symbol: "exclamationmark.circle",
                                         tint: ActivityOutcome.awaitingReview.color, help: "查看运行前提醒") {
                            model.readinessRequest = .init(id: summary.id)
                        }
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("创建日常方案").font(.title3.weight(.semibold))
                ActionTextButton(title: "使用轻量日常模板", symbol: "plus", tint: .maaAction) {
                    model.addPlan(.lightRoutine)
                }
            }
        }
    }

    @ViewBuilder
    private func planActions(_ summary: DashboardPlanSummary) -> some View {
        let controls = WorkspaceRunControlState(model: model)
        switch summary.actions(using: controls) {
        case .checkConfiguration:
            ActionTextButton(title: "检查配置", symbol: "exclamationmark.circle", tint: .orange) {
                model.readinessRequest = .init(id: summary.id)
            }
        case let .run(enabled, resume):
            HStack(spacing: 12) {
                Button {
                    guard model.commandPlanID == summary.id else { return }
                    model.runSelectedPlan()
                } label: {
                    Label("开始", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent).tint(.maaAction)
                .disabled(!enabled)
                .help(controls.startHelp)
                if let target = resume {
                    ActionTextButton(title: "继续上次", symbol: "arrow.clockwise", help: controls.resumeHelp) {
                        model.resume(target)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func planPicker(_ summary: DashboardPlanSummary) -> some View {
        if model.configuration.plans.count > 1 {
            Menu {
                Picker("当前方案", selection: Binding(get: { summary.id }, set: { model.selectCurrentPlan($0) })) {
                    ForEach(model.configuration.plans) { plan in Text(plan.displayName).tag(plan.id) }
                }
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 6) {
                    Text(summary.plan.displayName).font(.title2.weight(.semibold)).lineLimit(2)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true)
                }
                .foregroundStyle(.primary)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel("切换当前方案：\(summary.plan.displayName)")
            .help("切换当前方案")
        } else {
            Text(summary.plan.displayName).font(.title2.weight(.semibold)).lineLimit(2)
                .help(summary.plan.displayName).accessibilityAddTraits(.isHeader)
        }
    }
}

struct DashboardOperationView: View {
    @EnvironmentObject private var model: AppModel
    let summary: DashboardPlanSummary?
    let date: Date

    private var status: String {
        guard let summary, let runID = model.activeRunID, !model.isCancellingRun,
              summary.id == model.activePlanID else { return model.activeStatusMessage }
        let entry = model.activityEntries.last { $0.runID == runID && $0.planID == summary.id }
        return summary.accounts.statusMessage(model.activeStatusMessage, entry: entry)
    }

    var body: some View {
        let maintenance = model.isMAAMaintenanceRunning
        let controls = WorkspaceRunControlState(model: model)
        let title = maintenance ? (model.maaUpdateActivity?.component.title ?? "MAA 维护") : (summary?.plan.displayName ?? "后台任务")
        VStack(alignment: .leading, spacing: 7) {
            if maintenance {
                Text(model.maaUpdateActivity?.automatic == true ? "自动维护" : "环境维护")
                    .font(.caption).foregroundStyle(.secondary)
            }
            DashboardHeading {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(title).font(.title3.weight(.semibold)).lineLimit(2)
                        .help(title).accessibilityAddTraits(.isHeader)
                    ActivityOutcomeLabel(outcome: model.liveActivityOutcome).font(.callout)
                }
            } actions: {
                HStack(spacing: 14) {
                    ActionTextButton(title: maintenance ? "查看维护" : "查看运行", symbol: "arrow.right",
                                     help: maintenance ? "打开 MAA 环境设置，查看维护进度或取消更新" : "查看当前运行的过程与结果") {
                        controls.openOperation(in: model)
                    }
                    if !maintenance {
                        Button {
                            controls.stopWorkflow(in: model)
                        } label: {
                            Label("安全停止", systemImage: "stop.fill")
                        }
                        .disabled(!controls.canStop)
                        .help(controls.stopHelp)
                    }
                }
            }
            let message = status
            HStack(spacing: 14) {
                Text(message).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(2).help(message)
                if let summary, summary.accountCount == 0, !maintenance {
                    DashboardScheduleButton(summary: summary, date: date)
                }
            }
        }
    }
}

private struct DashboardScheduleButton: View {
    @EnvironmentObject private var model: AppModel
    let summary: DashboardPlanSummary
    let date: Date

    var body: some View {
        ActionTextButton(title: summary.schedule.overviewTitle(at: date), symbol: "calendar",
                         tint: summary.schedule == .needsAttention ? .orange : .secondary,
                         help: "查看「\(summary.plan.displayName)」的定时设置") {
            model.showArrangement(for: summary.id, opensAtSchedule: true)
        }
    }
}

private struct DashboardHeading<Title: View, Actions: View>: View {
    @ViewBuilder let title: Title
    @ViewBuilder let actions: Actions

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { title; actions }.fixedSize()
            VStack(alignment: .leading, spacing: 4) { title; actions }
        }
    }
}

private struct DashboardIllustration: View {
    private static let image: NSImage? = Bundle.main.url(forResource: "AutoMAA-overview", withExtension: "png")
        .flatMap(NSImage.init(contentsOf:))

    var body: some View {
        Group {
            if let image = Self.image { Image(nsImage: image).resizable().scaledToFit() }
            else { BrandLogo() }
        }
        .accessibilityHidden(true).allowsHitTesting(false)
    }
}
