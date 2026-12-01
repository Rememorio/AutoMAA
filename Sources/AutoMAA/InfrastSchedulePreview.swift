import AutoMAAKit
import Foundation

struct InfrastSchedulePreview: Sendable {
    let result: Result<InfrastScheduleCatalog, any Error>

    var catalog: InfrastScheduleCatalog? { try? result.get() }
    var errorMessage: String? {
        guard case let .failure(error) = result else { return nil }
        return error.localizedDescription
    }

    @concurrent static func load(from file: URL) async -> Self {
        .init(result: Result { try InfrastScheduleCatalog.read(from: file) })
    }
}
