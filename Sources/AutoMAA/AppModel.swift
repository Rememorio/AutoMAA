import AppKit
import AutoMAAKit
import Combine
import Foundation
import SwiftUI

enum SidebarSelection: Hashable {
    case overview
    case plan(UUID)
    case client(UUID)
    case account(UUID, UUID)
    case activity
    case clients

    static func initial(in configuration: AppConfiguration, preferredPlanID: UUID?) -> Self {
        guard !configuration.clients.isEmpty,
              let plan = configuration.plans.first(where: { $0.id == preferredPlanID }) ?? configuration.plans.first
        else { return .overview }
        return .plan(plan.id)
    }
}

typealias ReadinessIssue = ConfigurationProblem

enum ScreenCapturePermission: Equatable {
    case unchecked
    case notGranted
    case needsSettings
    case granted
}

enum PlanRunState: Equatable {
    case ready
    case running
    case anotherPlanRunning
    case maintenanceRunning
    case configurationIncomplete

    static func resolve(
        planID: UUID?,
        isRunning: Bool,
        runningPlanID: UUID?,
        hasReadinessError: Bool
    ) -> Self {
        if isRunning {
            guard let runningPlanID else { return .maintenanceRunning }
            return runningPlanID == planID ? .running : .anotherPlanRunning
        }
        return hasReadinessError ? .configurationIncomplete : .ready
    }
}

enum ApplicationUpdateRetry {
    case check
    case validateCache
    case download(SoftwareUpdateRelease)

    var requiresIdleWorkflow: Bool {
        if case .download = self { return true }
        return false
    }

    var title: String {
        switch self {
        case .check: "重新检查"
        case .validateCache: "重新校验"
        case .download: "重新下载"
        }
    }
}

enum ApplicationUpdateState {
    case idle
    case restoring
    case checking
    case upToDate
    case available(SoftwareUpdateRelease)
    case downloading(SoftwareUpdateRelease)
    case cancelling
    case ready(PreparedSoftwareUpdate)
    case installing(SoftwareUpdateRelease)
    case failed(String, retry: ApplicationUpdateRetry = .check)

    var isBusy: Bool {
        switch self {
        case .restoring, .checking, .downloading, .cancelling, .installing: true
        default: false
        }
    }

    var blocksWorkflow: Bool {
        switch self {
        case .downloading, .cancelling, .installing: true
        default: false
        }
    }

    var canCancel: Bool {
        switch self {
        case .restoring, .checking, .downloading: true
        default: false
        }
    }
}

private enum ScheduleSynchronizationFeedback {
    case enabled(UUID)
    case disabled(UUID)
    case changed(UUID)
}

private struct ExternalRunState {
    let runID: UUID?
    let planID: UUID?
    let controlIdentity: WorkflowRunIdentity?
    let phase: RunnerPhase
    let message: String
    let progress: Double
}

@MainActor
final class AppModel: ObservableObject {
    @Published var configuration: AppConfiguration {
        didSet {
            if configuration.cliPath != oldValue.cliPath { invalidateMAAEnvironment() }
            let resolved = ClientWorkspaceSelectionResolver.resolved(clientsSelection,
                clients: configuration.clients, previousClients: oldValue.clients)
            if clientsSelection != resolved { clientsSelection = resolved }
        }
    }
    @Published var selection: SidebarSelection = .overview {
        didSet {
            if case let .plan(planID) = selection {
                selectCurrentPlan(planID)
            }
        }
    }
    @Published private(set) var currentPlanID: UUID? {
        didSet {
            guard currentPlanID != oldValue, let currentPlanID else { return }
            try? currentPlanID.uuidString.write(to: directories.root.appending(path: "last-plan"),
                                                atomically: true, encoding: .utf8)
        }
    }
    @Published var settingsSection: SettingsSection = .general
    @Published var showsMaintenanceHistory = false
    @Published var maintenanceHistorySelection: String?
    @Published var entityEditor: EntityEditorRequest?
    @Published var activityEntries: [LogEntry] = []
    @Published var activitySearch = ""
    @Published var activityFilter: ActivityFilter = .all
    @Published var activityRecordSection = ActivityRecordSection.results
    @Published var activityOnlyWarnings = false
    @Published var activityAccountFilter: ActivityAccountID?
    @Published var activityFollowsLatest = false
    @Published var activitySelection: ActivityWorkspaceSelection? {
        didSet {
            guard oldValue != activitySelection else { return }
            activityAccountFilter = nil
            activityFollowsLatest = activitySelection?.isLiveLog == true
            if let focus = activityLogFocus, activitySelection != .session(focus.sessionID) {
                activityLogFocus = nil
            }
        }
    }
    @Published private(set) var activityLogFocus: ActivityNavigationRequest?
    @Published var planWorkspaceSelections: [UUID: PlanWorkspaceSelection] = [:]
    @Published var fightRecoveryDestination: FightRecoveryDestination?
    @Published var clientsSelection: ClientWorkspaceSelection? {
        didSet {
            let resolved = ClientWorkspaceSelectionResolver.resolved(clientsSelection, clients: configuration.clients)
            if clientsSelection != resolved { clientsSelection = resolved }
        }
    }
    @Published private(set) var activityNavigationRequest: ActivityNavigationRequest?
    @Published var phase: RunnerPhase = .idle
    @Published var statusMessage = "等待开始"
    @Published var progress = 0.0
    @Published var isRunning = false
    @Published var runningPlanID: UUID?
    @Published private(set) var runningRunID: UUID?
    @Published private var externalRunState: ExternalRunState?
    let feedback = ApplicationFeedbackCenter()
    private var visibleActivityRuns: [UUID: UUID] = [:]
    @Published private(set) var configurationSaveError: String?
    @Published var arrangementRequest: PlanArrangementRequest?
    @Published var readinessRequest: PlanReadinessRequest?
    @Published var installedPlanIDs: Set<UUID>
    @Published private(set) var fightStageMemory: FightStageMemory
    @Published private(set) var weeklyAnnihilation: WeeklyAnnihilationState
    @Published private(set) var accountSanity: AccountSanityState
    @Published private(set) var currentDate = Date()
    @Published private(set) var executionState: ExecutionState
    @Published var lastReport: WorkflowReport?
    @Published private(set) var isSynchronizingSchedules = false
    @Published private(set) var maaVersionSummary = "尚未检测"
    @Published private(set) var maaEnvironmentDiagnostic: String?
    @Published private(set) var isCheckingMAAEnvironment = false
    @Published private(set) var screenCapturePermission: ScreenCapturePermission = .unchecked
    @Published private(set) var applicationUpdateState: ApplicationUpdateState = .idle
    var isApplicationUpdateWindowVisible = false
    @Published private(set) var releaseNotesCacheError: String?
    @Published private(set) var applicationUpdateRelease: SoftwareUpdateRelease?
    @Published private(set) var applicationUpdateProgress: UpdateProgress?
    private var applicationUpdateProgressID: UUID?
    @Published private(set) var releaseNotesState: ReleaseNotesCache.State = .init()
    @Published var updateDetailsRequest: UpdateDetailsRequest?
    @Published private(set) var applicationUpdateStartedAt: Date?
    @Published private(set) var applicationUpdateCheckedAt: Date?
    @Published private(set) var applicationUpdateNotice: String?
    @Published private(set) var maaUpdateActivity: MAAUpdateActivity?
    @Published private(set) var isCancellingRun = false
    @Published private(set) var notificationAuthorizationState: NotificationAuthorizationState = .notDetermined
    @Published private(set) var isRequestingNotificationAuthorization = false
    @Published private(set) var isTestingImportantNotification = false

    let directories: AppDirectories
    let currentApplicationVersion: String
    let currentApplicationBuild: String
    let applicationUpdateRepository: String
    private let configurationStore: ConfigurationStore
    private let releaseNotesService: any ReleaseNotesServing
    private let releaseNotesCache: ReleaseNotesCache
    private let bundledReleaseNotes: [ReleaseNotes]
    private let historyStore: HistoryStore
    private var historyReader = ActivityHistoryReader()
    private var historyReadNoticeID: UUID?
    private let executionStateStore: ExecutionStateStore
    private let fightStageMemoryStore: FightStageMemoryStore
    private let weeklyAnnihilationStore: WeeklyAnnihilationStore
    private let accountSanityStore: AccountSanityStore
    private var sanityReadNoticeID: UUID?
    private let launchAgentManager: LaunchAgentManager
    private let managesSystemLaunchAgents: Bool
    lazy var remoteAccess = RemoteAccessModel(
        directories: directories, manager: launchAgentManager, runner: runnerExecutableURL,
        systemIntegration: managesSystemLaunchAgents
    )
    private let softwareUpdateService: any SoftwareUpdateServing
    private let softwareUpdateResultStore: SoftwareUpdateResultStore
    private let maaMaintenanceStore: MAAMaintenanceStore
    private let importantNotificationCenter: ImportantNotificationCenter
    private let commandRunner = CommandRunner()
    private let maaEnvironmentCheck: @Sendable (String) async throws -> CommandResult
    private let configuredRunnerExecutableURL: URL?
    private let resourceProbeExecutable: URL?
    private var saveTask: Task<Void, Never>?
    private var maaEnvironmentTask: Task<Void, Never>?
    private var maaEnvironmentRequestID: UUID?
    private var workflowTask: Task<Void, Never>?
    private var automaticMAAUpdateWakeTask: Task<Void, Never>?
    private var lastMAACoreUpdateAttempt: Date?
    private var applicationUpdateTask: Task<Void, Never>?
    private var applicationUpdateRecheckPending = false
    private var isPreparingForTermination = false
    private var automaticApplicationDownloadPaused = false
    private var notificationTask: Task<Void, Never>?
    private var notificationTestTask: Task<Void, Never>?
    private var scheduleSynchronizationTask: Task<Void, Never>?
    private var applicationUpdateInstallLock: ProcessLock?
    private var scheduleSynchronizationRevision = 0
    private var didPrepareApplication = false
    private let startupNotice: String?
    private let checksForUpdatesAutomatically: Bool
    private let allowsAutomaticMAAMaintenance: Bool
    private let applicationUpdateAvailabilityValidator: (@MainActor () throws -> Void)?

    init(
        directories: AppDirectories = .init(),
        launchAgentsDirectory: URL? = nil,
        managesSystemLaunchAgents: Bool = true,
        checksForUpdatesAutomatically: Bool = true,
        allowsAutomaticMAAMaintenance: Bool = true,
        runnerExecutableURL: URL? = nil,
        resourceProbeExecutable: URL? = nil,
        applicationVersion: String = ApplicationReleaseVersion.current() ?? "开发构建",
        softwareUpdateService: (any SoftwareUpdateServing)? = nil,
        applicationUpdateAvailabilityValidator: (@MainActor () throws -> Void)? = nil,
        releaseNotesService: any ReleaseNotesServing = ReleaseNotesService(),
        maaEnvironmentCheck: @escaping @Sendable (String) async throws -> CommandResult = { path in
            try await CommandRunner().run(executable: path, arguments: ["version", "--batch"], timeout: 20)
        }
    ) {
        self.directories = directories
        self.releaseNotesService = releaseNotesService
        self.maaEnvironmentCheck = maaEnvironmentCheck
        releaseNotesCache = ReleaseNotesCache(directories: directories)
        self.checksForUpdatesAutomatically = checksForUpdatesAutomatically
        self.allowsAutomaticMAAMaintenance = allowsAutomaticMAAMaintenance
        self.applicationUpdateAvailabilityValidator = applicationUpdateAvailabilityValidator
        configuredRunnerExecutableURL = runnerExecutableURL
        self.resourceProbeExecutable = resourceProbeExecutable
        configurationStore = ConfigurationStore(directories: directories)
        historyStore = HistoryStore(directories: directories)
        executionStateStore = ExecutionStateStore(directories: directories)
        executionState = ExecutionStateStore(directories: directories).loadSnapshot()
        fightStageMemoryStore = FightStageMemoryStore(directories: directories)
        weeklyAnnihilationStore = WeeklyAnnihilationStore(directories: directories)
        accountSanityStore = AccountSanityStore(directories: directories)
        let applicationBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
            ?? "local"
        currentApplicationVersion = applicationVersion
        currentApplicationBuild = applicationBuild
        self.managesSystemLaunchAgents = managesSystemLaunchAgents
        launchAgentManager = LaunchAgentManager(
            directories: directories,
            launchAgentsDirectory: launchAgentsDirectory,
            systemIntegrationEnabled: managesSystemLaunchAgents,
            runnerIdentity: "\(applicationVersion)-\(applicationBuild)",
            applicationBundleIdentifier: Bundle.main.bundleIdentifier
        )
        applicationUpdateRepository = Bundle.main.object(forInfoDictionaryKey: "AutoMAAUpdateRepository") as? String
            ?? SoftwareUpdateService.defaultRepository
        let changelog = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        bundledReleaseNotes = ReleaseNotesMarkdown.bundledVersions(changelog, repository: applicationUpdateRepository)
        var notesState = releaseNotesCache.load()
        if let previous = notesState.lastOpenedVersion.flatMap(SoftwareVersion.init),
           let current = SoftwareVersion(applicationVersion), previous < current {
            notesState.unreadVersion = applicationVersion
        }
        notesState.lastOpenedVersion = applicationVersion
        releaseNotesState = notesState
        self.softwareUpdateService = softwareUpdateService ?? SoftwareUpdateService(
            currentVersion: currentApplicationVersion,
            repository: applicationUpdateRepository
        )
        softwareUpdateResultStore = SoftwareUpdateResultStore(directories: directories)
        maaMaintenanceStore = MAAMaintenanceStore(directories: directories)
        importantNotificationCenter = ImportantNotificationCenter()
        var startupMessages: [String] = []
        do { try releaseNotesCache.save(notesState) }
        catch { startupMessages.append("无法保存更新说明的阅读状态：\(error.localizedDescription)") }
        let configurationLoad = configurationStore.loadForApplication()
        configuration = configurationLoad.configuration
        if let notice = configurationLoad.startupNotice {
            startupMessages.append(notice)
        }
        do {
            fightStageMemory = try fightStageMemoryStore.load()
        } catch {
            fightStageMemory = .init()
            startupMessages.append("读取常规关卡记录失败：\(error.localizedDescription)")
        }
        do { weeklyAnnihilation = try weeklyAnnihilationStore.load() }
        catch {
            weeklyAnnihilation = .init()
            startupMessages.append("读取每周剿灭记录失败：\(error.localizedDescription)")
        }
        accountSanity = .init()
        startupNotice = startupMessages.isEmpty ? nil : startupMessages.joined(separator: "；")
        installedPlanIDs = launchAgentManager.installedPlanIDs
        let savedPlan = try? String(contentsOf: directories.root.appending(path: "last-plan"), encoding: .utf8)
        let initial = SidebarSelection.initial(in: configuration, preferredPlanID: savedPlan.flatMap(UUID.init(uuidString:)))
        if case let .plan(id) = initial { currentPlanID = id } else { currentPlanID = configuration.plans.first?.id }
        selection = initial
        clientsSelection = ClientWorkspaceSelectionResolver.resolved(nil, clients: configuration.clients)
        reloadHistoryEntries()
        reloadAccountSanity()
        if !ProcessLock.isHeld(at: directories.lock) {
            try? MAAConfigurationWriter(directories: directories).prepare(
                configuration,
                fightStageMemory: fightStageMemory
            )
        }
    }

