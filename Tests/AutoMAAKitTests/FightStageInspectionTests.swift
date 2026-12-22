import Foundation
import XCTest
@testable import AutoMAAKit

func inspectionCallbacks(_ observation: FightStageInspection, detail: String? = nil) -> String {
    func completed(_ task: String, _ text: String) -> String {
        let event: [String: Any] = ["taskchain": "Custom", "subtask": "ProcessTask",
                                    "details": ["task": task, "action": "DoNothing", "result": ["text": text]]]
        let data = try! JSONSerialization.data(withJSONObject: event, options: [.sortedKeys])
        return "Assistant::append_callback | SubTaskCompleted " + String(decoding: data, as: UTF8.self) + "\n"
    }
    let task: String
    let text: String
    switch observation {
    case let .regular(stage): task = "AutoMAAInspectStage"; text = stage
    case .annihilation: task = "AutoMAAInspectAnnihilation"; text = ""
    case .unknown: task = "AutoMAAInspectUnknown"; text = ""
    case .unavailable: task = "AutoMAAInspectUnavailable"; text = ""
    case .pageUnrecognized: task = "AutoMAAInspectPageUnrecognized"; text = ""
    }
    return completed(task, text) + (detail.map { completed("AutoMAAInspectStageCode", $0) } ?? "")
        + "Assistant::append_callback | TaskChainCompleted {\"taskchain\":\"Custom\"}\n"
}

func writeInspectionFixture(_ observation: FightStageInspection, environment: [String: String], detail: String? = nil) throws {
    let root = URL(filePath: try XCTUnwrap(environment["MAA_STATE_DIR"])).appending(path: "debug")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try inspectionCallbacks(observation, detail: detail).write(to: root.appending(path: "asst.log"), atomically: true, encoding: .utf8)
}

final class FightStageInspectionTests: XCTestCase {
    let success = CommandResult(exitCode: 0, standardOutput: "", standardError: "", timedOut: false)

    func testOnlyCompletedNonConsumingObservationsResolveAStage() {
        for observation in [FightStageInspection.regular("PA-8"), .annihilation, .unknown, .unavailable, .pageUnrecognized] {
            let callbacks = inspectionCallbacks(observation)
            XCTAssertEqual(FightStageInspection.read(callbacks, command: success), observation)
            XCTAssertNil(FightStageInspection.read(callbacks.replacingOccurrences(of: "TaskChainCompleted", with: "TaskChainStopped"), command: success))
            XCTAssertNil(FightStageInspection.read(callbacks.replacingOccurrences(of: "DoNothing", with: "ClickSelf"), command: success))
            XCTAssertNil(FightStageInspection.read(callbacks, command: .init(exitCode: 0, standardOutput: "", standardError: "", timedOut: true)))
        }
        XCTAssertEqual(FightStageInspection.read(inspectionCallbacks(.regular("カズデル")), command: success), .unknown)
        XCTAssertNil(FightStageInspection.read("", command: success))
        XCTAssertNil(FightStageInspection.read(inspectionCallbacks(.regular("PA-8")).replacingOccurrences(of: "Custom", with: "Fight"), command: success))
    }

    func testLabelCorrectionRequiresMatchingDetailAndStageEvidence() {
        let catalog = FightStageCatalog(codes: ["UR-5", "10-3", "CE-6"])
        for (broad, detail) in [("ONUR-5", "UR-5"), ("ATIONUR-5", "UR-5"), ("N10-3", "10-3")] {
            let callbacks = inspectionCallbacks(.regular(broad), detail: " \(detail) ")
            XCTAssertEqual(FightStageInspection.read(callbacks, command: success, catalog: catalog), .regular(detail))
            XCTAssertEqual(FightStageInspection.read(callbacks, command: success), .unknown)
        }
        for detail in [nil, "", "R-5", "CE-6", "ONUR-5"] {
            let callbacks = inspectionCallbacks(.regular("ONUR-5"), detail: detail)
            XCTAssertEqual(FightStageInspection.read(callbacks, command: success, catalog: catalog), .unknown)
        }
        let callbacks = inspectionCallbacks(.regular("ONUR-5"), detail: "UR-5")
        XCTAssertNil(FightStageInspection.read(callbacks + "Assistant::append_callback | SubTaskError {\"taskchain\":\"Custom\"}\n",
                                               command: success, catalog: catalog))
        XCTAssertEqual(FightStageInspection.read(inspectionCallbacks(.annihilation, detail: "UR-5"),
                                                 command: success, catalog: catalog), .annihilation)
    }

    func testFullStageAndUnlistedCodesSurviveShorterCrops() {
        let catalog = FightStageCatalog(codes: ["UR-5", "ONUR-5", "1-7"])
        for (broad, detail) in [("ONUR-5", "UR-5"), ("NEW-1-7", "1-7"), ("XUR-5", "UR-5"), ("H9-1", "9-1")] {
            let callbacks = inspectionCallbacks(.regular(broad), detail: detail)
            XCTAssertEqual(FightStageInspection.read(callbacks, command: success, catalog: catalog), .regular(broad))
        }
    }

