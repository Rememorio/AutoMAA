import CryptoKit
import Foundation

public struct SanityReading: Codable, Equatable, Sendable {
    public let current: Int
    public let maximum: Int
    public let observedAt: Date
    public var isReliable: Bool

    public init(current: Int, maximum: Int, observedAt: Date, isReliable: Bool = true) {
        self.current = current
        self.maximum = maximum
        self.observedAt = observedAt
        self.isReliable = isReliable
    }

    public static func isValid(current: Int, maximum: Int) -> Bool {
        // MaaCore's SanityResult can report over-cap sanity after a refill.
        (0...Int(Int32.max)).contains(current) && (82...210).contains(maximum)
    }

    public func estimate(at now: Date) -> (current: Int, fullAt: Date)? {
        let elapsed = now.timeIntervalSince(observedAt)
        guard isReliable, Self.isValid(current: current, maximum: maximum),
              elapsed >= 0, elapsed < 24 * 3600 else { return nil }
        let missing = max(0, maximum - current)
        let interval: TimeInterval = 6 * 60
        return (current + min(missing, Int(elapsed / interval)),
                observedAt.addingTimeInterval(Double(missing) * interval))
    }
}

public struct AccountSanityState: Codable, Equatable, Sendable {
    private struct Entry: Codable, Equatable, Sendable {
        let clientID: UUID
        let accountID: UUID
        let clientKind: ClientKind
        let selectorDigest: String?
        let reading: SanityReading
    }

    private var entries: [Entry] = []

    public init() {}

    public func reading(client: ClientConfiguration, account: AccountConfiguration) -> SanityReading? {
        guard let entry = entries.first(where: { $0.clientID == client.id && $0.accountID == account.id && $0.clientKind == client.kind }),
              entry.selectorDigest == Self.selectorDigest(client: client, account: account),
              SanityReading.isValid(current: entry.reading.current, maximum: entry.reading.maximum) else { return nil }
        return entry.reading
    }

    public mutating func record(_ reading: SanityReading, client: ClientConfiguration, account: AccountConfiguration) {
        guard SanityReading.isValid(current: reading.current, maximum: reading.maximum) else { return }
        if let previous = self.reading(client: client, account: account), previous.observedAt > reading.observedAt { return }
        entries.removeAll { $0.clientID == client.id && $0.accountID == account.id && $0.clientKind == client.kind }
        entries.append(Entry(clientID: client.id, accountID: account.id, clientKind: client.kind,
                             selectorDigest: Self.selectorDigest(client: client, account: account), reading: reading))
    }

    private static func selectorDigest(client: ClientConfiguration, account: AccountConfiguration) -> String? {
        guard let selector = client.kind.maaAccountSelector(from: account.accountSelector) else { return nil }
        let bytes = Data((account.id.uuidString + "\n" + selector).utf8)
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }
}

extension AppDirectories {
    public var accountSanity: URL { root.appending(path: "account-sanity.json") }
}

public struct AccountSanityStore: Sendable {
    public let directories: AppDirectories

    public init(directories: AppDirectories = .init()) { self.directories = directories }

    public func load() throws -> AccountSanityState {
        let data: Data
        do { data = try Data(contentsOf: directories.accountSanity) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return .init() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer().decode(String.self)
            if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value) { return date }
            return try Date.ISO8601FormatStyle().parse(value)
        }
        return try decoder.decode(AccountSanityState.self, from: data)
    }

    // The runner holds its process lock for the full read-modify-write sequence.
    func record(_ reading: SanityReading, client: ClientConfiguration, account: AccountConfiguration) throws {
        var state = try load()
        state.record(reading, client: client, account: account)
        try save(state)
    }

    func invalidate(client: ClientConfiguration, account: AccountConfiguration) throws -> SanityReading? {
        var state = try load()
        guard let previous = state.reading(client: client, account: account), previous.isReliable else { return nil }
        var stale = previous
        stale.isReliable = false
        state.record(stale, client: client, account: account)
        try save(state)
        return previous
    }

    private func save(_ state: AccountSanityState) throws {
        try FileManager.default.createDirectory(at: directories.root, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var value = encoder.singleValueContainer()
            try value.encode(Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date))
        }
        try encoder.encode(state).write(to: directories.accountSanity, options: .atomic)
    }
}