    deinit {
        saveTask?.cancel()
        maaEnvironmentTask?.cancel()
        workflowTask?.cancel()
        automaticMAAUpdateWakeTask?.cancel()
        applicationUpdateTask?.cancel()
        notificationTask?.cancel()
        notificationTestTask?.cancel()
        scheduleSynchronizationTask?.cancel()
        schedulePreviewTask?.cancel()
    }

    var activeClientCount: Int {
        configuration.clients.filter(\.enabled).count
    }

    var activeAccountCount: Int {
        configuration.clients.filter(\.enabled).reduce(0) { result, client in
            result + client.accounts.filter(\.enabled).count
        }
    }

    var activeTaskCount: Int {
        configuration.plans.reduce(0) { $0 + $1.enabledTasks.count }
    }

    var activeScheduleCount: Int {
        configuration.plans.count(where: isPlanScheduleCurrent)
    }

    var isWorkflowRunning: Bool {
        isRunning || externalRunState != nil
    }

    var isMAAMaintenanceRunning: Bool {
        isRunning && runningPlanID == nil
    }

    var isExternalRunActive: Bool {
        externalRunState != nil
    }

    var canCancelRun: Bool {
        !isCancellingRun && ((isRunning && workflowTask != nil) || externalRunState?.controlIdentity != nil)
    }

    var activeRunID: UUID? {
        isRunning ? runningRunID : externalRunState?.runID
    }

    var activePlanID: UUID? {
        isRunning ? runningPlanID : externalRunState?.planID
    }

    var activePhase: RunnerPhase {
        externalRunState?.phase ?? phase
    }

    var activeStatusMessage: String {
        externalRunState?.message ?? statusMessage
    }

    var activeProgress: Double {
        externalRunState?.progress ?? progress
    }

    var supportDiagnostics: SupportDiagnostics {
        SupportDiagnostics(
            applicationVersion: currentApplicationVersion,
            applicationBuild: currentApplicationBuild,
            operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString,
            architecture: Self.currentArchitecture,
            maaVersionSummary: maaVersionSummary,
            configurationSchemaVersion: AppConfiguration.currentSchemaVersion,
            updateRepository: applicationUpdateRepository
        )
    }

    var repositoryURL: URL {
        URL(string: "https://github.com/\(applicationUpdateRepository)")!
    }

    var documentationURL: URL {
        URL(string: "https://rememorio.github.io/AutoMAA/")!
    }

    var issueReportURL: URL {
        repositoryURL
            .appending(path: "issues")
            .appending(path: "new")
            .appending(path: "choose")
    }

    var readinessIssues: [ReadinessIssue] {
        readinessIssues(for: currentPlanID)
    }

    var currentPlan: AutomationPlan? {
        guard let currentPlanID else { return nil }
        return configuration.plans.first(where: { $0.id == currentPlanID })
    }

    @Published private(set) var schedulePreviews: [URL: InfrastSchedulePreview] = [:]
    private var schedulePreviewTask: Task<Void, Never>?

    var scheduleFiles: Set<URL> {
        Set(configuration.plans.compactMap { $0.infrast.customScheduleFile })
    }

    func reloadSchedulePreviews() {
        schedulePreviewTask?.cancel()
        let files = scheduleFiles
        guard !files.isEmpty else {
            if !schedulePreviews.isEmpty { schedulePreviews = [:] }
            return
        }
        schedulePreviewTask = Task { [weak self] in
            var previews: [URL: InfrastSchedulePreview] = [:]
            for file in files {
                previews[file] = await InfrastSchedulePreview.load(from: file)
                guard !Task.isCancelled else { return }
            }
            self?.schedulePreviews = previews
        }
    }

    func readinessIssues(for planID: UUID?) -> [ReadinessIssue] {
        ConfigurationValidator.readinessProblems(
            in: configuration,
            planID: planID,
            fightStageMemory: fightStageMemory
        ) { file, index in
            try schedulePreviews[file]?.result.get().validate(shiftAt: index)
        }
    }

    func planReadiness(for planID: UUID) -> PlanReadiness {
        PlanReadiness(planID: planID, issues: readinessIssues(for: planID))
    }

    var canRun: Bool {
        canRun(planID: currentPlanID)
    }

    func selectCurrentPlan(_ planID: UUID) {
        guard configuration.plans.contains(where: { $0.id == planID }) else { return }
        currentPlanID = planID
    }

    func canRun(planID: UUID?) -> Bool {
        planRunState(planID: planID) == .ready
    }

    func planRunState(planID: UUID?) -> PlanRunState {
        let hasReadinessError = planID.map { planReadiness(for: $0).hasBlockingErrors } ?? true
        return PlanRunState.resolve(
            planID: planID,
            isRunning: isWorkflowRunning || applicationUpdateState.blocksWorkflow,
            runningPlanID: activePlanID,
            hasReadinessError: hasReadinessError
        )
    }

    func isPlanScheduleCurrent(_ plan: AutomationPlan) -> Bool {
        plan.schedule.enabled && launchAgentManager.isCurrent(runnerURL: runnerExecutableURL, plan: plan)
    }

    func scheduleConflict(planID: UUID, schedule: PlanSchedule) -> PlanScheduleConflict? {
        PlanScheduleValidator.conflict(planID: planID, schedule: schedule, among: configuration.plans)
    }

    func clientBinding(_ id: UUID) -> Binding<ClientConfiguration>? {
        guard configuration.clients.contains(where: { $0.id == id }) else { return nil }
        return Binding(
            get: { [weak self] in
                self?.configuration.clients.first(where: { $0.id == id })
                    ?? ClientConfiguration(name: "新客户端", kind: .official, appPath: "", profileName: "client", accounts: [])
            },
            set: { [weak self] newValue in
                guard let self,
                      let index = self.configuration.clients.firstIndex(where: { $0.id == id })
                else { return }
                self.configuration.clients[index] = newValue
            }
        )
    }

    func planBinding(_ id: UUID) -> Binding<AutomationPlan>? {
        guard configuration.plans.contains(where: { $0.id == id }) else { return nil }
        return Binding(
            get: { [weak self] in
                self?.configuration.plans.first(where: { $0.id == id }) ?? .lightRoutine
            },
            set: { [weak self] newValue in
                guard let self,
                      let index = self.configuration.plans.firstIndex(where: { $0.id == id })
                else { return }
                self.configuration.plans[index] = newValue
            }
        )
    }

    func accountBinding(clientID: UUID, accountID: UUID) -> Binding<AccountConfiguration>? {
        guard let clientIndex = configuration.clients.firstIndex(where: { $0.id == clientID }),
              configuration.clients[clientIndex].accounts.contains(where: { $0.id == accountID })
        else { return nil }
        return Binding(
            get: { [weak self] in
                guard let self,
                      let client = self.configuration.clients.first(where: { $0.id == clientID }),
                      let account = client.accounts.first(where: { $0.id == accountID })
                else { return AccountConfiguration(name: "账号") }
                return account
            },
            set: { [weak self] newValue in
                guard let self,
                      let ci = self.configuration.clients.firstIndex(where: { $0.id == clientID }),
                      let ai = self.configuration.clients[ci].accounts.firstIndex(where: { $0.id == accountID })
                else { return }
                self.configuration.clients[ci].accounts[ai] = newValue
            }
        )
    }

