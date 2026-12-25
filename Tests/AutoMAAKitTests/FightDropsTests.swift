import Foundation
import Testing
@testable import AutoMAAKit

@Suite("Fight drop highlights")
struct FightDropsTests {
    private func callback(_ rows: String) -> String {
        #"Assistant::append_callback | SubTaskExtraInfo {"taskchain":"Fight","what":"StageDrops","details":{"stage":{"stageCode":"1-7"},"cur_times":2,"drops":[\#(rows)],"stats":[{"itemId":"30011","quantity":99}]}}"#
    }

    @Test("Only settlement deltas count across batches and commands, using names from the item index")
    func settlements() {
        var first = FightObservation()
        first.consume(callback(#"{"itemId":"30011","itemName":"private","quantity":2},{"itemId":"4001","quantity":720}"#))
        first.consume(callback(#"{"itemId":"30011","quantity":1},{"itemId":"30012","quantity":1}"#))
        var second = FightObservation()
        second.consume(callback(#"{"itemId":"30011","quantity":1},{"itemId":"4003","quantity":100}"#))
        var drops = first.drops
        drops.merge(second.drops)
        let names = ["30011": "源岩", "30012": "固源岩", "4001": "龙门币", "4003": "合成玉"]
        #expect(first.times == 4)
        #expect(drops.highlights(in: names, sensitiveValues: []).map(\.summary) == ["合成玉 × 100", "源岩 × 4", "固源岩 × 1"])
        #expect(first.drops.highlights(in: names, sensitiveValues: []).map(\.summary) == ["源岩 × 3", "固源岩 × 1", "龙门币 × 720"])
    }

    @Test("Unrelated events, malformed rows and cumulative stats never supply drops")
    func invalidRows() {
        let line = callback(#"{"itemId":"30011","quantity":3}"#)
        var observation = FightObservation()
        observation.consume(line.replacingOccurrences(of: "Fight", with: "Mall"))
        observation.consume(line.replacingOccurrences(of: #""stage":"#, with: #""other":"#))
        observation.consume(callback(""))
        for value in ["true", "1.0", "-1", "0", #""2""#, "9223372036854775807", "null"] {
            observation.consume(callback(#"{"itemId":"30011","quantity":\#(value)}"#))
        }
        observation.consume(callback(#"{"itemId":"../other","quantity":1},{"itemId":1,"quantity":2}"#))
        #expect(observation.drops.isEmpty)
    }

    @Test("Extreme inputs cannot overflow a merge or displace known materials")
    func boundedMerge() {
        var drops = FightDrops()
        drops.add("30011", quantity: 2)
        drops.add("event_token", quantity: 120)
        drops.add("30011", quantity: Int.max)
        var other = FightDrops()
        other.add("30011", quantity: 999_999)
        drops.merge(other)
        let names = ["30011": "源岩", "event_token": "活动代币"]
        #expect(drops.highlights(in: names, sensitiveValues: []).map(\.summary) == ["源岩 × 2", "活动代币 × 120"])
    }

    @Test("Unsafe, private and unknown materials are omitted and equal amounts sort by ID")
    func highlights() {
        var observation = FightObservation()
        observation.consume(callback((1...8).map { #"{"itemId":"\#($0)","quantity":1}"# }.joined(separator: ",")))
        let names = ["1": "private", "2": "x@y.com", "3": "<at id=all>", "4": "123456789", "5": "酮\n凝集",
                     "7": "RMA70-12", "6": "技巧概要·卷1"]
        #expect(observation.drops.highlights(in: names, sensitiveValues: ["PRIVATE"]).map(\.summary) == ["技巧概要·卷1 × 1", "RMA70-12 × 1"])
    }

    @Test("Missing, corrupt and oversized item indexes leave the report usable")
    func itemIndex() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "item_index.json")
        #expect(FightDrops.itemNames(in: directory).isEmpty)
        try Data("invalid".utf8).write(to: url)
        #expect(FightDrops.itemNames(in: directory).isEmpty)
        let index = Data(#"{"30011":{"name":"源岩","description":"unused"},"4001":{}}"#.utf8)
        try index.write(to: url)
        #expect(FightDrops.itemNames(in: directory) == ["30011": "源岩"])
        try (index + Data(repeating: 32, count: 5 * 1024 * 1024)).write(to: url)
        #expect(FightDrops.itemNames(in: directory).isEmpty)
        let target = directory.appending(path: "unrelated.json")
        try index.write(to: target)
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        #expect(FightDrops.itemNames(in: directory).isEmpty)
    }
}
