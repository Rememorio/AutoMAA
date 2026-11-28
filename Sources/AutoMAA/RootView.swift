import AutoMAAKit
import SwiftUI

struct RoundRestartPrompt: Equatable {
    let planID: UUID
    let planName: String
    let roundID: UUID
}

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openSettings) private var openSettings
    @State private var pendingReadinessDestination: PlanReadinessDestination?
    @State private var chrome = WorkspaceChromeController()

    var body: some View {
        WorkspaceShell(chrome: chrome, model: model) {
            SidebarView()
                .background(.regularMaterial)
        } content: {
            detail
                .applicationFeedback(model, destination: .workspace)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .focusedSceneValue(\.workspaceActive, true)
        .focusedSceneValue(\.workspaceChromeController, chrome)
        .alert("重新开始一轮？", isPresented: Binding(
            get: { model.restartPrompt != nil },
            set: { if !$0 { model.restartPrompt = nil } }
        ), presenting: model.restartPrompt) { prompt in
            Button("取消", role: .cancel) {}
            Button("重新开始", role: .destructive) { model.confirmNewRound(prompt) }
        } message: { prompt in
            Text("「\(prompt.planName)」的当前轮次将归档。新一轮会重新执行已完成的任务，并按方案重新计算作战次数和消耗额度。")
        }
        .sheet(item: $model.entityEditor) { request in
            EntityEditorSheet(request: request).environmentObject(model)
        }
        .sheet(item: $model.fightRecoveryDestination) { destination in
            switch destination {
            case let .supplement(review):
                FightRetrySelectionView(initialReview: review).environmentObject(model)
                    .focusedSceneValue(\.workspaceActive, false)
            case let .review(item):
                FightRecoveryReview(item: item).environmentObject(model)
                    .focusedSceneValue(\.workspaceActive, false)
            case let .stage(context):
                FightStageEditorSheet(context: context).environmentObject(model)
            }
        }
        .sheet(item: $model.arrangementRequest) { request in
            if let plan = model.configuration.plans.first(where: { $0.id == request.id }) {
                PlanExecutionArrangement(plan: plan, opensAtSchedule: request.opensAtSchedule)
                    .environmentObject(model)
            }
        }
        .sheet(item: $model.updateDetailsRequest) { request in
            UpdateDetailsView(model: model, request: request)
                .focusedSceneValue(\.workspaceActive, false)
        }
        .sheet(item: $model.readinessRequest, onDismiss: navigateAfterReadinessDismissal) { request in
            PlanReadinessSheet(planID: request.id) { destination in
                pendingReadinessDestination = destination
                model.readinessRequest = nil
            }
                .environmentObject(model)
                .focusedSceneValue(\.workspaceActive, false)
        }
        .tint(.maaAccent)
        .onReceive(NotificationCenter.default.publisher(for: .autoMAAOpenSettings)) { _ in
            openSettings()
        }
        .onChange(of: model.configuration) { _, _ in
            model.scheduleSave()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                model.reloadActivityHistory()
                model.refreshNotificationAuthorization()
            }
        }
        .onChange(of: model.selection) { _, selection in
            if selection == .overview || selection == .activity {
                model.reloadActivityHistory()
            }
        }
        .task {
            model.prepareApplication()
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch model.selection {
        case .overview:
            DashboardView()
        case let .plan(id):
            if let binding = model.planBinding(id) {
                PlanEditorView(plan: binding)
            } else {
                ContentUnavailableView("方案不存在", systemImage: "clock.badge.exclamationmark")
                    .workspaceToolbar(for: .plan(id), title: "自动化方案")
            }
        case .client, .account, .clients:
            ClientsView().onChange(of: model.selection, initial: true) { _, selection in
                openRequestedClientEditor(selection)
            }
        case .activity:
            ActivityView()
        }
    }

    private func openRequestedClientEditor(_ selection: SidebarSelection) {
        switch selection {
        case let .client(id):
            model.clientsSelection = .client(id)
            model.entityEditor = .client(id)
            model.selection = .clients
        case let .account(clientID, accountID):
            model.clientsSelection = .account(clientID: clientID, accountID: accountID)
            model.entityEditor = .account(clientID, accountID)
            model.selection = .clients
        default: break
        }
    }

    private func navigateAfterReadinessDismissal() {
        guard let destination = pendingReadinessDestination else { return }
        pendingReadinessDestination = nil
        switch destination {
        case let .configuration(target):
            model.showConfigurationRepair(target)
        case .newClient:
            model.selection = .clients
            model.entityEditor = .newClient
        case let .newAccount(clientID, planID):
            model.clientsSelection = .client(clientID)
            model.selection = .clients
            model.entityEditor = .newAccount(clientID, planID: planID)
        case .clients:
            model.selection = .clients
        case let .arrangement(planID):
            model.showArrangement(for: planID)
        }
    }

}
