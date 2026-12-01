import AppKit
import AutoMAAKit
import SwiftUI

struct SidebarView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            Button { model.selection = .overview } label: {
                HStack(spacing: 9) {
                    BrandLogo().frame(width: 28, height: 28)
                    Text("AutoMAA").font(.headline)
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("今日总览")
            .accessibilityLabel("今日总览")
            .accessibilityAddTraits(model.selection == .overview ? .isSelected : [])
            .padding(.horizontal, 14).padding(.vertical, 10)
            List(selection: $model.selection) {
                planHeader
                    .padding(.top, 6)
                    .selectionDisabled()
                    .listRowBackground(Color.clear)
                ForEach(model.configuration.plans) { plan in
                    HStack(spacing: 8) {
                        Image(systemName: "checklist").foregroundStyle(Color.maaAccent)
                            .accessibilityHidden(true)
                        Text(plan.displayName).lineLimit(1).help(plan.displayName)
                        Spacer(minLength: 2)
                        if plan.schedule.enabled {
                            Image(systemName: model.isPlanScheduleCurrent(plan) ? "clock" : "clock.badge.exclamationmark")
                                .font(.caption2)
                                .foregroundStyle(model.isPlanScheduleCurrent(plan) ? Color.secondary : .orange)
                                .help(PlanScheduleFormatter.summary(plan.schedule))
                        }
                    }
                    .tag(SidebarSelection.plan(plan.id))
                }
                Label("客户端与账号", systemImage: "desktopcomputer")
                    .tag(SidebarSelection.clients)
                Label("运行记录", systemImage: "clock.arrow.circlepath")
                    .tag(SidebarSelection.activity)
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            footer
        }
    }

    private var planHeader: some View {
        HStack {
            Text("自动化方案")
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Menu {
                Button("轻量日常") { model.addPlan(.lightRoutine) }
                Button("完整日常") { model.addPlan(.completeRoutine) }
                Divider()
                Button("空白方案") {
                    var plan = AutomationPlan(name: "新方案")
                    plan.fight.enabled = false
                    plan.recruit.enabled = false
                    plan.infrast.enabled = false
                    plan.mall.enabled = false
                    plan.award.enabled = false
                    model.addPlan(plan)
                }
            } label: {
                Image(systemName: "plus").frame(width: 26, height: 26)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .disabled(model.isWorkflowRunning)
            .help("添加自动化方案").accessibilityLabel("添加自动化方案")
        }
        .accessibilityElement(children: .contain)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 2) {
            if model.isWorkflowRunning { SidebarOperationStatus() }
            Divider().padding(.horizontal, 8).padding(.bottom, 6)
            Link(destination: model.documentationURL) {
                SidebarUtilityLabel(title: "帮助与公告…", symbol: "questionmark.circle")
            }
            .help("打开 AutoMAA 使用指南和公告")
            footerButton(ApplicationUpdateView.checkCommandTitle, symbol: "arrow.down.circle") {
                model.checkForApplicationUpdateIfNeeded()
                openWindow(id: ApplicationUpdateView.windowID)
            }
            footerButton("查找日志…", symbol: "doc.text.magnifyingglass") {
                NSWorkspace.shared.open(model.directories.logs)
            }
            footerButton("设置", symbol: "gearshape") { model.showSettings() }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10).padding(.bottom, 10)
    }

    private func footerButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { SidebarUtilityLabel(title: title, symbol: symbol) }
            .help(title)
    }
}

private struct SidebarUtilityLabel: View {
    let title: String
    let symbol: String
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .frame(width: 18)
                .accessibilityHidden(true)
            Text(title).lineLimit(1)
            Spacer(minLength: 0)
        }
        .font(.body)
        .foregroundStyle(Color(nsColor: isHovered ? .labelColor : .secondaryLabelColor))
        .padding(.horizontal, 8)
        .frame(minHeight: 30)
        .background(Color.primary.opacity(isHovered ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }
}
