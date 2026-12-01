import Foundation

/// Shift labels in the same zero-based order as MaaCore's plan_index.
package struct InfrastScheduleCatalog: Equatable, Sendable {
    package let shifts: [String]
    private let invalidShifts: IndexSet

    package func name(at index: Int) -> String? {
        shifts.indices.contains(index) ? shifts[index] : nil
    }

    package func validate(shiftAt index: Int) throws {
        guard shifts.indices.contains(index) else { throw ReadError.missingShift }
        if invalidShifts.contains(index) { throw ReadError.invalidRooms }
    }

    package static func read(from file: URL) throws -> Self {
        let contents: Data
        do {
            let target = file.resolvingSymlinksInPath()
            guard try target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw ReadError.unreadable
            }
            contents = try Data(contentsOf: target)
        } catch {
            throw ReadError.unreadable
        }
        guard let document = (try? JSONSerialization.jsonObject(with: removingComments(from: contents))) as? [String: Any],
              let plans = document["plans"] as? [Any] else {
            throw ReadError.invalidFormat
        }
        guard !plans.isEmpty else { throw ReadError.emptySchedule }
        var invalidShifts = IndexSet()
        let labels = plans.enumerated().map { index, plan in
            let shift = plan as? [String: Any]
            if !(shift?["rooms"] is [String: [[String: Any]]]) { invalidShifts.insert(index) }
            let name = (shift?["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return name.isEmpty ? "第 \(index + 1) 班" : name
        }
        let counts = Dictionary(grouping: labels, by: { $0 }).mapValues(\.count)
        return .init(shifts: labels.enumerated().map { index, label in
            counts[label] == 1 ? label : "\(label)（第 \(index + 1) 班）"
        }, invalidShifts: invalidShifts)
    }

    // MaaCore opens schedules as JSONC. Leave slashes inside JSON strings untouched.
    private static func removingComments(from data: Data) throws -> Data {
        guard data.contains(UInt8(ascii: "/")) else { return data }
        var bytes = Array(data)
        var quoted = false
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            if byte == UInt8(ascii: "\"") {
                quoted.toggle()
            } else if quoted && byte == UInt8(ascii: "\\") {
                index += 1
            } else if !quoted && byte == UInt8(ascii: "/") && index < bytes.count {
                let start = index - 1
                switch bytes[index] {
                case UInt8(ascii: "/"):
                    while index < bytes.count && bytes[index] != UInt8(ascii: "\n") { index += 1 }
                case UInt8(ascii: "*"):
                    index += 1
                    while index + 1 < bytes.count
                        && !(bytes[index] == UInt8(ascii: "*") && bytes[index + 1] == UInt8(ascii: "/")) {
                        index += 1
                    }
                    guard index + 1 < bytes.count else { throw ReadError.invalidFormat }
                    index += 2
                default:
                    continue
                }
                for offset in start..<index { bytes[offset] = UInt8(ascii: " ") }
            }
        }
        return Data(bytes)
    }

    private enum ReadError: LocalizedError {
        case unreadable, invalidFormat, emptySchedule, missingShift, invalidRooms

        var errorDescription: String? {
            switch self {
            case .unreadable: "读不到排班文件，请重新选择文件。"
            case .invalidFormat: "无法读取班次，请检查文件是否使用 MAA 排班格式。"
            case .emptySchedule: "排班文件里没有班次。"
            case .missingShift: "排班表中没有原先选的班次，请重新选择。"
            case .invalidRooms: "这个班次的设施配置无效，请检查排班文件或选择其他班次。"
            }
        }
    }
}
