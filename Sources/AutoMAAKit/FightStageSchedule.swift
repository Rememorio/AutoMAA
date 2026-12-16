import Foundation

/// A snapshot of the installed maa-cli activity calendar before regular combat.
struct FightStageSchedule: Sendable {
    private static let maximumCacheAge: TimeInterval = 30 * 24 * 3600
    private var deadlines: [String: [String: Date]] = [:]

    init() {}

    static func load(from cache: URL, at now: Date) throws -> Self {
        let file = cache.appending(path: "StageActivityV2.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return Self() }
        // An old cache may predate a rerun of the same stages.
        let modified = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        guard let modified, (0...maximumCacheAge).contains(now.timeIntervalSince(modified)) else { return Self() }
        return try Self(data: Data(contentsOf: file))
    }

    init(data: Data) throws {
        let servers = try JSONDecoder().decode([String: Server].self, from: data)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy/MM/dd HH:mm:ss"
        for (server, info) in servers {
            guard let groups = info.sideStoryStage else { continue }
            for group in groups.values {
                for stage in group.stages ?? [] {
                    guard let value = stage.value, !value.isEmpty else { continue }
                    let code = value.uppercased()
                    let end = (stage.activity ?? group.activity)?.end(using: formatter)
                    // A rerun or an entry with unknown dates prevents an old entry from blocking play.
                    let previous = deadlines[server]?[code] ?? .distantPast
                    deadlines[server, default: [:]][code] = max(previous, end ?? .distantFuture)
                }
            }
        }
    }

    func isExpired(_ stage: String, for client: ClientKind, at date: Date) -> Bool {
        let server = client == .bilibili ? ClientKind.official.maaTaskClientType : client.maaTaskClientType
        guard let end = deadlines[server]?[stage.uppercased()] else { return false }
        return date >= end
    }

    private struct Server: Decodable {
        let sideStoryStage: [String: Group]?
    }

    private struct Group: Decodable {
        let activity: Period?
        let stages: [Stage]?
        enum CodingKeys: String, CodingKey {
            case activity = "Activity"
            case stages = "Stages"
        }
    }

    private struct Stage: Decodable {
        let value: String?
        let activity: Period?
        enum CodingKeys: String, CodingKey {
            case value = "Value"
            case activity = "Activity"
        }
    }

    private struct Period: Decodable {
        let offset: Int?
        let startTime: String?
        let expireTime: String?
        enum CodingKeys: String, CodingKey {
            case offset = "TimeZone"
            case startTime = "UtcStartTime"
            case expireTime = "UtcExpireTime"
        }

        func end(using formatter: DateFormatter) -> Date? {
            // Despite the Utc prefix, both timestamps use the supplied server offset.
            guard let offset, (-12...14).contains(offset), let startTime, let expireTime else { return nil }
            formatter.timeZone = TimeZone(secondsFromGMT: offset * 3600)
            guard let start = formatter.date(from: startTime), formatter.string(from: start) == startTime,
                  let end = formatter.date(from: expireTime), formatter.string(from: end) == expireTime,
                  start < end else { return nil }
            return end
        }
    }
}
