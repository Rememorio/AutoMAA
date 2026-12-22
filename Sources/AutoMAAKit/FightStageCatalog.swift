import Foundation

/// The drop tables can corroborate a stage code, but do not cover every playable stage.
struct FightStageCatalog: Sendable {
    private(set) var codes: Set<String> = []
    private(set) var hasReadFailure = false

    static func load(resources: [URL], client: ClientKind) -> Self {
        struct Stage: Decodable { let code: String? }
        var catalog = Self()
        var layers = resources
        if client != .official && client != .bilibili {
            layers += resources.map { $0.appending(path: "global/\(client.maaTaskClientType)/resource") }
        }
        layers += resources.map { $0.appending(path: "platform_diff/iOS/resource") }
        for directory in layers {
            for name in ["stages.json", "stages_custom.json"] {
                let url = directory.appending(path: name)
                guard FileManager.default.fileExists(atPath: url.path) else { continue }
                do {
                    let stages = try JSONDecoder().decode([Stage].self, from: Data(contentsOf: url))
                    catalog.codes.formUnion(stages.compactMap(\.code))
                } catch {
                    catalog.hasReadFailure = true
                }
            }
        }
        return catalog
    }

    /// Only consider a whole trailing fragment of the decorative OPERATION label.
    func stageAfterLabel(in text: String) -> String? {
        guard !codes.contains(text) else { return nil }
        let label = "OPERATION"
        guard let index = label.indices.first(where: { text.hasPrefix(label[$0...]) }) else { return nil }
        let code = String(text.dropFirst(label[index...].count))
        return FightStagePolicy.regularStage(from: code, times: 1)
    }
}
