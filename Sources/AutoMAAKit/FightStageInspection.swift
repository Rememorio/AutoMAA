import Foundation

/// A separate Custom command navigates and observes; it never appends a Fight task.
enum FightStageInspection: Equatable, Sendable {
    case regular(String)
    case annihilation
    case unavailable
    case pageUnrecognized
    case unknown

    static let taskName = "automaa-stage-inspection"

    static func read(_ callbacks: String, command: CommandResult, catalog: FightStageCatalog = .init()) -> Self? {
        guard command.exitCode == 0, !command.timedOut, !command.cancelled else { return nil }
        var completed = false
        var failed = false
        var observation: Self?
        var detailCode: String?
        for line in callbacks.split(separator: "\n") {
            guard let marker = line.range(of: "Assistant::append_callback | "),
                  let brace = line[marker.upperBound...].firstIndex(of: "{"),
                  let data = String(line[brace...]).data(using: .utf8),
                  let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  event["taskchain"] as? String == "Custom" else { continue }
            let kind = line[marker.upperBound..<brace].trimmingCharacters(in: .whitespaces)
            if kind == "TaskChainCompleted" { completed = true }
            if ["TaskChainError", "TaskChainStopped", "SubTaskError"].contains(kind) { failed = true }
            guard kind == "SubTaskCompleted", let details = event["details"] as? [String: Any],
                  details["action"] as? String == "DoNothing" else { continue }
            switch details["task"] as? String {
            case "AutoMAAInspectAnnihilation", "AutoMAAInspectAnnihilationActive": observation = .annihilation
            case "AutoMAAInspectStage":
                let text = (details["result"] as? [String: Any])?["text"] as? String ?? ""
                observation = FightStagePolicy.regularStage(from: text, times: 1).map(Self.regular) ?? .unknown
                detailCode = nil
            case "AutoMAAInspectStageCode":
                let text = (details["result"] as? [String: Any])?["text"] as? String ?? ""
                detailCode = FightStagePolicy.regularStage(from: text, times: 1)
            case "AutoMAAInspectUnknown": observation = .unknown
            case "AutoMAAInspectUnavailable": observation = .unavailable
            case "AutoMAAInspectPageUnrecognized": observation = .pageUnrecognized
            default: break
            }
        }
        guard completed && !failed else { return nil }
        guard case let .regular(text) = observation, let candidate = catalog.stageAfterLabel(in: text) else { return observation }
        // A shorter crop alone can also be a truncated, unlisted stage. Never guess between the two.
        guard catalog.codes.contains(candidate) else { return detailCode == candidate ? .unknown : observation }
        return detailCode == candidate ? .regular(candidate) : .unknown
    }

    static func prepare(at root: URL, client: ClientConfiguration, resourceDirectory: URL? = nil) throws {
        let manager = FileManager.default
        for path in ["profiles", "tasks", "resource/tasks"] {
            try manager.createDirectory(at: root.appending(path: path), withIntermediateDirectories: true)
        }
        // JSON avoids interpolating connection values into TOML. This profile is used only by the probe.
        let profile: [String: Any] = [
            "connection": Dictionary(uniqueKeysWithValues: client.maaConnection),
            "resource": ["user_resource": true],
        ]
        let task: [String: Any] = [
            "client_type": client.kind.maaClientType,
            "tasks": [["type": "Custom", "params": ["task_names": ["AutoMAAInspect"]]]],
        ]
        for (path, object) in [("profiles/\(taskName).json", profile), ("tasks/\(taskName).json", task),
                               ("resource/tasks/automaa-inspection.json", resourceTasks(resourceDirectory: resourceDirectory))] {
            try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
                .write(to: root.appending(path: path), options: .atomic)
        }
    }

    static func resourceTasks(resourceDirectory: URL? = nil) -> [String: Any] {
        func node(_ base: String, next: [String] = []) -> [String: Any] {
            ["baseTask": base, "action": "DoNothing", "sub": [], "next": next,
             "onErrorNext": [], "exceededNext": [], "reduceOtherTimes": [], "maxTimes": 3]
        }
        let entry = "AutoMAAInspect"
        var home = node("Fight", next: [entry])
        // MaaCore defaults a derived task's template to its own name instead of inheriting Fight's.
        let updatedTemplate = "SwitchTheme@ToggleSettingsMenu-v2.png"
        var homeTemplates = ["SwitchTheme@ToggleSettingsMenu.png"]
        if let resourceDirectory, FileManager.default.isReadableFile(
            atPath: resourceDirectory.appending(path: "template/UiTheme/SwitchTheme/\(updatedTemplate)").path
        ) {
            homeTemplates.append(updatedTemplate)
        }
        home["template"] = homeTemplates
        home["sub"] = ["Terminal-Entry"]
        var last = node("GoLastBattle", next: [entry])
        last["action"] = "ClickSelf"
        last["maxTimes"] = 1
        last["exceededNext"] = ["AutoMAAInspectUnavailable"]
        var stage = node("ClickedCorrectStage", next: ["AutoMAAInspectStageCode", "AutoMAAInspectDone"])
        stage["text"] = [String]()
        // Exclude the label on the left, retaining the right edge of ClickedCorrectStage for long codes.
        var stageCode = node("ClickedCorrectStage")
        stageCode["text"] = [String]()
        stageCode["roi"] = [922, 72, 143, 40]
        var annihilation = node("UsePrts-Annihilation")
        annihilation["template"] = "UsePrts-Annihilation.png"
        var annihilationActive = node("UsePrts-AnnihilationSuccess")
        annihilationActive["template"] = "UsePrts-AnnihilationSuccess.png"
        return [
            entry: [
                "algorithm": "JustReturn",
                "next": ["AutoMAAInspectReady", "AutoMAAInspectLast", "AutoMAAInspectHome"],
                "onErrorNext": ["AutoMAAInspectPageUnrecognized"],
            ],
            "AutoMAAInspectHome": home,
            "AutoMAAInspectLast": last,
            "AutoMAAInspectReady": node("StartButton1", next: ["AutoMAAInspectAnnihilation", "AutoMAAInspectAnnihilationActive", "AutoMAAInspectStage", "AutoMAAInspectUnknown"]),
            "AutoMAAInspectAnnihilation": annihilation,
            "AutoMAAInspectAnnihilationActive": annihilationActive,
            "AutoMAAInspectStage": stage,
            "AutoMAAInspectStageCode": stageCode,
            "AutoMAAInspectDone": ["algorithm": "JustReturn", "action": "DoNothing"],
            "AutoMAAInspectUnknown": ["algorithm": "JustReturn", "action": "DoNothing"],
            "AutoMAAInspectUnavailable": ["algorithm": "JustReturn", "action": "DoNothing"],
            "AutoMAAInspectPageUnrecognized": ["algorithm": "JustReturn", "action": "DoNothing"],
        ]
    }
}