    func testCatalogUsesOnlyApplicableLayersAndKeepsValidTablesAfterReadError() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for (path, code) in [("base/stages.json", "1-7"), ("base/global/YoStarJP/resource/stages_custom.json", "JP-1"),
                             ("base/global/YoStarKR/resource/stages.json", "KR-1"), ("hot/stages.json", "UR-5"),
                             ("hot/platform_diff/iOS/resource/stages.json", "IOS-1")] {
            let file = root.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("[{\"code\":\"\(code)\"}]".utf8).write(to: file)
        }
        let layers = [root.appending(path: "base"), root.appending(path: "hot")]
        let local = FightStageCatalog.load(resources: layers, client: .official)
        XCTAssertEqual(local.codes, ["1-7", "UR-5", "IOS-1"])
        XCTAssertFalse(local.hasReadFailure)
        try Data("invalid".utf8).write(to: root.appending(path: "base/stages_custom.json"))
        let jp = FightStageCatalog.load(resources: layers, client: .yoStarJP)
        XCTAssertEqual(jp.codes, ["1-7", "UR-5", "IOS-1", "JP-1"])
        XCTAssertTrue(jp.hasReadFailure)
    }

    func testProbeGraphCannotStartBattleEnableDelegationOrSpendSanity() throws {
        let graph = try XCTUnwrap(FightStageInspection.resourceTasks() as? [String: [String: Any]])
        let permittedBases = Set(["Fight", "GoLastBattle", "StartButton1", "UsePrts-Annihilation", "UsePrts-AnnihilationSuccess", "ClickedCorrectStage"])
        XCTAssertEqual(graph["AutoMAAInspectHome"]?["baseTask"] as? String, "Fight")
        XCTAssertEqual(graph["AutoMAAInspectHome"]?["template"] as? [String], ["SwitchTheme@ToggleSettingsMenu.png"])
        XCTAssertEqual(graph["AutoMAAInspect"]?["onErrorNext"] as? [String], ["AutoMAAInspectPageUnrecognized"])
        XCTAssertEqual(graph["AutoMAAInspectAnnihilation"]?["template"] as? String, "UsePrts-Annihilation.png")
        XCTAssertEqual(graph["AutoMAAInspectAnnihilationActive"]?["template"] as? String, "UsePrts-AnnihilationSuccess.png")
        XCTAssertEqual(graph["AutoMAAInspectStage"]?["next"] as? [String], ["AutoMAAInspectStageCode", "AutoMAAInspectDone"])
        XCTAssertNil(graph["AutoMAAInspectStage"]?["roi"])
        XCTAssertEqual(graph["AutoMAAInspectStageCode"]?["roi"] as? [Int], [922, 72, 143, 40])
        XCTAssertEqual(graph["AutoMAAInspectStageCode"]?["next"] as? [String], [])
        XCTAssertEqual(graph["AutoMAAInspectDone"]?["algorithm"] as? String, "JustReturn")
        XCTAssertEqual(graph["AutoMAAInspectDone"]?["action"] as? String, "DoNothing")
        for (name, node) in graph {
            XCTAssertTrue(name.hasPrefix("AutoMAAInspect"))
            if let base = node["baseTask"] as? String {
                XCTAssertTrue(permittedBases.contains(base))
                XCTAssertEqual(node["action"] as? String, name == "AutoMAAInspectLast" ? "ClickSelf" : "DoNothing")
                for edge in ["onErrorNext", "reduceOtherTimes"] { XCTAssertEqual(node[edge] as? [String], []) }
                XCTAssertEqual(node["exceededNext"] as? [String], name == "AutoMAAInspectLast" ? ["AutoMAAInspectUnavailable"] : [])
                XCTAssertEqual(node["sub"] as? [String], name == "AutoMAAInspectHome" ? ["Terminal-Entry"] : [])
            }
            for next in node["next"] as? [String] ?? [] { XCTAssertNotNil(graph[next]) }
        }
    }

    func testHomeProbeUsesBothTemplatesWhenUpdatedAssetIsInstalled() throws {
        let resources = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: resources) }
        let templates = resources.appending(path: "template/UiTheme/SwitchTheme")
        try FileManager.default.createDirectory(at: templates, withIntermediateDirectories: true)
        try Data().write(to: templates.appending(path: "SwitchTheme@ToggleSettingsMenu-v2.png"))

        let tasks = FightStageInspection.resourceTasks(resourceDirectory: resources)
        let home = try XCTUnwrap(tasks["AutoMAAInspectHome"] as? [String: Any])
        XCTAssertEqual(home["template"] as? [String], [
            "SwitchTheme@ToggleSettingsMenu.png", "SwitchTheme@ToggleSettingsMenu-v2.png",
        ])
    }

    func testProbeOwnsOnlyItsTemporaryProfileResourceAndCustomTask() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let client = ClientConfiguration(name: "测试", kind: .yoStarJP, appPath: "/nonexistent/test.app",
                                         address: "127.0.0.1:65492", profileName: "unused", bundleIdentifier: "dev.automaa.tests.probe", accounts: [])
        try FightStageInspection.prepare(at: root, client: client)
        let data = try Data(contentsOf: root.appending(path: "tasks/\(FightStageInspection.taskName).json"))
        let task = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let tasks = try XCTUnwrap(task["tasks"] as? [[String: Any]])
        XCTAssertEqual(tasks.count, 1)
        XCTAssertEqual(tasks[0]["type"] as? String, "Custom")
        XCTAssertEqual(task["client_type"] as? String, client.kind.maaClientType)
    }
}
