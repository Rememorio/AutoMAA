import Foundation

/// The bundled Runner is the sole Keychain client, even for a run started in the GUI.
/// Draft credentials travel via stdin. The reply only contains a fixed status code.
struct PushRequest: Codable, Sendable {
    let provider: String
    let command: PushCommand
}

enum PushCommand: Codable, Sendable {
    case create(UUID, PushCredentials)
    case remove(UUID)
    case test(PushCredentials)
    case send(UUID, PushMessage)
}

public struct PushService: Sendable, NotificationChannel {
    let provider: PushProvider
    let runner: URL
    let credentialID: UUID

    public init(provider: PushProvider, runner: URL, credentialID: UUID) {
        self.provider = provider
        self.runner = runner
        self.credentialID = credentialID
    }

    public func save(_ credentials: PushCredentials) async throws {
        try await perform(.create(credentialID, credentials))
    }

    public func remove() async throws {
        try await perform(.remove(credentialID))
    }

    public func test(_ draft: PushCredentials?) async throws {
        if let draft { try await perform(.test(draft)) }
        else { try await send(.test) }
    }

    func send(_ message: PushMessage) async throws {
        try await perform(.send(credentialID, message))
    }

    private func perform(_ command: PushCommand) async throws {
        let data = try JSONEncoder().encode(PushRequest(provider: provider.id, command: command))
        guard data.count <= 16_384 else { throw PushError.rejected }
        let result: CommandResult
        do {
            result = try await CommandRunner(standardInput: data).run(
                executable: runner.path, arguments: ["--push"], timeout: 12)
        } catch { throw PushError.unavailable }
        if result.timedOut { throw PushError.timeout }
        guard result.succeeded, result.standardOutput == "ok" else {
            throw PushError(rawValue: result.standardOutput) ?? .unavailable
        }
    }

    public static func handle(input: Data) async -> PushError? {
        await handle(input: input, providers: PushProvider.all)
    }

    static func handle(input: Data, providers: [PushProvider]) async -> PushError? {
        guard input.count <= 16_384,
              let request = try? JSONDecoder().decode(PushRequest.self, from: input),
              let provider = providers.first(where: { $0.id == request.provider }) else { return .unavailable }
        do {
            switch request.command {
            case let .create(id, value):
                _ = try provider.makeChannel(value)
                try provider.credential(id).create(value)
            case let .remove(id):
                try provider.credential(id).remove()
            case let .test(value):
                try await provider.makeChannel(value).send(.test)
            case let .send(id, message):
                let value = try provider.credential(id).load()
                try await provider.makeChannel(value).send(message)
            }
            return nil
        } catch is RunnerCredential<PushCredentials>.Failure {
            return .keychain
        } catch let error as PushError {
            return error
        } catch { return .unavailable }
    }
}

private extension PushProvider {
    func credential(_ id: UUID) -> RunnerCredential<PushCredentials> {
        RunnerCredential(service: "com.rememorio.AutoMAA.Push.\(self.id)", label: "AutoMAA · \(name)", id: id)
    }
}

public struct PushDelivery: Codable, Equatable, Sendable {
    let credentialID: UUID
    public let date: Date
    public let failure: PushError?

    private static func path(_ directories: AppDirectories, _ provider: PushProvider) -> URL {
        directories.root.appending(path: "push-\(provider.id).json")
    }

    public static func last(in directories: AppDirectories, provider: PushProvider, for settings: PushSettings) -> Self? {
        guard let data = try? Data(contentsOf: path(directories, provider)),
              let result = try? JSONDecoder().decode(Self.self, from: data),
              result.credentialID == settings.credentialID else { return nil }
        return result
    }

    func record(in directories: AppDirectories, provider: PushProvider) throws {
        try JSONEncoder().encode(self).write(to: Self.path(directories, provider), options: .atomic)
    }
}