    func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            self?.saveNow(showConfirmation: false)
        }
    }

    @discardableResult
    func saveNow(showConfirmation: Bool = true) -> Bool {
        do {
            refreshExternalRunState()
            if !isWorkflowRunning,
               !ConfigurationValidator.structuralProblems(in: configuration).contains(where: { $0.severity == .error }) {
                try MAAConfigurationWriter(directories: directories).prepare(
                    configuration,
                    fightStageMemory: fightStageMemory
                )
            }
            try configurationStore.save(configuration)
            synchronizeSavedSchedulesIfNeeded()
            configurationSaveError = nil
            if showConfirmation { showFeedback("配置已保存", tone: .success) }
            return true
        } catch {
            let message = SensitiveDataRedactor.redact(
                error.localizedDescription,
                sensitiveValues: configuration.clients.flatMap { $0.accounts.map(\.accountSelector) }
            )
            configurationSaveError = message
            return false
        }
    }

    func continuation(for planID: UUID, at date: Date? = nil, roundID: UUID? = nil) -> PlanContinuation {
        PlanContinuation(configuration: configuration, planID: planID, state: executionState, history: activityEntries,
                         weeklyAnnihilation: weeklyAnnihilation, stageMemory: fightStageMemory,
                         now: date ?? currentDate, roundID: roundID)
    }

    func taskStatuses(for plan: AutomationPlan) -> PlanTaskStatusSnapshot {
        PlanTaskStatusSnapshot(plan: plan, clients: configuration.clients, state: executionState,
            entries: activityEntries, weeklyAnnihilation: weeklyAnnihilation,
            activeRun: isWorkflowRunning ? .init(planID: activePlanID, runID: activeRunID,
                phase: activePhase, isCancelling: isCancellingRun) : nil,
            now: currentDate)
    }

    func pendingWorkContext(_ step: WorkflowStep) -> String {
        guard let client = configuration.clients.first(where: { $0.id == step.clientID }),
              let account = client.accounts.first(where: { $0.id == step.accountID }) else { return "当前账号" }
        return "\(client.displayName) · \(account.displayName)"
    }

    var isFightRecoveryBusy: Bool { isWorkflowRunning || applicationUpdateState.blocksWorkflow }

    func handleRegularFightWithoutRetry(_ item: FightRecoveryItem) {
        reloadActivityHistory()
        guard !isFightRecoveryBusy,
              continuation(for: item.step.planID).fightRecoveryItems.contains(item),
              item.belongsToCurrentDay, item.canHandleRegularWithoutRetry else {
            showFeedback("作战状态已变化或仍在运行，请刷新后重新检查")
            return
        }
        do {
            executionState = try executionStateStore.handleRegularWithoutRetry(item, clients: configuration.clients)
        } catch {
            showFeedback("处理结果未保存：\(error.localizedDescription)", tone: .error)
            return
        }
        do {
            try historyStore.append(LogEntry(level: .info, message: "这次跳过该账号的常规作战",
                                         manualFightDecision: true, planID: item.step.planID,
                                         clientID: item.step.clientID, accountID: item.step.accountID, task: .fight,
                                         fightResult: executionState.fightResults?[item.step.key], roundID: item.roundID))
            showFeedback("已跳过这次常规作战")
        } catch {
            showFeedback("已跳过这次常规作战，运行记录写入失败：\(error.localizedDescription)", tone: .error)
        }
        reloadActivityHistory()
    }

    func omitFromRetryReview(_ item: FightRecoveryItem, review: FightRetryReview) {
        guard review.items.contains(item) else { return }
        handleRegularFightWithoutRetry(item)
        let current = continuation(for: review.planID)
        guard current.resumableRoundID == review.roundID, !current.retryDecisionItems.isEmpty else {
            fightRecoveryDestination = nil
            return
        }
        fightRecoveryDestination = .supplement(.init(planID: review.planID, roundID: review.roundID,
                                                     items: current.retryDecisionItems))
    }

    func confirmWeeklyAnnihilation(_ item: FightRecoveryItem) {
        reloadActivityHistory()
        let step = item.step
        guard !isFightRecoveryBusy, item.canConfirmWeeklyCompletion,
              continuation(for: step.planID).fightRecoveryItems.contains(item) else {
            showFeedback("本周剿灭的记录已变化或仍在运行，请稍后再试")
            return
        }
        guard let client = configuration.clients.first(where: { $0.id == step.clientID }),
              client.accounts.contains(where: { $0.id == step.accountID }) else {
            showFeedback("账号配置已变化，请刷新后重新检查")
            return
        }
        do {
            weeklyAnnihilation = try weeklyAnnihilationStore.confirmComplete(item, client: client)
            reloadActivityHistory()
            showFeedback("已记录本周剿灭完成；后续运行将继续尚未完成的日常")
        } catch {
            showFeedback("确认未保存：\(error.localizedDescription)", tone: .error)
        }
    }

    func runPlan(_ planID: UUID, request: WorkflowRunRequest = .newRound,
                 decision: FightRetryReview? = nil, includedSteps: Set<WorkflowStep> = []) {
        reloadActivityHistory()
        let issues = ConfigurationValidator.readinessProblems(in: configuration, planID: planID,
                                                              fightStageMemory: fightStageMemory)
        guard !isWorkflowRunning, !applicationUpdateState.blocksWorkflow,
              !issues.contains(where: { $0.severity == .error }) else {
            showFeedback(issues.first(where: { $0.severity == .error })?.message ?? "当前方案无法运行", tone: .error)
            return
        }
        var authorized: [FightRecoveryItem] = []
        if case let .resume(roundID) = request {
            let remaining = continuation(for: planID)
            guard remaining.resumableRoundID == roundID else {
                showFeedback("本轮已结束或剩余任务已变化")
                return
            }
            let current = FightRetryReview(planID: planID, roundID: roundID, items: remaining.retryDecisionItems)
            if let decision {
                guard current == decision else {
                    showFeedback("作战记录已更新，请重新选择")
                    return
                }
                authorized = current.items.filter { includedSteps.contains($0.step) }
            } else if remaining.needsChoiceToContinue {
                fightRecoveryDestination = .supplement(current)
                return
            }
        }
        selectCurrentPlan(planID)
        guard saveNow(showConfirmation: false) else { return }
        isRunning = true
        isCancellingRun = false
        runningPlanID = planID
        runningRunID = nil
        lastReport = nil
        progress = 0
        phase = .preparing
        statusMessage = "正在准备运行"
        let snapshot = configuration
        let notificationCenter = importantNotificationCenter
        let push = WorkflowPush(configuration: snapshot, planID: planID, scheduled: false,
                                directories: directories, runner: runnerExecutableURL)
        let noticeSink: WorkflowRunner.NoticeSink?
        if snapshot.notifications.importantEventsEnabled {
            noticeSink = { @MainActor @Sendable notices, planID in
                await notificationCenter.post(notices: notices, planID: planID)
            }
        } else {
            noticeSink = nil
        }
        let runner = WorkflowRunner(
            directories: directories,
            resourceProbeExecutable: resourceProbeExecutable,
            noticeSink: noticeSink
        ) { [weak self] event in
            self?.consume(event)
        }
        workflowTask = Task { [weak self] in
            let report = await runner.run(snapshot, planID: planID, request: request, includingUncertainFights: authorized,
                                          signal: push?.receive)
            guard let self else { return }
            self.lastReport = report
            let completedRunID = self.runningRunID
            self.isRunning = false
            self.isCancellingRun = false
            self.runningPlanID = nil
            self.runningRunID = nil
            self.workflowTask = nil
            self.reloadActivityHistory()
            self.archiveFollowedActivity(runID: completedRunID, planID: planID)
            self.reloadFightStageMemory()
            _ = self.saveNow(showConfirmation: false)
            await self.postImportantNotification(for: report, planID: planID)
            self.notifyWorkflowResult(report, planID: planID, runID: completedRunID)
            self.resumeAutomaticApplicationUpdateIfNeeded()
            self.resumeAutomaticMAAUpdateIfNeeded()
            await push?.finish()
        }
    }

    var commandPlanID: UUID? {
        switch selection {
        case .overview:
            if isWorkflowRunning { return activePlanID }
            return configuration.plans.first(where: { $0.id == currentPlanID })?.id ?? configuration.plans.first?.id
        case let .plan(id): return id
        case .activity, .client, .clients, .account: return nil
        }
    }

    var canStartSelectedPlan: Bool {
        canRun(planID: commandPlanID)
    }

    func runSelectedPlan() {
        guard let planID = commandPlanID else { return }
        runPlan(planID)
    }

    var resumeTarget: PlanResumeTarget? {
        guard let planID = commandPlanID, canRun(planID: planID) else { return nil }
        return resumeProgress(for: planID)?.target
    }

    func resumeProgress(for planID: UUID) -> (target: PlanResumeTarget, continuation: PlanContinuation)? {
        let progress = continuation(for: planID)
        guard let roundID = progress.resumableRoundID else { return nil }
        return (PlanResumeTarget(planID: planID, roundID: roundID), progress)
    }

    func resume(_ target: PlanResumeTarget) {
        guard commandPlanID == target.planID else { return }
        runPlan(target.planID, request: .resume(roundID: target.roundID))
    }

    func hotUpdate() {
        startMAAUpdate(.resources)
    }

    func prepareApplication() {
        guard !didPrepareApplication else { return }
        didPrepareApplication = true
        remoteAccess.restore()
        reloadActivityHistory()
        synchronizeSchedules()
        refreshNotificationAuthorization()
        if let startupNotice {
            showFeedback(startupNotice, tone: .warning)
        }
        if let result = softwareUpdateResultStore.loadAndClear() {
            if softwareUpdateService.requiresLocalSigning {
                let cache = PreparedSoftwareUpdateStore(directories: directories, repository: applicationUpdateRepository)
                if let update = try? cache.load(), update.release.version.description == result.version {
                    cache.clear()
                }
            }
            applicationUpdateState = result.status == .success ? .upToDate : .failed(result.message)
            if result.status == .success {
                releaseNotesState.unreadVersion = currentApplicationVersion
                persistReleaseNotes()
            }
            showFeedback(result.message, tone: result.status == .success ? .success : .error,
                         style: .toast, action: .applicationUpdate)
            refreshMAAStatus()
            resumeAutomaticMAAUpdateIfNeeded()
            return
        }
        refreshMAAStatus()
        if checksForUpdatesAutomatically {
            restorePreparedApplicationUpdateOrCheck()
        } else {
            resumeAutomaticMAAUpdateIfNeeded()
        }
    }

    func setImportantNotificationsEnabled(_ enabled: Bool) {
        configuration.notifications.importantEventsEnabled = enabled
        scheduleSave()
        if enabled {
            requestNotificationAuthorization()
        } else {
            refreshNotificationAuthorization()
        }
    }

    func refreshScreenCapturePermission(check: () -> Bool = { ScreenCaptureAccess.isGranted() }) {
        if check() {
            screenCapturePermission = .granted
        } else if screenCapturePermission != .needsSettings {
            screenCapturePermission = .notGranted
        }
    }

    func requestScreenCapturePermission(
        check: () -> Bool = { ScreenCaptureAccess.isGranted() },
        request: @MainActor () -> Bool = { ScreenCaptureAccess.request() }
    ) {
        guard !isWorkflowRunning, !applicationUpdateState.blocksWorkflow else { return }
        refreshScreenCapturePermission(check: check)
        guard screenCapturePermission == .notGranted else { return }
        _ = request()
        // System Settings may display an older build's grant until the app is added again.
        screenCapturePermission = check() ? .granted : .needsSettings
    }

    func requestNotificationAuthorization() {
        notificationTask?.cancel()
        isRequestingNotificationAuthorization = true
        notificationTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isRequestingNotificationAuthorization = false
                self.notificationTask = nil
            }
            do {
                let state = try await self.importantNotificationCenter.requestAuthorization()
                guard !Task.isCancelled else { return }
                self.notificationAuthorizationState = state
            } catch {
                guard !Task.isCancelled else { return }
                self.notificationAuthorizationState = await self.importantNotificationCenter.authorizationState()
                self.showFeedback("无法请求通知权限：\(error.localizedDescription)", tone: .error, destination: .settings(.general))
            }
        }
    }

    func refreshNotificationAuthorization() {
        notificationTask?.cancel()
        notificationTask = Task { [weak self] in
            guard let self else { return }
            let state = await self.importantNotificationCenter.authorizationState()
            guard !Task.isCancelled else { return }
            self.notificationAuthorizationState = state
            self.notificationTask = nil
        }
    }

    func savePushSettings(_ settings: PushSettings?, for provider: PushProvider) -> Bool {
        guard !isWorkflowRunning else { return false }
        var candidate = configuration
        candidate.notifications[provider] = settings
        if persistEditorCandidate(candidate) != nil {
            showFeedback("未能保存推送设置，请检查配置目录后重试。", tone: .error, destination: .settings(.general))
            return false
        }
        return true
    }

    func applyPushSettings(for provider: PushProvider, previous: PushSettings?, credentials: PushCredentials?,
                           events: Set<PushEvent>, remove: Bool) async throws {
        guard !isWorkflowRunning, configuration.notifications[provider] == previous,
              remove || (!events.isEmpty && (previous != nil || credentials != nil)) else {
            throw CocoaError(.fileWriteUnknown)
        }
        var next = previous
        next?.events = events
        if remove {
            next = nil
        } else if let credentials {
            let new = PushSettings(enabled: previous?.enabled ?? true, events: events)
            let service = PushService(provider: provider, runner: runnerExecutableURL, credentialID: new.credentialID)
            try await service.save(credentials)
            do {
                try await service.test()
            } catch {
                await removePushCredentials(new, for: provider)
                throw error
            }
            next = new
        }
        guard configuration.notifications[provider] == previous, savePushSettings(next, for: provider) else {
            if let next, previous?.credentialID != next.credentialID { await removePushCredentials(next, for: provider) }
            throw CocoaError(.fileWriteUnknown)
        }
        if let previous, previous.credentialID != next?.credentialID { await removePushCredentials(previous, for: provider) }
    }

    private func removePushCredentials(_ settings: PushSettings, for provider: PushProvider) async {
        do { try await PushService(provider: provider, runner: runnerExecutableURL, credentialID: settings.credentialID).remove() }
        catch {
            showFeedback("旧凭据未能清除，请在“钥匙串访问”中检查 AutoMAA · \(provider.name) 条目。",
                         tone: .warning, destination: .settings(.general))
        }
    }

    func testImportantNotification() {
        guard !isTestingImportantNotification else { return }
        guard configuration.notifications.importantEventsEnabled else {
            showFeedback("请先开启重要通知", destination: .settings(.general))
            return
        }
        guard FileManager.default.isExecutableFile(atPath: runnerExecutableURL.path) else {
            showFeedback("找不到后台 Runner，无法测试定时通知", tone: .error, destination: .settings(.general))
            return
        }
        isTestingImportantNotification = true
        notificationTestTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isTestingImportantNotification = false
                self.notificationTestTask = nil
            }
            do {
                let result = try await self.commandRunner.run(
                    executable: self.runnerExecutableURL.path,
                    arguments: ["--test-notification"],
                    timeout: 15
                )
                guard !Task.isCancelled else { return }
                self.refreshNotificationAuthorization()
                if result.succeeded {
                    self.showFeedback("后台测试通知已发送", destination: .settings(.general))
                } else if result.timedOut {
                    self.showFeedback("等待后台 Runner 超时，未能确认通知是否送达", tone: .warning, destination: .settings(.general))
                } else {
                    let message = result.combinedOutput.isEmpty ? "未知错误" : result.combinedOutput
                    self.showFeedback("后台测试通知未送达：\(String(message.prefix(180)))", tone: .warning, destination: .settings(.general))
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.showFeedback("无法测试后台通知：\(error.localizedDescription)", tone: .error, destination: .settings(.general))
            }
        }
    }

    private func postImportantNotification(for report: WorkflowReport, planID: UUID) async {
        guard configuration.notifications.importantEventsEnabled else { return }
        let state = await importantNotificationCenter.authorizationState()
        notificationAuthorizationState = state
        let result = await importantNotificationCenter.post(
            report: report,
            planID: planID
        )
        recordNotificationFailure(result, planID: planID)
    }

    private func recordNotificationFailure(_ result: NotificationDeliveryResult, planID: UUID) {
        guard let failure = result.failureDescription else { return }
        let runID = activityEntries.last(where: { $0.planID == planID && !$0.isManualFightDecision })?.runID
        let entry = LogEntry(
            level: .warning,
            message: "重要通知未送达：\(failure)",
            runID: runID,
            phase: .completed,
            progress: 1,
            planID: planID
        )
        do {
            try historyStore.append(entry)
        } catch {
            showFeedback("\(entry.message)。运行记录写入失败：\(error.localizedDescription)", tone: .error)
        }
        activityEntries.append(entry)
        if activityEntries.count > 1_000 { activityEntries.removeFirst(activityEntries.count - 1_000) }
    }

    func refreshMAAStatus() {
        guard !isCheckingMAAEnvironment else { return }
        let path = configuration.cliPath
        guard FileManager.default.isExecutableFile(atPath: path) else {
            maaEnvironmentDiagnostic = nil
            maaVersionSummary = "未找到 maa-cli"
            return
        }
        let requestID = UUID()
        maaEnvironmentRequestID = requestID
        isCheckingMAAEnvironment = true
        maaEnvironmentTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await self.maaEnvironmentCheck(path)
                guard self.maaEnvironmentRequestID == requestID, self.configuration.cliPath == path else { return }
                let output = SensitiveDataRedactor.redact(result.combinedOutput)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if result.timedOut || result.cancelled {
                    self.maaVersionSummary = result.timedOut ? "检测失败：检测超时" : "检测已取消"
                    self.maaEnvironmentDiagnostic = output.isEmpty ? nil : output
                } else if result.succeeded, !output.isEmpty {
                    self.maaVersionSummary = output
                    self.maaEnvironmentDiagnostic = nil
                } else {
                    let reason = result.exitCode == 0 ? "未返回版本" : "退出码 \(result.exitCode)"
                    self.recordMAAEnvironmentFailure(output, reason: reason)
                }
            } catch {
                guard self.maaEnvironmentRequestID == requestID, self.configuration.cliPath == path else { return }
                self.recordMAAEnvironmentFailure(SensitiveDataRedactor.redact(error.localizedDescription))
            }
            self.isCheckingMAAEnvironment = false
            self.maaEnvironmentTask = nil
            self.maaEnvironmentRequestID = nil
        }
    }

    private func recordMAAEnvironmentFailure(_ output: String, reason: String = "无法读取版本") {
        let inline = !output.isEmpty && output.count <= 100 && !output.contains(where: \.isNewline)
        maaVersionSummary = "检测失败：" + (inline ? output : reason)
        maaEnvironmentDiagnostic = inline || output.isEmpty ? nil : output
    }

    private func invalidateMAAEnvironment() {
        maaEnvironmentTask?.cancel()
        maaEnvironmentTask = nil
        maaEnvironmentRequestID = nil
        isCheckingMAAEnvironment = false
        maaVersionSummary = "尚未检测"
        maaEnvironmentDiagnostic = nil
    }

    func updateMAACore(channel: MAAUpdateChannel = .stable) {
        startMAAUpdate(.core(channel))
    }

    var currentApplicationNotes: ReleaseNotes {
        applicationNotes(version: currentApplicationVersion)
    }

    var latestMAAUpdateInformation: MAAUpdateInformation? {
        activityEntries.lazy.reversed().compactMap(\.updateInformation).first { $0.after != nil }
    }

    func showApplicationNotes(currentVersion: Bool = false) {
        updateDetailsRequest = applicationNotesRequest(currentVersion: currentVersion)
    }

    func applicationNotesRequest(currentVersion: Bool = false) -> UpdateDetailsRequest {
        let version = currentVersion ? currentApplicationVersion : applicationUpdateRelease?.version.description ?? currentApplicationVersion
        if version == currentApplicationVersion, releaseNotesState.unreadVersion != nil {
            releaseNotesState.unreadVersion = nil
            persistReleaseNotes()
        }
        return .application(version)
    }

    func initialReleaseNotes(for request: UpdateDetailsRequest) -> [ReleaseNotes] {
        switch request {
        case let .application(version):
            let targetNotes = applicationNotes(version: version)
            guard let current = SoftwareVersion(currentApplicationVersion), let target = SoftwareVersion(version), target > current else {
                return [targetNotes]
            }
            let prefix = "https://github.com/\(applicationUpdateRepository)/releases/"
            let intermediate = releaseNotesState.releases.filter {
                guard $0.pageURL?.absoluteString.hasPrefix(prefix) == true, let version = SoftwareVersion($0.version) else { return false }
                return version > current && version < target
                    && (current.isPrerelease || target.isPrerelease || !version.isPrerelease)
            }.sorted { (SoftwareVersion($0.version) ?? current) > (SoftwareVersion($1.version) ?? current) }
            return [targetNotes] + intermediate
        case let .maa(information):
            let version = information.coreVersionForNotes
            return releaseNotesState.releases.filter {
                ($0.version == version && information.manifestURL != nil && $0.sourceURL == information.manifestURL)
                    || (information.resourceComparisonURL != nil && $0.sourceURL == information.resourceComparisonURL)
            }
        case .maaLatest:
            return []
        }
    }

    func resolvedUpdateDetails(_ request: UpdateDetailsRequest) -> UpdateDetailsRequest {
        guard case let .maa(information) = request else { return request }
        if let current = maaUpdateActivity?.information, current.id == information.id { return .maa(current) }
        let recorded = activityEntries.reversed().compactMap(\.updateInformation).first { $0.id == information.id }
        return .maa(recorded ?? information)
    }

    func loadReleaseNotes(for request: UpdateDetailsRequest) async throws -> ReleaseNotesCollection {
        let result: ReleaseNotesCollection
        switch request {
        case let .application(version):
            if version == currentApplicationVersion, !currentApplicationNotes.body.isEmpty {
                return .init(releases: [currentApplicationNotes])
            }
            result = try await releaseNotesService.application(repository: applicationUpdateRepository,
                                                               from: currentApplicationVersion, through: version)
        case let .maa(information):
            var releases: [ReleaseNotes] = []
            var notices: [String] = []
            if let url = information.manifestURL, let version = information.coreVersionForNotes {
                do {
                    let core = try await releaseNotesService.maa(manifestURL: url, version: version)
                    releases += core.releases
                    if let notice = core.notice { notices.append(notice) }
                } catch {
                    try Task.checkCancellation()
                    notices.append("MAA 发布说明暂不可用：\(ReleaseNotesError.message(for: error))")
                }
            } else if information.manifestURL != nil {
                notices.append("未取得本次实际启用的引擎版本，无法匹配对应发布说明。")
            }
            if let comparison = information.resourceComparisonURL {
                do {
                    let resources = try await releaseNotesService.resources(comparisonURL: comparison)
                    releases += resources.releases
                    if let notice = resources.notice { notices.append(notice) }
                } catch {
                    try Task.checkCancellation()
                    notices.append("识别数据变更说明暂不可用：\(ReleaseNotesError.message(for: error))")
                }
            }
            result = .init(releases: releases, notice: notices.isEmpty ? nil : notices.joined(separator: "\n"))
        case let .maaLatest(channel):
            result = try await releaseNotesService.latestMAA(cliPath: configuration.cliPath, directories: directories, channel: channel,
                                                           cachedNotes: releaseNotesState.releases)
        }
        try Task.checkCancellation()
        rememberReleaseNotes(result.releases)
        return result
    }

    private func applicationNotes(version: String) -> ReleaseNotes {
        if applicationUpdateRelease?.version.description == version, let notes = applicationUpdateRelease?.notes { return notes }
        let prefix = "https://github.com/\(applicationUpdateRepository)/releases/"
        if let cached = releaseNotesState.releases.first(where: { $0.version == version && $0.pageURL?.absoluteString.hasPrefix(prefix) == true && !$0.body.isEmpty }) {
            return cached
        }
        if let bundled = bundledReleaseNotes.first(where: { $0.version == version }) { return bundled }
        return .init(version: version, body: "", pageURL: URL(string: "\(prefix)tag/v\(version)"))
    }

    private func rememberApplicationRelease(_ release: SoftwareUpdateRelease) {
        applicationUpdateRelease = release
        rememberReleaseNotes([release.notes])
    }

    private func rememberReleaseNotes(_ releases: [ReleaseNotes]) {
        let ids = Set(releases.map(\.id))
        releaseNotesState.releases = Array((releases + releaseNotesState.releases.filter { !ids.contains($0.id) }).prefix(40))
        persistReleaseNotes()
    }

    private func persistReleaseNotes() {
        do {
            try releaseNotesCache.save(releaseNotesState)
            releaseNotesCacheError = nil
        } catch {
            releaseNotesCacheError = "更新说明未能缓存在本机："
                + SensitiveDataRedactor.redact(error.localizedDescription)
        }
    }

    private func startMAAUpdate(_ component: MAAComponentUpdate, automatic: Bool = false) {
        reloadActivityHistory()
        guard !isWorkflowRunning, !applicationUpdateState.blocksWorkflow else { return }
        guard FileManager.default.isExecutableFile(atPath: configuration.cliPath) else {
            maaEnvironmentDiagnostic = nil
            maaVersionSummary = "未找到可执行的 maa-cli，请检查路径。"
            return
        }
        if case .core = component { recordMAACoreUpdateAttempt() }
        isRunning = true
        isCancellingRun = false
        runningPlanID = nil
        runningRunID = nil
        progress = 0
        phase = .preparing
        maaUpdateActivity = .init(component: component, automatic: automatic)
        statusMessage = "正在准备更新\(component.title)"
        let cliPath = configuration.cliPath
        let runner = WorkflowRunner(
            directories: directories,
            resourceProbeExecutable: resourceProbeExecutable,
            updateProgressSink: { [weak self] update in
                guard let self, self.maaUpdateActivity?.isFinished == false,
                      !self.isCancellingRun else { return }
                self.maaUpdateActivity?.progress = update
            }
        ) { [weak self] event in
            self?.consume(event)
        }
        workflowTask = Task { [weak self] in
            switch component {
            case .resources:
                _ = await runner.hotUpdate(cliPath: cliPath)
            case let .core(channel):
                _ = await runner.updateCore(cliPath: cliPath, channel: channel,
                                                    context: automatic ? .automatic : .manual)
            }
            guard let self else { return }
            self.isRunning = false
            self.isCancellingRun = false
            self.runningRunID = nil
            self.workflowTask = nil
            self.refreshMAAStatus()
            self.resumeAutomaticApplicationUpdateIfNeeded()
            self.resumeAutomaticMAAUpdateIfNeeded()
        }
    }

    func setAutomaticMAAUpdatesEnabled(_ enabled: Bool) {
        configuration.maaUpdates.automaticallyUpdatesCoreAndResources = enabled
        scheduleSave()
        if enabled {
            resumeAutomaticMAAUpdateIfNeeded()
        } else {
            automaticMAAUpdateWakeTask?.cancel()
            automaticMAAUpdateWakeTask = nil
        }
    }

    private func synchronizeSchedules() {
        enqueueScheduleSynchronization(debounce: false)
    }

    private func restorePreparedApplicationUpdateOrCheck() {
        guard !applicationUpdateState.isBusy else { return }
        applicationUpdateState = .restoring
        applicationUpdateStartedAt = Date()
        applicationUpdateTask = Task { [weak self] in
            guard let self else { return }
            do {
                let prepared = try await self.softwareUpdateService.restorePreparedUpdate(
                    directories: self.directories, channel: self.configuration.applicationUpdates.channel)
                try Task.checkCancellation()
                if let prepared, self.allowsApplicationUpdate(prepared.release) {
                    self.rememberApplicationRelease(prepared.release)
                    self.applicationUpdateState = .ready(prepared)
                } else if self.isPreparingForTermination {
                    self.applicationUpdateRecheckPending = true
                    self.applicationUpdateState = .idle
                } else {
                    self.applicationUpdateState = .checking
                    self.applicationUpdateStartedAt = Date()
                    await self.performApplicationUpdateCheck()
                }
            } catch {
                if Task.isCancelled || error is CancellationError {
                    self.applicationUpdateState = .idle
                    self.applicationUpdateNotice = "已取消检查，可随时重新检查。"
                } else {
                    self.applicationUpdateState = .failed(error.localizedDescription, retry: .validateCache)
                }
            }
            self.completeApplicationUpdateOperation()
        }
    }

    private func performApplicationUpdateCheck() async {
        do {
            let release = try await softwareUpdateService.check(channel: configuration.applicationUpdates.channel)
            try Task.checkCancellation()
            applicationUpdateCheckedAt = Date()
            if let release {
                guard allowsApplicationUpdate(release) else {
                    throw SoftwareUpdateError.invalidRelease("候选版本不符合当前更新通道或没有更新")
                }
                rememberApplicationRelease(release)
                applicationUpdateState = .available(release)
                if configuration.applicationUpdates.automaticallyDownloadsUpdates
                    && !automaticApplicationDownloadPaused && !isPreparingForTermination {
                    if !isWorkflowRunning {
                        await prepareApplicationUpdate(release)
                    }
                }
            } else {
                applicationUpdateRelease = nil
                applicationUpdateState = .upToDate
            }
        } catch is CancellationError {
            applicationUpdateState = .idle
            applicationUpdateNotice = "已取消检查，可随时重新检查。"
        } catch {
            if Task.isCancelled {
                applicationUpdateState = .idle
                applicationUpdateNotice = "已取消检查，可随时重新检查。"
                return
            }
            applicationUpdateState = .failed(error.localizedDescription)
        }
    }

    private func prepareApplicationUpdate(_ release: SoftwareUpdateRelease) async {
        guard allowsApplicationUpdate(release) else { return }
        applicationUpdateNotice = nil
        rememberApplicationRelease(release)
        let progressID = UUID()
        applicationUpdateProgressID = progressID
        applicationUpdateProgress = nil
        defer {
            if applicationUpdateProgressID == progressID {
                applicationUpdateProgressID = nil
                applicationUpdateProgress = nil
            }
        }
        do {
            try validateAutomaticUpdateAvailability()
            try Task.checkCancellation()
            applicationUpdateState = .downloading(release)
            applicationUpdateStartedAt = Date()
            let prepared = try await softwareUpdateService.prepare(
                release, directories: directories, channel: configuration.applicationUpdates.channel
            ) { [weak self] update in
                await self?.receiveApplicationUpdateProgress(update, id: progressID)
            }
            try Task.checkCancellation()
            applicationUpdateState = .ready(prepared)
        } catch is CancellationError {
            applicationUpdateState = .available(release)
            applicationUpdateNotice = "下载已取消，可以稍后重新下载。"
        } catch {
            if Task.isCancelled {
                applicationUpdateState = .available(release)
                applicationUpdateNotice = "下载已取消，可以稍后重新下载。"
                return
            }
            applicationUpdateState = .failed(error.localizedDescription, retry: .download(release))
        }
    }

    private func receiveApplicationUpdateProgress(_ update: UpdateProgress, id: UUID) {
        guard applicationUpdateProgressID == id,
              case .downloading = applicationUpdateState else { return }
        applicationUpdateProgress = update
    }

    private func resumeAutomaticApplicationUpdateIfNeeded() {
        guard !isPreparingForTermination, configuration.applicationUpdates.automaticallyDownloadsUpdates,
              !automaticApplicationDownloadPaused,
              !isWorkflowRunning,
              applicationUpdateTask == nil,
              case let .available(release) = applicationUpdateState
        else { return }
        downloadApplicationUpdate(release)
    }

    private func resumeAutomaticMAAUpdateIfNeeded(now: Date = Date()) {
        automaticMAAUpdateWakeTask?.cancel()
        automaticMAAUpdateWakeTask = nil
        guard !isPreparingForTermination, allowsAutomaticMAAMaintenance,
              configuration.maaUpdates.automaticallyUpdatesCoreAndResources,
              workflowTask == nil,
              applicationUpdateTask == nil,
              !applicationUpdateState.isBusy,
              !isWorkflowRunning
        else { return }

        let persistedAttempt = maaMaintenanceStore.load().lastCoreUpdateAttempt
        let lastAttempt = [persistedAttempt, lastMAACoreUpdateAttempt].compactMap { $0 }.max()
        let nextAttempt = AutomaticMAAUpdatePolicy.nextAttemptDate(
            lastAttempt: lastAttempt,
            now: now
        )
        guard nextAttempt <= now else {
            scheduleAutomaticMAAUpdateWake(at: nextAttempt, now: now)
            return
        }

        let nextScheduledRun = configuration.plans.compactMap {
            PlanScheduleFormatter.nextRunDate($0.schedule, after: now)
        }.min()
        guard AutomaticMAAUpdatePolicy.canStart(
            enabled: true,
            lastAttempt: lastAttempt,
            nextScheduledRun: nextScheduledRun,
            now: now
        ) else {
            if let nextScheduledRun {
                scheduleAutomaticMAAUpdateWake(
                    at: nextScheduledRun.addingTimeInterval(
                        AutomaticMAAUpdatePolicy.scheduledRunSafetyWindow
                    ),
                    now: now
                )
            }
            return
        }
        guard !ProcessLock.isHeld(at: directories.lock) else {
            scheduleAutomaticMAAUpdateWake(at: now.addingTimeInterval(15 * 60), now: now)
            return
        }
        guard FileManager.default.isExecutableFile(atPath: configuration.cliPath) else {
            scheduleAutomaticMAAUpdateWake(at: now.addingTimeInterval(60 * 60), now: now)
            return
        }

        startMAAUpdate(.core(.stable), automatic: true)
    }

    private func scheduleAutomaticMAAUpdateWake(at date: Date, now: Date) {
        guard configuration.maaUpdates.automaticallyUpdatesCoreAndResources else { return }
        let delay = max(1, date.timeIntervalSince(now))
        automaticMAAUpdateWakeTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.automaticMAAUpdateWakeTask = nil
            self.resumeAutomaticMAAUpdateIfNeeded()
        }
    }

    private func recordMAACoreUpdateAttempt(at date: Date = Date()) {
        lastMAACoreUpdateAttempt = date
        try? maaMaintenanceStore.save(.init(lastCoreUpdateAttempt: date))
    }

    func checkForApplicationUpdateIfNeeded() {
        switch applicationUpdateState {
        case .idle, .upToDate, .failed(_, .check): checkForApplicationUpdate()
        default: break
        }
    }

    func checkForApplicationUpdate() {
        guard !applicationUpdateState.isBusy else { return }
        applicationUpdateNotice = nil
        automaticApplicationDownloadPaused = false
        restorePreparedApplicationUpdateOrCheck()
    }

    func retryApplicationUpdate() {
        guard case let .failed(_, retry) = applicationUpdateState else { return }
        switch retry {
        case .check, .validateCache: checkForApplicationUpdate()
        case let .download(release): downloadApplicationUpdate(release)
        }
    }

    private func allowsApplicationUpdate(_ release: SoftwareUpdateRelease) -> Bool {
        configuration.applicationUpdates.channel.allows(release, currentVersion: currentApplicationVersion)
    }

    var canChangeApplicationUpdateChannel: Bool {
        if case .installing = applicationUpdateState { return false }
        return !isPreparingForTermination
    }

    var applicationUpdateChannelDescription: String {
        configuration.applicationUpdates.receivesPrereleaseUpdates ? "正式版与预发布版" : "仅正式版"
    }

    var applicationUpdateCurrentStatus: String {
        if !configuration.applicationUpdates.receivesPrereleaseUpdates,
           SoftwareVersion(currentApplicationVersion)?.isPrerelease == true {
            return "暂无更新的正式版本"
        }
        return "已是最新版本"
    }

    func setPrereleaseApplicationUpdatesEnabled(_ enabled: Bool) {
        guard canChangeApplicationUpdateChannel,
              configuration.applicationUpdates.receivesPrereleaseUpdates != enabled else { return }
        configuration.applicationUpdates.receivesPrereleaseUpdates = enabled
        scheduleSave()
        applicationUpdateRecheckPending = true
        applicationUpdateRelease = nil
        applicationUpdateCheckedAt = nil
        applicationUpdateNotice = nil
        applicationUpdateProgressID = nil
        applicationUpdateProgress = nil
        if let applicationUpdateTask {
            applicationUpdateState = .cancelling
            applicationUpdateTask.cancel()
        } else {
            completeApplicationUpdateOperation()
        }
    }

    private func completeApplicationUpdateOperation() {
        applicationUpdateTask = nil
        applicationUpdateStartedAt = nil
        if applicationUpdateRecheckPending {
            // Wait for the old operation to exit before touching its manifest or starting another download.
            let store = PreparedSoftwareUpdateStore(directories: directories, repository: applicationUpdateRepository)
            do {
                if let prepared = try store.load(), !allowsApplicationUpdate(prepared.release) { store.clear() }
            } catch {
                store.clear()
            }
            applicationUpdateRelease = nil
            applicationUpdateNotice = nil
            automaticApplicationDownloadPaused = false
            applicationUpdateState = .idle
            if !isPreparingForTermination {
                applicationUpdateRecheckPending = false
                restorePreparedApplicationUpdateOrCheck()
            }
        } else {
            remindApplicationUpdateIfNeeded()
            resumeAutomaticApplicationUpdateIfNeeded()
            resumeAutomaticMAAUpdateIfNeeded()
        }
    }

    func setTerminationPreparationActive(_ active: Bool) {
        isPreparingForTermination = active
        if active {
            automaticMAAUpdateWakeTask?.cancel()
            automaticMAAUpdateWakeTask = nil
        } else if applicationUpdateRecheckPending && applicationUpdateTask == nil {
            completeApplicationUpdateOperation()
        } else {
            resumeAutomaticApplicationUpdateIfNeeded()
            resumeAutomaticMAAUpdateIfNeeded()
        }
    }

    func setAutomaticApplicationUpdatesEnabled(_ enabled: Bool) {
        configuration.applicationUpdates.automaticallyDownloadsUpdates = enabled
        scheduleSave()
        if enabled {
            automaticApplicationDownloadPaused = false
            resumeAutomaticApplicationUpdateIfNeeded()
        }
    }

    func downloadApplicationUpdate(_ release: SoftwareUpdateRelease) {
        reloadActivityHistory()
        guard !isWorkflowRunning, !applicationUpdateState.isBusy, allowsApplicationUpdate(release) else { return }
        automaticApplicationDownloadPaused = false
        applicationUpdateState = .downloading(release)
        applicationUpdateStartedAt = Date()
        applicationUpdateTask = Task { [weak self] in
            guard let self else { return }
            await self.prepareApplicationUpdate(release)
            self.completeApplicationUpdateOperation()
        }
    }

    func cancelApplicationUpdate() {
        guard applicationUpdateState.canCancel else { return }
        automaticApplicationDownloadPaused = true
        applicationUpdateState = .cancelling
        applicationUpdateProgress = nil
        applicationUpdateTask?.cancel()
    }

    func restartAndInstallApplicationUpdate(_ prepared: PreparedSoftwareUpdate) {
        reloadActivityHistory()
        guard !isWorkflowRunning, !applicationUpdateState.isBusy,
              case let .ready(current) = applicationUpdateState, current == prepared,
              allowsApplicationUpdate(prepared.release) else { return }
        guard saveNow(showConfirmation: false) else { return }
        guard softwareUpdateService.requiresLocalSigning else {
            launchApplicationUpdater(prepared)
            return
        }
        applicationUpdateState = .downloading(prepared.release)
        applicationUpdateStartedAt = Date()
        applicationUpdateProgress = .init(message: "正在重新核对发布包并使用本机开发证书签名…")
        applicationUpdateTask = Task { [weak self] in
            guard let self else { return }
            defer {
                applicationUpdateProgress = nil
                completeApplicationUpdateOperation()
            }
            do {
                let signed = try await softwareUpdateService.prepareSignedApplication(
                    prepared, channel: configuration.applicationUpdates.channel)
                var handedOff = false
                defer {
                    if !handedOff { try? FileManager.default.removeItem(at: signed.workingDirectory) }
                }
                try Task.checkCancellation()
                reloadActivityHistory()
                guard !isWorkflowRunning, !isPreparingForTermination, allowsApplicationUpdate(prepared.release),
                      signed.release == prepared.release, saveNow(showConfirmation: false) else {
                    applicationUpdateState = .ready(prepared)
                    return
                }
                launchApplicationUpdater(signed)
                if case .installing = applicationUpdateState { handedOff = true }
            } catch {
                if Task.isCancelled || error is CancellationError {
                    applicationUpdateState = .ready(prepared)
                    applicationUpdateNotice = "已取消安装，保留已下载的更新。"
                    return
                }
                switch error {
                case SoftwareUpdateError.invalidRelease:
                    PreparedSoftwareUpdateStore(directories: directories, repository: applicationUpdateRepository).clear()
                    applicationUpdateState = .failed(error.localizedDescription)
                case SoftwareUpdateError.invalidDownload, SoftwareUpdateError.checksumMismatch:
                    applicationUpdateState = .failed(error.localizedDescription, retry: .download(prepared.release))
                default:
                    applicationUpdateState = .failed(error.localizedDescription, retry: .validateCache)
                }
            }
        }
    }

    private func launchApplicationUpdater(_ prepared: PreparedSoftwareUpdate) {
        do {
            try validateAutomaticUpdateAvailability()
            do {
                applicationUpdateInstallLock = try ProcessLock(url: directories.lock)
            } catch {
                throw SoftwareUpdateError.workflowRunning
            }
            let helperSource = bundledUpdaterURL
            guard FileManager.default.isExecutableFile(atPath: helperSource.path) else {
                throw SoftwareUpdateError.installerUnavailable
            }
            let helper = prepared.workingDirectory.appending(path: "AutoMAAUpdater")
            if FileManager.default.fileExists(atPath: helper.path) {
                try FileManager.default.removeItem(at: helper)
            }
            try FileManager.default.copyItem(at: helperSource, to: helper)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)

            let logURL = prepared.workingDirectory.appending(path: "updater.log")
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
            let logHandle = try FileHandle(forWritingTo: logURL)
            let process = Process()
            process.executableURL = helper
            process.arguments = [
                "--pid", String(ProcessInfo.processInfo.processIdentifier),
                "--current-app", Bundle.main.bundleURL.path,
                "--new-app", prepared.applicationURL.path,
                "--expected-version", prepared.release.version.description,
                "--result", softwareUpdateResultStore.url.path,
                "--lock", directories.lock.path,
            ]
            process.standardOutput = logHandle
            process.standardError = logHandle
            do {
                try process.run()
            } catch {
                try? logHandle.close()
                throw SoftwareUpdateError.installerLaunchFailed(error.localizedDescription)
            }
            try? logHandle.close()
            applicationUpdateState = .installing(prepared.release)
            NSApplication.shared.terminate(nil)
        } catch {
            applicationUpdateInstallLock = nil
            applicationUpdateState = .failed(error.localizedDescription, retry: .validateCache)
        }
    }

    func cancelRun() {
        guard canCancelRun else { return }
        if let identity = externalRunState?.controlIdentity {
            do {
                try WorkflowRunControl(directories: directories).requestStop(for: identity)
                isCancellingRun = true
                refreshExternalRunState()
            } catch {
                reloadActivityHistory()
                showFeedback("无法安全停止：\(error.localizedDescription)", tone: .error)
            }
            return
        }
        guard let workflowTask else { return }
        isCancellingRun = true
        if runningPlanID == nil {
            statusMessage = "正在取消更新并清理临时文件"
            maaUpdateActivity?.isCancelling = true
        } else {
            statusMessage = "正在安全停止并释放当前连接"
            phase = .closing
        }
        workflowTask.cancel()
    }

    func cancelCurrentOperation() {
        if canCancelRun {
            cancelRun()
        } else {
            cancelApplicationUpdate()
        }
    }

    func clearActivityHistory() {
        clearHistory(.runs)
    }

    func clearMaintenanceHistory() {
        clearHistory(.maintenance)
    }

    private func clearHistory(_ scope: HistoryStore.Scope) {
        let title = scope == .runs ? "运行记录" : "维护记录"
        let destination: ApplicationFeedbackDestination = scope == .runs ? .workspace : .maintenanceHistory
        do {
            guard !isWorkflowRunning else { throw RuntimeError.alreadyRunning }
            activityEntries = try historyStore.clear(scope)
            if scope == .maintenance {
                maintenanceHistorySelection = nil
                maaUpdateActivity = nil
            } else {
                activityNavigationRequest = nil
                activityLogFocus = nil
                switch activitySelection {
                case .session, .task: activitySelection = nil
                default: break
                }
            }
            showFeedback("\(title)已清除", destination: destination)
        } catch {
            showFeedback("清除\(title)失败：\(error.localizedDescription)", tone: .error, destination: destination)
        }
    }

    var maintenanceSessions: [ActivitySession] {
        ActivityHistory.sessions(from: activityEntries).filter(\.isStandaloneMaintenance)
    }

    func showMaintenanceHistory(sessionID: String? = nil) {
        reloadActivityHistory()
        settingsSection = .environment
        maintenanceHistorySelection = sessionID
        showsMaintenanceHistory = true
        NotificationCenter.default.post(name: .autoMAAOpenSettings, object: nil)
    }

    func canOpenFightStageSettings(for step: WorkflowStep) -> Bool {
        let state = executionState.forGameDays(of: configuration.clients, at: currentDate)
        guard step.task == .fight, !isWorkflowRunning,
              !state.isResolved(step.key), !state.needsFightConfirmation(step.key),
              let plan = configuration.plans.first(where: { $0.id == step.planID && $0.isEnabled(.fight) }),
              let client = configuration.clients.first(where: { $0.id == step.clientID && $0.enabled }),
              client.accounts.contains(where: { $0.id == step.accountID && plan.includes($0) })
        else { return false }
        if state.fightProgress?[step.key]?.canReselectRegularStage == true { return true }
        let result = state.fightResults?[step.key]
        return result?.status == .failed && result?.reason == .missingRegularTarget
            && plan.fight.usesCustomSettings && plan.fight.stageStrategy == .fixed
    }

    func openFightStageSettings(for step: WorkflowStep) {
        reloadActivityHistory()
        guard canOpenFightStageSettings(for: step),
              let plan = configuration.plans.first(where: { $0.id == step.planID }) else {
            showFeedback("作战状态已变化，请重新选择要处理的作战")
            return
        }
        planWorkspaceSelections[plan.id, default: .init(plan: plan)].showSettings(for: .fight)
        selection = .plan(step.planID)
    }

    func showTaskLog(for planID: UUID, task: TaskKind) {
        reloadActivityHistory()
        guard let plan = configuration.plans.first(where: { $0.id == planID }) else { return }
        let statuses = taskStatuses(for: plan)
        if statuses.isPreparingRound || statuses.status(for: task) == .running {
            openFullLog(nil)
            return
        }
        let progress = continuation(for: planID)
        let target = PlanTaskRecordTarget(planID: planID, roundID: progress.roundID, task: task, focusedStep: nil)
        let sessions = ActivityHistory.sessions(from: activityEntries)
        guard let event = target.logEvent(in: sessions, statuses: statuses, continuation: progress,
                                          isCurrentRun: isWorkflowRunning && activePlanID == planID,
                                          weeklyState: weeklyAnnihilation, at: currentDate),
              let session = sessions.first(where: { $0.id == event.sessionID }) else {
            showFeedback("没有找到本轮「\(task.title)」对应的日志")
            return
        }
        openFullLog(session, entryID: event.entry.id)
    }

    func showTaskRecord(for planID: UUID, task: TaskKind? = nil, focusing step: WorkflowStep? = nil) {
        guard let plan = configuration.plans.first(where: { $0.id == planID }) else { return }
        let statuses = taskStatuses(for: plan)
        if statuses.isPreparingRound {
            showCurrentActivity()
            return
        }
        let target = PlanTaskRecordTarget(plan: plan, statuses: statuses, continuation: continuation(for: planID),
                                          task: task, focusing: step)
        if let running = statuses.accounts(for: target.task).first(where: { $0.status == .running }),
           running.step == target.focusedStep {
            showCurrentActivity()
            return
        }
        activityNavigationRequest = nil
        activitySearch = ""
        activityFilter = .all
        activitySelection = .task(target)
        selection = .activity
    }

    func reviewFight(_ item: FightRecoveryItem, weeklyReward: Bool = false) {
        reloadActivityHistory()
        guard continuation(for: item.step.planID).fightRecoveryItems.contains(item) else {
            showFeedback("作战记录已变化，请查看当前进度")
            return
        }
        guard !isFightRecoveryBusy else {
            showFeedback("运行或更新结束后可处理作战")
            return
        }
        let fight = configuration.plans.first { $0.id == item.step.planID }?.fight
        if weeklyReward {
            guard item.canConfirmWeeklyCompletion else { return }
            fightRecoveryDestination = .weeklyReward(item)
        } else if item.usesAccountStageEditor(in: fight) {
            fightRecoveryDestination = .stage(.init(clientID: item.step.clientID, accountID: item.step.accountID,
                label: pendingWorkContext(item.step), stage: fightStageMemory.stage(clientID: item.step.clientID, accountID: item.step.accountID)))
        } else if canOpenFightStageSettings(for: item.step) {
            openFightStageSettings(for: item.step)
        }
    }

    func showArrangement(for planID: UUID, opensAtSchedule: Bool = false) {
        guard configuration.plans.contains(where: { $0.id == planID }) else { return }
        selection = .plan(planID)
        arrangementRequest = .init(id: planID, opensAtSchedule: opensAtSchedule)
    }

    func showAllActivity() {
        activityAccountFilter = nil
        activityNavigationRequest = nil
        activityLogFocus = nil
        activitySearch = ""
        activityFilter = .all
        if case .task = activitySelection { activitySelection = nil }
        selection = .activity
    }

    func showCurrentActivity() {
        if isMAAMaintenanceRunning {
            showSettings(.environment)
            return
        }
        activityAccountFilter = nil
        activityNavigationRequest = nil
        activityLogFocus = nil
        activitySearch = ""
        activityFilter = .all
        if isWorkflowRunning {
            activitySelection = activePlanID.map(ActivityWorkspaceSelection.plan) ?? .backgroundRun
            activityFollowsLatest = true
        }
        selection = .activity
    }

    func showActivity(runID: UUID, accountEntryID: UUID? = nil) {
        reloadActivityHistory()
        activityNavigationRequest = nil
        guard let session = ActivityHistory.sessions(from: activityEntries).first(where: { $0.runID == runID }) else {
            showFeedback("这次运行记录已被清除，可从运行记录的更多菜单打开日志目录")
            selection = .activity
            return
        }
        if session.isStandaloneMaintenance {
            showMaintenanceHistory(sessionID: session.id)
            return
        }
        openActivitySession(session, entryID: accountEntryID)
        if accountEntryID != nil { activityRecordSection = .results }
        activityAccountFilter = session.entries.first(where: { $0.id == accountEntryID })?.activityAccountID
    }

    func showPlanLog(for planID: UUID) {
        reloadActivityHistory()
        let snapshot = ActivityPlanSnapshot(planID: planID, sessions: ActivityHistory.sessions(from: activityEntries),
                                            activePlanID: activePlanID, activeRunID: activeRunID, isWorkflowRunning: isWorkflowRunning)
        guard snapshot.isCurrent || snapshot.latestSession != nil else {
            showFeedback("这个方案还没有运行记录")
            return
        }
        openFullLog(snapshot.displayedSession)
    }

    func showActivityLog(sessionID: String, entryID: UUID, sourceTask: PlanTaskRecordTarget? = nil) {
        reloadActivityHistory()
        guard let session = ActivityHistory.sessions(from: activityEntries).first(where: { $0.id == sessionID }),
              !session.isStandaloneMaintenance, session.entries.contains(where: { $0.id == entryID }) else {
            showFeedback("这条日志已被清除")
            return
        }
        openFullLog(session, entryID: entryID, sourceTask: sourceTask)
    }

    private func openFullLog(_ session: ActivitySession?, entryID: UUID? = nil, sourceTask: PlanTaskRecordTarget? = nil) {
        activityRecordSection = .process
        activityOnlyWarnings = false
        if entryID == nil || session?.entries.first(where: { $0.id == entryID })?.activityAccountID != activityAccountFilter {
            activityAccountFilter = nil
        }
        if let session { openActivitySession(session, entryID: entryID, sourceTask: sourceTask) }
        else { showCurrentActivity() }
    }

    func activityDestination(for session: ActivitySession) -> ActivityWorkspaceSelection {
        guard isWorkflowRunning, let runID = activeRunID, session.runID == runID else { return .session(session.id) }
        if let planID = activePlanID, configuration.plans.contains(where: { $0.id == planID }) { return .plan(planID) }
        return .backgroundRun
    }

    func matchesActivityFilters(_ session: ActivitySession) -> Bool {
        activityFilter.includes(session) && ActivitySearch.matches(session, query: activitySearch,
            title: ActivityRecordPresentation.title(session, plans: configuration.plans),
            context: { ActivityRecordPresentation.context($0, clients: configuration.clients) })
    }

    private func archiveFollowedActivity(runID: UUID?, planID: UUID?) {
        guard selection == .activity, activityFollowsLatest, activityNavigationRequest == nil, let runID else { return }
        switch activitySelection {
        case let .plan(selectedPlan) where selectedPlan == planID: break
        case .backgroundRun: break
        default: return
        }
        guard let session = ActivityHistory.sessions(from: activityEntries.filter { $0.runID == runID }).first,
              !session.isStandaloneMaintenance, matchesActivityFilters(session) else { return }
        activityRecordSection = .process
        activitySelection = .session(session.id)
        activityFollowsLatest = true
    }

    private func openActivitySession(_ session: ActivitySession, entryID: UUID? = nil, sourceTask: PlanTaskRecordTarget? = nil) {
        if let entryID, sourceTask == nil, selection == .activity, activitySelection == .session(session.id) {
            // Opening a row within this result only changes the detail column.
            activityLogFocus = .init(sessionID: session.id, entryID: entryID)
            activityNavigationRequest = nil
            activityFollowsLatest = false
            return
        }
        activitySearch = ""
        activityFilter = .all
        let request = ActivityNavigationRequest(sessionID: session.id, entryID: entryID, sourceTask: sourceTask)
        activityNavigationRequest = request
        activitySelection = activityDestination(for: session)
        activityLogFocus = entryID == nil ? nil : request
        activityFollowsLatest = entryID == nil && activitySelection?.isLiveLog == true
        selection = .activity
    }

    func finishActivityNavigation(_ request: ActivityNavigationRequest) {
        if activityNavigationRequest == request { activityNavigationRequest = nil }
    }

    func showConfigurationRepair(_ target: ConfigurationRepairTarget) {
        switch target {
        case .settings: showSettings(.environment)
        case let .plan(id): selection = .plan(id)
        case let .client(id):
            clientsSelection = .client(id)
            selection = .clients
            entityEditor = .client(id)
        case let .account(clientID, accountID):
            clientsSelection = .account(clientID: clientID, accountID: accountID)
            selection = .clients
            entityEditor = .account(clientID, accountID)
        }
    }

    func showSettings(_ section: SettingsSection = .general) {
        showsMaintenanceHistory = false
        maintenanceHistorySelection = nil
        settingsSection = section
        NotificationCenter.default.post(name: .autoMAAOpenSettings, object: nil)
    }

    func reloadActivityHistory() {
        currentDate = Date()
        reloadExecutionState()
        reloadHistoryEntries()
        reloadFightStageMemory()
        refreshExternalRunState()
    }

    private func reloadHistoryEntries() {
        do {
            guard let entries = try historyReader.readChanges(from: historyStore) else { return }
            if entries != activityEntries { activityEntries = entries }
            if let historyReadNoticeID {
                feedback.dismiss(id: historyReadNoticeID)
                self.historyReadNoticeID = nil
            }
        } catch {
            guard historyReadNoticeID == nil else { return }
            let message = error is DecodingError
                ? "无法解析运行记录，请检查数据目录中的 history.json 或从备份恢复。"
                : "无法读取运行记录，请检查数据目录和 history.json 的访问权限。"
            historyReadNoticeID = feedback.post(message, tone: .error)
        }
    }

    private func reloadExecutionState() {
        let state = executionStateStore.loadSnapshot()
        if state != executionState { executionState = state }
    }

    private func reloadFightStageMemory() {
        reloadAccountSanity()
        if let weekly = try? weeklyAnnihilationStore.load(), weekly != weeklyAnnihilation { weeklyAnnihilation = weekly }
        guard let memory = try? fightStageMemoryStore.load(), memory != fightStageMemory else { return }
        fightStageMemory = memory
    }

    private func reloadAccountSanity() {
        do {
            let readings = try accountSanityStore.load()
            if readings != accountSanity { accountSanity = readings }
            if let sanityReadNoticeID {
                feedback.dismiss(id: sanityReadNoticeID)
                self.sanityReadNoticeID = nil
            }
        } catch {
            if accountSanity != .init() { accountSanity = .init() }
            if sanityReadNoticeID == nil {
                sanityReadNoticeID = feedback.post("无法读取账号理智记录，请检查数据目录中的 account-sanity.json。", tone: .error)
            }
        }
    }

    func saveFightRecoveryStage(_ stage: String, clientID: UUID, accountID: UUID) -> String? {
        guard let stage = FightStagePolicy.regularStage(from: stage, times: 1) else {
            return FightStagePolicy.regularStageHint
        }
        guard !isWorkflowRunning else { return "工作流运行期间不能修改关卡恢复状态" }
        do {
            var memory = try fightStageMemoryStore.load()
            if memory.remember(stage, clientID: clientID, accountID: accountID) {
                try fightStageMemoryStore.save(memory)
                fightStageMemory = memory
            }
            return nil
        } catch {
            return "更新关卡恢复状态失败：" + SensitiveDataRedactor.redact(error.localizedDescription)
        }
    }

    func monitorExternalActivity() async {
        while !Task.isCancelled {
            reloadActivityHistory()
            do {
                try await Task.sleep(for: .seconds(1))
            } catch {
                return
            }
        }
    }

    func addAccount(to clientID: UUID) {
        guard let index = configuration.clients.firstIndex(where: { $0.id == clientID }) else { return }
        let name = uniqueName(
            "新账号",
            among: configuration.clients[index].accounts.map(\.name)
        )
        let account = AccountConfiguration(name: name)
        configuration.clients[index].accounts.append(account)
        clientsSelection = .account(clientID: clientID, accountID: account.id)
        selection = .clients
        entityEditor = .account(clientID, account.id)
    }

    func newClientDraft() -> ClientConfiguration {
        ClientConfiguration(name: uniqueName("新客户端", among: configuration.clients.map(\.name)),
            kind: .official, appPath: "", profileName: uniqueProfileName(), accounts: [])
    }

    func newAccountDraft(clientID: UUID) -> AccountConfiguration {
        AccountConfiguration(name: uniqueName("新账号", among:
            configuration.clients.first(where: { $0.id == clientID })?.accounts.map(\.name) ?? []))
    }

    func saveClientDraft(_ draft: ClientConfiguration, isNew: Bool) -> String? {
        reloadActivityHistory()
        guard !isWorkflowRunning else { return "运行期间不能修改客户端。" }
        var client = draft
        client.name = client.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !client.name.isEmpty else { return "请填写客户端名称。" }
        guard !client.profileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "请填写 MAA Profile 名称。"
        }
        guard !configuration.clients.contains(where: {
            $0.id != client.id && MAAProfileName.normalize($0.profileName) == MAAProfileName.normalize(client.profileName)
        }) else { return "该 MAA Profile 已被其他客户端使用。" }
        var candidate = configuration
        if isNew {
            guard !candidate.clients.contains(where: { $0.id == client.id }) else { return "客户端已添加。" }
            candidate.clients.append(client)
        } else {
            guard let index = candidate.clients.firstIndex(where: { $0.id == client.id }) else { return "客户端已被移除。" }
            client.accounts = candidate.clients[index].accounts
            candidate.clients[index] = client
        }
        let error = persistEditorCandidate(candidate)
        if error == nil { clientsSelection = .client(client.id) }
        return error
    }

    func saveAccountDraft(_ draft: AccountConfiguration, clientID: UUID, isNew: Bool, planIDs: Set<UUID>,
                          supplementarySelectors: [UUID: String] = [:]) -> String? {
        reloadActivityHistory()
        guard !isWorkflowRunning else { return "运行期间不能修改账号。" }
        var account = draft
        account.name = account.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !account.name.isEmpty else { return "请填写账号名称。" }
        var candidate = configuration
        guard let index = candidate.clients.firstIndex(where: { $0.id == clientID }) else { return "客户端已被移除。" }
        let client = candidate.clients[index]
        if client.accounts.contains(where: { $0.id == account.id }) == isNew {
            return isNew ? "账号已添加。" : "账号已被移除。"
        }
        let matching = AccountMatchingDraft(client: client, account: account, supplementarySelectors: supplementarySelectors)
        if let error = matching.error { return error }
        candidate.clients[index] = matching.client
        for planIndex in candidate.plans.indices where !candidate.plans[planIndex].includesAllEnabledAccounts {
            if planIDs.contains(candidate.plans[planIndex].id) {
                candidate.plans[planIndex].accountIDs.insert(account.id)
            } else {
                candidate.plans[planIndex].accountIDs.remove(account.id)
            }
        }
        let error = persistEditorCandidate(candidate)
        if error == nil { clientsSelection = .account(clientID: clientID, accountID: account.id) }
        return error
    }

    private func persistEditorCandidate(_ candidate: AppConfiguration) -> String? {
        do {
            try configurationStore.save(candidate)
        } catch {
            return "保存失败：" + SensitiveDataRedactor.redact(error.localizedDescription,
                sensitiveValues: candidate.clients.flatMap { $0.accounts.map(\.accountSelector) })
        }
        saveTask?.cancel()
        configuration = candidate
        configurationSaveError = nil
        synchronizeSavedSchedulesIfNeeded()
        return nil
    }

    func addPlan(_ template: AutomationPlan = .lightRoutine) {
        var plan = template
        plan.id = UUID()
        plan.name = uniqueName(template.displayName, among: configuration.plans.map(\.name))
        plan.schedule.enabled = false
        configuration.plans.append(plan)
        selection = .plan(plan.id)
    }

    func duplicatePlan(_ planID: UUID) {
        guard var plan = configuration.plans.first(where: { $0.id == planID }) else { return }
        plan.id = UUID()
        plan.name = uniqueName("\(plan.displayName) 副本", among: configuration.plans.map(\.name))
        plan.schedule.enabled = false
        configuration.plans.append(plan)
        selection = .plan(plan.id)
    }

    func deletePlan(_ planID: UUID) {
        configuration.plans.removeAll { $0.id == planID }
        planWorkspaceSelections[planID] = nil
        if currentPlanID == planID {
            currentPlanID = configuration.plans.first?.id
        }
        selection = .overview
        guard saveNow(showConfirmation: false) else { return }
        enqueueScheduleSynchronization(debounce: false)
    }

    func movePlan(_ planID: UUID, by offset: Int) {
        guard let index = configuration.plans.firstIndex(where: { $0.id == planID }) else { return }
        let destination = index + offset
        guard configuration.plans.indices.contains(destination) else { return }
        configuration.plans.swapAt(index, destination)
    }

    func addClient() {
        let client = ClientConfiguration(
            name: uniqueName("新客户端", among: configuration.clients.map(\.name)),
            kind: .official,
            appPath: "",
            profileName: uniqueProfileName(),
            accounts: []
        )
        configuration.clients.append(client)
        clientsSelection = .client(client.id)
        selection = .clients
        entityEditor = .client(client.id)
    }

    func deleteClient(_ clientID: UUID) {
        let accountIDs = Set(configuration.clients.first(where: { $0.id == clientID })?.accounts.map(\.id) ?? [])
        configuration.clients.removeAll { $0.id == clientID }
        for index in configuration.plans.indices {
            configuration.plans[index].accountIDs.subtract(accountIDs)
        }
        selection = .clients
        saveNow(showConfirmation: false)
    }

    func moveClient(_ clientID: UUID, by offset: Int) {
        guard let index = configuration.clients.firstIndex(where: { $0.id == clientID }) else { return }
        let destination = index + offset
        guard configuration.clients.indices.contains(destination) else { return }
        configuration.clients.swapAt(index, destination)
    }

    func moveAccount(clientID: UUID, accountID: UUID, by offset: Int) {
        guard let clientIndex = configuration.clients.firstIndex(where: { $0.id == clientID }),
              let accountIndex = configuration.clients[clientIndex].accounts.firstIndex(where: { $0.id == accountID })
        else { return }
        let destination = accountIndex + offset
        guard configuration.clients[clientIndex].accounts.indices.contains(destination) else { return }
        configuration.clients[clientIndex].accounts.swapAt(accountIndex, destination)
    }

    func deleteAccount(clientID: UUID, accountID: UUID) {
        guard let index = configuration.clients.firstIndex(where: { $0.id == clientID }) else { return }
        configuration.clients[index].accounts.removeAll { $0.id == accountID }
        for planIndex in configuration.plans.indices {
            configuration.plans[planIndex].accountIDs.remove(accountID)
        }
        selection = .clients
    }

    func setPlanScheduleEnabled(_ planID: UUID, _ enabled: Bool) {
        reloadActivityHistory()
        guard !isWorkflowRunning else { return }
        if enabled,
           let issue = ConfigurationValidator.readinessProblems(in: configuration, planID: planID, fightStageMemory: fightStageMemory)
               .first(where: { $0.severity == .error }) {
            if let index = configuration.plans.firstIndex(where: { $0.id == planID }) {
                configuration.plans[index].schedule.enabled = false
            }
            showFeedback("暂时无法启用定时运行：\(issue.message)", tone: .error)
            return
        }
        guard let index = configuration.plans.firstIndex(where: { $0.id == planID }) else { return }
        let schedule = configuration.plans[index].schedule
        if enabled, let problem = PlanScheduleValidator.problem(in: schedule) {
            showFeedback("暂时无法启用定时运行：\(problem.message(planName: configuration.plans[index].displayName))", tone: .error)
            return
        }
        if enabled, let conflict = scheduleConflict(planID: planID, schedule: schedule) {
            showFeedback("暂时无法启用：与「\(conflict.firstPlanName)」的\(conflict.slot.weekday.title)定时运行冲突", tone: .error)
            return
        }
        configuration.plans[index].schedule.enabled = enabled
        guard saveNow(showConfirmation: false) else { return }
        enqueueScheduleSynchronization(
            feedback: enabled ? .enabled(planID) : .disabled(planID),
            debounce: false
        )
    }

    func applyPlanExecutionArrangement(
        _ planID: UUID,
        includesAllEnabledAccounts: Bool,
        accountIDs: Set<UUID>,
        schedule: PlanSchedule,
        policy: ExecutionPolicy
    ) -> String? {
        reloadActivityHistory()
        guard !isWorkflowRunning else { return "运行期间不能修改执行安排。" }
        guard let index = configuration.plans.firstIndex(where: { $0.id == planID }) else {
            return "方案已被移除，请关闭后重新选择。"
        }
        var candidate = configuration
        candidate.plans[index].includesAllEnabledAccounts = includesAllEnabledAccounts
        candidate.plans[index].accountIDs = accountIDs
        candidate.plans[index].schedule = schedule
        candidate.plans[index].policy = policy
        if let problem = PlanScheduleValidator.problem(in: schedule) {
            return problem.message(planName: candidate.plans[index].displayName)
        }
        if schedule.enabled,
           let issue = ConfigurationValidator.readinessProblems(in: candidate, planID: planID)
            .first(where: { $0.severity == .error }) {
            return "暂时无法启用定时运行：\(issue.message)"
        }
        if schedule.enabled, let conflict = scheduleConflict(planID: planID, schedule: schedule) {
            return "与「\(conflict.firstPlanName)」的\(conflict.slot.weekday.title)定时运行冲突。"
        }
        do {
            try configurationStore.save(candidate)
        } catch {
            return "保存失败：" + SensitiveDataRedactor.redact(error.localizedDescription,
                sensitiveValues: candidate.clients.flatMap { $0.accounts.map(\.accountSelector) })
        }
        saveTask?.cancel()
        configuration = candidate
        configurationSaveError = nil
        synchronizeSavedSchedulesIfNeeded()
        showFeedback("执行安排已保存")
        return nil
    }

    func setPlanScheduleRuleTime(_ planID: UUID, ruleID: UUID, hour: Int, minute: Int) {
        guard (0...23).contains(hour), (0...59).contains(minute) else { return }
        updatePlanSchedule(planID) { schedule in
            guard let index = schedule.rules.firstIndex(where: { $0.id == ruleID }) else { return }
            schedule.rules[index].hour = hour
            schedule.rules[index].minute = minute
        }
    }

    func togglePlanScheduleWeekday(_ planID: UUID, ruleID: UUID, weekday: ScheduleWeekday) {
        updatePlanSchedule(planID) { schedule in
            guard let index = schedule.rules.firstIndex(where: { $0.id == ruleID }) else { return }
            if schedule.rules[index].weekdays.contains(weekday) {
                schedule.rules[index].weekdays.remove(weekday)
            } else {
                schedule.rules[index].weekdays.insert(weekday)
            }
        }
    }

    func addPlanScheduleRule(_ planID: UUID) {
        var added = false
        updatePlanSchedule(planID, debounce: false) { schedule in
            added = schedule.addRule()
        }
        if !added { showFeedback("所选星期的所有分钟都已安排，请调整现有时段") }
    }

    func removePlanScheduleRule(_ planID: UUID, ruleID: UUID) {
        guard let plan = configuration.plans.first(where: { $0.id == planID }), plan.schedule.rules.count > 1 else {
            showFeedback("至少需要保留一个定时时段")
            return
        }
        updatePlanSchedule(planID, debounce: false) { schedule in
            schedule.rules.removeAll { $0.id == ruleID }
        }
    }

    private func updatePlanSchedule(
        _ planID: UUID,
        debounce: Bool = true,
        _ update: (inout PlanSchedule) -> Void
    ) {
        reloadActivityHistory()
        guard !isWorkflowRunning,
              let index = configuration.plans.firstIndex(where: { $0.id == planID })
        else { return }
        var schedule = configuration.plans[index].schedule
        update(&schedule)
        guard schedule != configuration.plans[index].schedule else { return }
        if let problem = PlanScheduleValidator.problem(in: schedule) {
            showFeedback(problem.message(planName: configuration.plans[index].displayName))
            return
        }
        if schedule.enabled, let conflict = scheduleConflict(planID: planID, schedule: schedule) {
            let time = PlanScheduleFormatter.time(hour: conflict.slot.hour, minute: conflict.slot.minute)
            showFeedback("无法应用：与「\(conflict.firstPlanName)」的\(conflict.slot.weekday.title) \(time) 冲突", tone: .error)
            return
        }
        configuration.plans[index].schedule = schedule
        guard saveNow(showConfirmation: false) else { return }
        if schedule.enabled || installedPlanIDs.contains(planID) {
            enqueueScheduleSynchronization(feedback: .changed(planID), debounce: debounce)
        }
    }

    private func enqueueScheduleSynchronization(
        feedback: ScheduleSynchronizationFeedback? = nil,
        debounce: Bool
    ) {
        guard FileManager.default.isExecutableFile(atPath: runnerExecutableURL.path) else {
            if feedback != nil { showFeedback("找不到 AutoMAARunner，无法配置定时运行", tone: .error) }
            return
        }
        scheduleSynchronizationRevision += 1
        let revision = scheduleSynchronizationRevision
        let plans = configuration.plans
        let predecessor = scheduleSynchronizationTask
        isSynchronizingSchedules = true
        scheduleSynchronizationTask = Task { [weak self] in
            if debounce {
                try? await Task.sleep(for: .milliseconds(350))
            }
            if let predecessor { await predecessor.value }
            guard !Task.isCancelled, let self,
                  revision == self.scheduleSynchronizationRevision
            else { return }
            while self.isRunning || ProcessLock.isHeld(at: self.directories.lock) {
                do {
                    try await Task.sleep(for: .milliseconds(500))
                } catch {
                    return
                }
                guard revision == self.scheduleSynchronizationRevision else { return }
            }
            do {
                try await self.launchAgentManager.synchronize(
                    runnerURL: self.runnerExecutableURL,
                    plans: plans
                )
                guard revision == self.scheduleSynchronizationRevision else { return }
                self.installedPlanIDs = self.launchAgentManager.installedPlanIDs
                if let feedback { self.showScheduleSynchronizationFeedback(feedback) }
            } catch {
                guard revision == self.scheduleSynchronizationRevision else { return }
                self.installedPlanIDs = self.launchAgentManager.installedPlanIDs
                self.showFeedback("定时任务同步失败：\(error.localizedDescription)", tone: .error)
            }
            guard revision == self.scheduleSynchronizationRevision else { return }
            self.isSynchronizingSchedules = false
            self.scheduleSynchronizationTask = nil
        }
    }

    private func synchronizeSavedSchedulesIfNeeded() {
        let desired = Set(configuration.plans.filter(\.schedule.enabled).map(\.id))
        if desired != launchAgentManager.installedPlanIDs || configuration.plans.contains(where: {
            $0.schedule.enabled && !launchAgentManager.isCurrent(runnerURL: runnerExecutableURL, plan: $0)
        }) {
            enqueueScheduleSynchronization(debounce: true)
        }
    }

    private func showScheduleSynchronizationFeedback(_ feedback: ScheduleSynchronizationFeedback) {
        let planID = switch feedback {
        case let .enabled(id), let .disabled(id), let .changed(id): id
        }
        let name = configuration.plans.first(where: { $0.id == planID })?.displayName ?? "方案"
        switch feedback {
        case .enabled:
            showFeedback("「\(name)」定时运行已启用")
        case .disabled:
            showFeedback("「\(name)」定时运行已关闭")
        case .changed:
            let schedule = configuration.plans.first(where: { $0.id == planID })?.schedule
            showFeedback("「\(name)」已改为 \(schedule.map(PlanScheduleFormatter.summary) ?? "新的周计划")")
        }
    }

    var runnerExecutableURL: URL {
        if let configuredRunnerExecutableURL { return configuredRunnerExecutableURL }
        let bundled = Bundle.main.bundleURL.appending(path: "Contents/MacOS/AutoMAARunner")
        if FileManager.default.isExecutableFile(atPath: bundled.path) { return bundled }
        if let executable = Bundle.main.executableURL {
            let sibling = executable.deletingLastPathComponent().appending(path: "AutoMAARunner")
            if FileManager.default.isExecutableFile(atPath: sibling.path) { return sibling }
        }
        return bundled
    }

    private var bundledUpdaterURL: URL {
        let bundled = Bundle.main.bundleURL.appending(path: "Contents/MacOS/AutoMAAUpdater")
        if FileManager.default.isExecutableFile(atPath: bundled.path) { return bundled }
        if let executable = Bundle.main.executableURL {
            let sibling = executable.deletingLastPathComponent().appending(path: "AutoMAAUpdater")
            if FileManager.default.isExecutableFile(atPath: sibling.path) { return sibling }
        }
        return bundled
    }

    private func validateAutomaticUpdateAvailability() throws {
        if let applicationUpdateAvailabilityValidator {
            try applicationUpdateAvailabilityValidator()
            return
        }
        try SoftwareUpdateInstaller.validateInstallLocation(Bundle.main.bundleURL)
        guard FileManager.default.isExecutableFile(atPath: bundledUpdaterURL.path) else {
            throw SoftwareUpdateError.installerUnavailable
        }
    }

    func consume(_ event: RunnerEvent) {
        let log = event.log
        if let error = event.historyWriteError {
            showFeedback(error, tone: .error, destination: runningPlanID == nil ? .settings(.environment) : .workspace)
        }
        if let task = log.task, log.level == .success || log.level == .error || log.fightResult != nil {
            // The runner persists task checkpoints before publishing their outcomes.
            currentDate = Date()
            reloadExecutionState()
            if task == .fight { reloadFightStageMemory() }
        }
        externalRunState = nil
        runningRunID = event.log.runID
        phase = event.phase
        statusMessage = event.message
        progress = event.progress
        if runningPlanID == nil, maaUpdateActivity?.isFinished == false {
            maaUpdateActivity?.progress = nil
            maaUpdateActivity?.phase = event.phase
            maaUpdateActivity?.message = event.message
            maaUpdateActivity?.details = event.log.details
            maaUpdateActivity?.runID = event.log.runID
            if let information = event.log.updateInformation { maaUpdateActivity?.information = information }
        }
        activityEntries.append(event.log)
        if activityEntries.count > 1_000 { activityEntries.removeFirst(activityEntries.count - 1_000) }
    }

    private func refreshExternalRunState() {
        guard !isRunning else {
            externalRunState = nil
            return
        }
        guard ProcessLock.isHeld(at: directories.lock) else {
            let ended = externalRunState
            if isCancellingRun, let runID = externalRunState?.runID {
                if let terminal = activityEntries.last(where: { $0.runID == runID }),
                   terminal.phase == .cancelled || terminal.phase == .failed {
                    showFeedback(terminal.message, tone: terminal.phase == .failed ? .error : .information,
                                 style: .toast, action: .activity(runID))
                }
            }
            externalRunState = nil
            isCancellingRun = false
            if let ended {
                archiveFollowedActivity(runID: ended.runID, planID: ended.planID)
                resumeAutomaticApplicationUpdateIfNeeded()
                resumeAutomaticMAAUpdateIfNeeded()
            }
            return
        }
        let control = WorkflowRunControl(directories: directories)
        let identity = control.activeRun()
        let latest = latestExternalRunEntry().flatMap { entry in
            identity == nil || entry.runID == identity?.runID ? entry : nil
        }
        isCancellingRun = identity.map { control.isStopRequested(for: $0) } ?? false
        let previous = externalRunState
        externalRunState = ExternalRunState(
            runID: identity?.runID ?? latest?.runID,
            planID: identity?.planID ?? latest?.planID,
            controlIdentity: identity,
            phase: isCancellingRun ? .closing : latest?.phase ?? .preparing,
            message: isCancellingRun ? "正在安全停止并释放当前连接" : latest?.message ?? "后台任务正在启动",
            progress: latest?.progress ?? 0
        )
        if let previous, previous.runID != externalRunState?.runID {
            archiveFollowedActivity(runID: previous.runID, planID: previous.planID)
        }
    }

    private func latestExternalRunEntry() -> LogEntry? {
        guard let latest = activityEntries.last(where: { !$0.isManualFightDecision }) else { return nil }
        guard let lockDate = try? directories.lock
            .resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate
        else { return latest }
        return latest.timestamp >= lockDate.addingTimeInterval(-1) ? latest : nil
    }

    private func normalizedProfile(_ value: String) -> String {
        MAAProfileName.normalize(value)
    }

    private func uniqueProfileName() -> String {
        var index = configuration.clients.count + 1
        let used = Set(configuration.clients.map { normalizedProfile($0.profileName) })
        while used.contains("client-\(index)") { index += 1 }
        return "client-\(index)"
    }

    private func uniqueName(_ base: String, among names: [String]) -> String {
        let trimmedBase = base.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = trimmedBase.isEmpty ? "未命名" : trimmedBase
        let used = Set(names.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        })
        if !used.contains(candidate.lowercased()) { return candidate }
        var index = 2
        while used.contains("\(candidate) \(index)".lowercased()) { index += 1 }
        return "\(candidate) \(index)"
    }

    func showFeedback(_ message: String, tone: ApplicationFeedback.Tone = .information,
                      destination: ApplicationFeedbackDestination = .workspace,
                      style: ApplicationFeedback.Style? = nil, action: ApplicationFeedback.Action? = nil) {
        let redacted = SensitiveDataRedactor.redact(message,
            sensitiveValues: configuration.clients.flatMap { $0.accounts.map(\.accountSelector) })
        feedback.post(redacted, tone: tone, destination: destination, style: style, action: action)
    }

    func setActivityResultVisible(_ runID: UUID?, viewID: UUID) {
        visibleActivityRuns[viewID] = runID
    }

    func notifyWorkflowResult(_ report: WorkflowReport, planID: UUID, runID: UUID?) {
        if let runID, visibleActivityRuns.values.contains(runID) { return }
        if report.isSuccess, report.notices.isEmpty, selection == .overview, currentPlanID == planID { return }
        let name = configuration.plans.first { $0.id == planID }?.displayName ?? "方案"
        let message: String
        let tone: ApplicationFeedback.Tone
        if let error = report.fatalError {
            message = runID == nil ? error : "「\(name)」运行已中止"
            tone = .error
        } else if report.cancelled {
            message = "「\(name)」已安全停止"
            tone = .information
        } else if report.isSuccess && report.notices.isEmpty {
            message = report.runSummary?.successMessage(planName: name) ?? "「\(name)」本轮运行已结束"
            tone = .success
        } else {
            message = "「\(name)」\(report.notices.isEmpty ? "有任务未完成" : "有结果需要确认")，请查看运行记录"
            tone = report.failedSteps > 0 ? .error : .warning
        }
        showFeedback(message, tone: tone, style: runID == nil ? nil : .toast, action: runID.map(ApplicationFeedback.Action.activity))
    }

    private func remindApplicationUpdateIfNeeded() {
        guard !isApplicationUpdateWindowVisible, applicationUpdateNotice == nil else { return }
        switch applicationUpdateState {
        case let .available(release):
            showFeedback("AutoMAA v\(release.version) 可用", action: .applicationUpdate)
        case let .ready(prepared):
            showFeedback("AutoMAA v\(prepared.release.version) 已准备好，可重启安装", action: .applicationUpdate)
        default: break
        }
    }

    private static var currentArchitecture: String {
        #if arch(arm64)
        "arm64"
        #elseif arch(x86_64)
        "x86_64"
        #else
        "unknown"
        #endif
    }
}
