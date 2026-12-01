import AutoMAAKit
import Foundation
import Testing

@Suite("Infrast schedule labels")
struct InfrastScheduleCatalogTests {
    @Test func readsFileOrderAndKeepsUnnamedAndDuplicateShiftsSelectable() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(#"{"plans":[{"name":" 早班 "},{},{"name":"夜班"},{"name":"夜班"},{"name":" "}]}"#.utf8).write(to: file)
        let schedule = try InfrastScheduleCatalog.read(from: file)
        #expect(schedule.shifts == ["早班", "第 2 班", "夜班（第 3 班）", "夜班（第 4 班）", "第 5 班"])
        #expect(schedule.name(at: 0) == "早班")
        #expect(schedule.name(at: -1) == nil)
        #expect(schedule.name(at: 5) == nil)
    }

    @Test(arguments: ["{}", #"{"plans":[]}"#, #"{"plans":"invalid"}"#, "[", #"{"plans": [/* missing end comment"#])
    func invalidFilesDoNotOfferPhantomShifts(json: String) throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(json.utf8).write(to: file)
        #expect(throws: (any Error).self) { try InfrastScheduleCatalog.read(from: file) }
    }

    @Test func selectedShiftMustExistAndContainRoomArrays() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data(#"{"plans":[null,{},{"rooms":[]},{"rooms":{"Mfg":"bad"}},{"rooms":{"Mfg":[{}]}}]}"#.utf8).write(to: file)
        let catalog = try InfrastScheduleCatalog.read(from: file)
        try catalog.validate(shiftAt: 4)
        for index in [-1, 0, 1, 2, 3, 5] {
            #expect(throws: (any Error).self) { try catalog.validate(shiftAt: index) }
        }
    }

    @Test func acceptsMaaJSONCommentsAndBOMWithoutChangingQuotedLabels() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let json = #"""
        { /* 轮换设置 */
          "plans": [ // 班次顺序
            {"name":"早班\"//晚班/*夜*/", "rooms":{},},
          ],
        }
        """#
        try (Data([0xEF, 0xBB, 0xBF]) + Data(json.utf8)).write(to: file)
        let schedule = try InfrastScheduleCatalog.read(from: file)
        try schedule.validate(shiftAt: 0)
        #expect(schedule.name(at: 0) == #"早班"//晚班/*夜*/"#)
    }

    @Test func readsScheduleThroughSymbolicLink() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "schedule.json")
        let link = directory.appending(path: "current.json")
        try Data(#"{"plans":[{"name":"夜班"}]}"#.utf8).write(to: file)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(try InfrastScheduleCatalog.read(from: link).shifts == ["夜班"])
    }
}
