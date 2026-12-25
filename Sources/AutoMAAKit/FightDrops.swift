import Foundation

struct FightDrops: Equatable, Sendable {
    private var quantities: [String: Int] = [:]
    var isEmpty: Bool { quantities.isEmpty }

    mutating func add(_ id: String, quantity: Int) {
        guard (1...64).contains(id.utf8.count), id.wholeMatch(of: /[a-zA-Z0-9_]+/) != nil else { return }
        let previous = quantities[id] ?? 0
        guard quantity > 0, quantity <= 999_999 - previous, previous > 0 || quantities.count < 128 else { return }
        quantities[id] = previous + quantity
    }

    mutating func merge(_ other: Self) {
        for (id, quantity) in other.quantities { add(id, quantity: quantity) }
    }

    struct Highlight: Codable, Equatable, Sendable {
        let name: String
        let quantity: Int

        func isValid(sensitiveValues: [String]) -> Bool {
            (1...999_999).contains(quantity) && (1...72).contains(name.utf8.count)
                && name.rangeOfCharacter(from: .letters) != nil
                && name.wholeMatch(of: /[\p{L}\p{N} ·“”《》：！!\-]+/) != nil
                && SensitiveDataRedactor.redact(name, sensitiveValues: sensitiveValues) == name
        }

        var summary: String { "\(name) × \(quantity)" }
    }

    func highlights(in names: [String: String], sensitiveValues: [String]) -> [Highlight] {
        // Put materials and orundum ahead of event tokens and incidental LMD.
        func priority(_ id: String) -> Int {
            if id == "4001" { return 2 }
            return id == "4003" || (id.first == "3" && id.allSatisfy(\.isNumber)) ? 0 : 1
        }
        let sorted = quantities.sorted { lhs, rhs in
            (priority(lhs.key), -lhs.value, lhs.key) < (priority(rhs.key), -rhs.value, rhs.key)
        }
        var result: [Highlight] = []
        for (id, count) in sorted {
            guard let name = names[id] else { continue }
            let drop = Highlight(name: name, quantity: count)
            guard drop.isValid(sensitiveValues: sensitiveValues) else { continue }
            result.append(drop)
            if result.count == 3 { break }
        }
        return result
    }

    static func itemNames(in resource: URL) -> [String: String] {
        let url = resource.appending(path: "item_index.json")
        guard url.isFileURL,
              let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink != true,
              let size = info.fileSize, size <= 4 * 1024 * 1024,
              let data = try? Data(contentsOf: url),
              let index = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return index.compactMapValues { ($0 as? [String: Any])?["name"] as? String }
    }
}
