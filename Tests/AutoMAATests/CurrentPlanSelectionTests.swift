import AutoMAAKit
import Foundation
import Testing
@testable import AutoMAA

@Suite("Current plan selection")
struct CurrentPlanSelectionTests {
    @Test("startup restores an available plan and keeps onboarding accessible for an empty workspace")
    func startupSelection() throws {
        var configuration = AppConfiguration(cliPath: "/usr/bin/true", clients: [])
        let first = try #require(configuration.plans.first?.id)
        let last = try #require(configuration.plans.last?.id)
        #expect(SidebarSelection.initial(in: configuration, preferredPlanID: last) == .overview)
        configuration.clients = [.init(name: "示例", kind: .yoStarJP, appPath: "",
                                       address: "127.0.0.1:59411", profileName: "example",
                                       bundleIdentifier: "org.example.client", accounts: [])]
        #expect(SidebarSelection.initial(in: configuration, preferredPlanID: last) == .plan(last))
        #expect(SidebarSelection.initial(in: configuration, preferredPlanID: UUID()) == .plan(first))
        #expect(SidebarSelection.initial(in: configuration, preferredPlanID: nil) == .plan(first))
        configuration.plans = []
        #expect(SidebarSelection.initial(in: configuration, preferredPlanID: last) == .overview)
    }

    @Test("returning to overview preserves the plan chosen for editing")
    @MainActor
    func navigationPreservesCurrentPlan() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "automaa-current-plan-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeModel(root: root)
        let completeID = try #require(model.configuration.plans.last?.id)

        model.selection = .plan(completeID)
        #expect(model.currentPlanID == completeID)

        model.selection = .overview
        #expect(model.currentPlanID == completeID)
        #expect(model.currentPlan?.id == completeID)
    }

    @Test("relaunch restores the last plan within the same data directory")
    @MainActor
    func relaunchRestoresLastPlan() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ConfigurationStore(directories: AppDirectories(root: root))
        _ = try store.load()
        let configuration = AppConfiguration(cliPath: "/usr/bin/true", clients: [
            .init(name: "示例", kind: .yoStarJP, appPath: "", address: "127.0.0.1:59411",
                  profileName: "example", bundleIdentifier: "org.example.client", accounts: [])
        ])
        try store.save(configuration)
        let first = try #require(configuration.plans.first?.id)
        let last = try #require(configuration.plans.last?.id)
        let model = makeModel(root: root)
        #expect(model.selection == .plan(first))
        model.selection = .plan(last)
        model.selection = .clients
        #expect(makeModel(root: root).selection == .plan(last))
    }

    @Test("the current plan picker does not change navigation")
    @MainActor
    func currentPlanPickerIsIndependent() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "automaa-current-plan-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeModel(root: root)
        let completeID = try #require(model.configuration.plans.last?.id)

        model.selectCurrentPlan(completeID)

        #expect(model.selection == .overview)
        #expect(model.currentPlanID == completeID)
    }

    @Test("settings requests preserve the current workspace and selected plan")
    @MainActor
    func settingsPreserveWorkspace() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "automaa-settings-selection-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeModel(root: root)
        let planID = try #require(model.configuration.plans.last?.id)
        model.selection = .plan(planID)
        let original = model.configuration

        await confirmation("settings window receives every navigation request", expectedCount: 4) { requested in
            let observer = NotificationCenter.default.addObserver(forName: .autoMAAOpenSettings, object: nil, queue: nil) { _ in
                requested()
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            for section in SettingsSection.allCases {
                model.showSettings(section)
                #expect(model.settingsSection == section)
                #expect(model.selection == .plan(planID))
                #expect(model.currentPlanID == planID)
            }
            model.showSettings()
            #expect(model.settingsSection == .general)
        }

        #expect(model.selection == .plan(planID))
        #expect(model.currentPlanID == planID)
        #expect(model.configuration == original)
        #expect(try ConfigurationStore(directories: model.directories).load() == original)
    }

    @Test("deleting the current plan chooses the next available plan")
    @MainActor
    func deletingCurrentPlanRepairsSelection() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "automaa-current-plan-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = makeModel(root: root)
        let lightID = try #require(model.configuration.plans.first?.id)
        let completeID = try #require(model.configuration.plans.last?.id)

        model.selectCurrentPlan(lightID)
        model.deletePlan(lightID)

        #expect(model.currentPlanID == completeID)
        #expect(model.currentPlan?.id == completeID)
    }

    @MainActor
    private func makeModel(root: URL) -> AppModel {
        AppModel(
            directories: AppDirectories(root: root),
            launchAgentsDirectory: root.appending(path: "LaunchAgents", directoryHint: .isDirectory),
            managesSystemLaunchAgents: false,
            checksForUpdatesAutomatically: false,
            allowsAutomaticMAAMaintenance: false
        )
    }
}
