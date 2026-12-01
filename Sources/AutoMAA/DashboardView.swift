import AutoMAAKit
import SwiftUI

struct DashboardView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showsAllAttention = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let snapshot = model.dashboardSnapshot(at: context.date)
            VStack(spacing: 0) {
                if model.isWorkflowRunning {
                    DashboardOperationView(plan: snapshot.focusedPlan?.plan)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(PageLayout.inset)
                        .frame(maxWidth: PageLayout.readingWidth)
                    Divider()
                }
                AppPage(width: PageLayout.readingWidth) {
                    if !model.isWorkflowRunning {
                        DashboardFocusView(summary: snapshot.focusedPlan, blocker: snapshot.focusedBlocker)
                    }
                    if let next = snapshot.upcoming.first { nextSchedule(next, at: context.date) }
                    if !snapshot.attention.isEmpty { attention(snapshot.attention, focusedID: snapshot.focusedPlan?.id) }
                    if !snapshot.recentRuns.isEmpty { recentActivity(snapshot.recentRuns) }
                }
            }
        }
        .workspaceToolbar(for: .overview, title: "今日总览")
    }

    private func attention(_ items: [DashboardAttentionItem], focusedID: UUID?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                SectionHeading(title: "需要处理")
                if items.count > 3 {
                    ActionTextButton(title: showsAllAttention ? "收起" : "查看全部 \(items.count) 项",
                                     symbol: showsAllAttention ? "chevron.up" : "chevron.down",
                                     symbolAfterTitle: true) {
                        showsAllAttention.toggle()
                    }
                }
            }
            summaryRows(showsAllAttention ? items : Array(items.prefix(3))) { item in
                if let recovery = item.inlineRecovery(focusedPlanID: focusedID) {
                    let context = model.pendingWorkContext(recovery.step)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text("\(item.detail) · \(context)")
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            ActionIconButton(title: "查看\(context)的作战记录", symbol: "clock.arrow.circlepath") {
                                model.showTaskRecord(for: recovery.step.planID, focusing: recovery.step)
                            }
                        }
                        FightRecoveryRow(item: recovery, context: context, showsResumeGuidance: false)
                    }
                    .padding(.vertical, 7)
                } else if case .planActivity = item.destination {
                    let account = item.recovery.map { model.pendingWorkContext($0.step) }
                    let detail = [account, item.title].compactMap { $0 }.joined(separator: " · ")
                    DashboardSummaryRow(title: item.detail, detail: Text(detail), outcome: nil,
                                        help: "查看「\(item.detail)」的运行记录") { open(item) }
                } else {
                    DashboardSummaryRow(title: item.title, detail: Text(item.detail), outcome: .awaitingReview,
                                        help: item.title) { open(item) }
                }
            }
        }
    }

    private func nextSchedule(_ plan: DashboardPlanSummary, at date: Date) -> some View {
        DashboardSummaryRow(title: "下次定时 · \(plan.schedule.title(relativeTo: date))",
                            detail: Text(plan.plan.displayName), outcome: nil, symbol: "calendar",
                            help: "查看「\(plan.plan.displayName)」的定时设置") {
            model.showArrangement(for: plan.id, opensAtSchedule: true)
        }
    }

    private func recentActivity(_ sessions: [ActivityHistoryGroup]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                SectionHeading(title: "最近运行")
                Spacer()
                ActionTextButton(title: "全部记录", symbol: "clock.arrow.circlepath", help: "查看全部运行记录") {
                    model.showAllActivity()
                }
            }
            summaryRows(sessions) { group in
                let session = group.latest
                let title = ActivityRecordPresentation.title(session, plans: model.configuration.plans)
                let outcome = session.outcome
                let status = Text(outcome.title).foregroundStyle(outcome == .completed ? Color.secondary : outcome.color)
                let time = Text(session.startedAt, format: .dateTime.month().day().hour().minute())
                let detail = Text("\(status) · \(ActivityRecordPresentation.listSummary(session, attempts: group.earlier.count + 1)) · \(time)")
                DashboardSummaryRow(title: title, detail: detail, outcome: outcome, help: "查看「\(title)」的完整运行结果") {
                    if let runID = session.runID { model.showActivity(runID: runID) }
                    else {
                        model.showAllActivity()
                        model.activitySelection = .session(session.id)
                    }
                }
            }
        }
    }

    private func summaryRows<Item: Identifiable, Row: View>(
        _ items: [Item], @ViewBuilder row: @escaping (Item) -> Row
    ) -> some View {
        VStack(spacing: 0) {
            Divider()
            ForEach(items) { item in
                row(item)
                if item.id != items.last?.id { Divider().padding(.leading, 28) }
            }
        }
    }

    private func open(_ item: DashboardAttentionItem) {
        switch item.destination {
        case let .planActivity(id): model.showTaskRecord(for: id, focusing: item.recovery?.step)
        case let .readiness(id): model.readinessRequest = .init(id: id)
        case let .schedule(id): model.showArrangement(for: id, opensAtSchedule: true)
        }
    }
}

private struct DashboardSummaryRow: View {
    let title: String
    let detail: Text
    let outcome: ActivityOutcome?
    var symbol: String = "checklist"
    let help: String
    let open: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: outcome?.symbol ?? symbol)
                    .font(.system(size: 13))
                    .foregroundStyle(outcome?.color ?? .secondary)
                    .frame(width: 18, height: 16)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.callout.weight(.medium)).foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    detail.font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(isHovered ? 0.04 : 0), in: .rect(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { isHovered = $0 }
        .help(help)
    }
}
