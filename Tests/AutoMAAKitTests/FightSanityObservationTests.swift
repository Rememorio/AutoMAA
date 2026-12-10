import Foundation
import XCTest
@testable import AutoMAAKit

final class FightSanityObservationTests: XCTestCase {
    private let firstTime = "2025-06-18 09:30:00.125"
    private let secondTime = "2025-06-18 09:35:00.250"

    private func report(_ current: String = "45", maximum: String = "180", at time: String) -> String {
        #"Assistant::append_callback | SubTaskExtraInfo {"taskchain":"Fight","subtask":"FightTimesTask","what":"SanityBeforeStage","details":{"current_sanity":\#(current),"max_sanity":\#(maximum),"report_time":"\#(time)"}}"#
    }

    private func process(_ task: String, kind: String = "SubTaskStart") -> String {
        #"Assistant::append_callback | \#(kind) {"taskchain":"Fight","subtask":"ProcessTask","details":{"task":"Fight@\#(task)"}}"#
    }

    func testStageReadUsesLocalCoreReportTimeAndPreservesOverCapSanity() throws {
        var command = FightObservation()
        command.consume("[2025-06-18 09:30:01.000][INF][Px1][Tx1] " + report("240", at: firstTime))
        let reading = try XCTUnwrap(command.sanityReading)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let second = try XCTUnwrap(calendar.date(from: .init(year: 2025, month: 6, day: 18, hour: 9, minute: 30)))
        XCTAssertEqual(reading.observedAt.timeIntervalSince(second), 0.125, accuracy: 0.0001)
        XCTAssertEqual(reading.current, 240)
        XCTAssertEqual(reading.maximum, 180)
        XCTAssertTrue(reading.isReliable)
        XCTAssertFalse(command.mayHaveChangedSanity)
    }

    func testOnlyNewStageReadRestoresReliabilityAfterAnAction() throws {
        let actions = [
            process("StartButton2"), process("AnnihilationConfirm"), process("PRTS1"), process("EndOfAction"),
            process("EndOfActionAnnihilation"), process("MedicineConfirm"), process("ExpiringMedicineConfirm"),
            process("FightMissionFailed"), process("CheckLevelUp"),
            process("StoneConfirm", kind: "SubTaskCompleted"),
            #"Assistant::append_callback | SubTaskExtraInfo {"taskchain":"Fight","what":"UseMedicine","details":{"count":1}}"#,
            #"Assistant::append_callback | SubTaskExtraInfo {"taskchain":"Fight","what":"StageDrops","details":{"stage":{},"drops":[]}}"#,
            #"Assistant::append_callback | SubTaskError {"taskchain":"Fight","subtask":"RecognizeDrops","why":"drop recognition error"}"#
        ]
        for action in actions {
            var command = FightObservation()
            command.consume(report(at: firstTime))
            command.consume("[2025-06-18 09:32:00.000][INF][Px1][Tx1] " + action)
            command.consume(report(at: firstTime))
            command.consume(report("46", at: "2025-06-18 09:31:00.000"))
            XCTAssertEqual(command.sanityReading?.current, 45, action)
            XCTAssertEqual(command.sanityReading?.isReliable, false, action)
            command.consume(report("0", at: secondTime))
            XCTAssertEqual(command.sanityReading?.current, 0, action)
            XCTAssertEqual(command.sanityReading?.isReliable, true, action)
            XCTAssertTrue(command.mayHaveChangedSanity, action)

            var retry = FightObservation()
            retry.consume(action)
            XCTAssertNil(retry.sanityReading, action)
            XCTAssertTrue(retry.mayHaveChangedSanity, action)
        }
    }

    func testBatchCounterDetectsMissingBattleEventsButDoesNotInvalidateAPairedStageRead() {
        func count(_ n: Int) -> String {
            #"Assistant::append_callback | SubTaskExtraInfo {"taskchain":"Fight","what":"FightTimes","details":{"times_finished":\#(n)}}"#
        }
        var command = FightObservation()
        command.consume(report(at: firstTime))
        command.consume(count(0))
        command.consume(count(6))
        XCTAssertEqual(command.sanityReading?.isReliable, false)
        command.consume(report("9", at: secondTime))
        command.consume(count(12))
        command.consume(count(12))
        XCTAssertEqual(command.sanityReading?.current, 9)
        XCTAssertEqual(command.sanityReading?.isReliable, true)

        var retry = FightObservation()
        retry.consume(count(3))
        XCTAssertTrue(retry.mayHaveChangedSanity)
        XCTAssertNil(retry.sanityReading)
    }

    func testOpeningTheStageAndHittingLimitsPreserveTheMostRecentSample() {
        var command = FightObservation()
        command.consume(report(at: firstTime))
        for line in [
            process("StartButton1"), process("UseMedicine"), process("NoStone"),
            #"Assistant::append_callback | SubTaskExtraInfo {"taskchain":"Fight","what":"ExceededLimit","details":{"task":"StoneConfirm"}}"#,
            #"Assistant::append_callback | SubTaskExtraInfo {"taskchain":"Fight","what":"FightTimes","details":{"series":6,"sanity_cost":36,"times_finished":0}}"#
        ] { command.consume(line) }
        XCTAssertEqual(command.sanityReading?.isReliable, true)
        XCTAssertFalse(command.mayHaveChangedSanity)
    }

    func testRotatedCommandLogsKeepEventOrderAndIgnoreReportsAfterTheChainEnds() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let debug = root.appending(path: "debug")
        try FileManager.default.createDirectory(at: debug, withIntermediateDirectories: true)
        try Data((report(at: firstTime) + "\n").utf8).write(to: debug.appending(path: "asst.bak.log"))
        let log = [process("StoneConfirm"), #"Assistant::append_callback | TaskChainStopped {"taskchain":"Fight"}"#,
                   report(at: secondTime)].joined(separator: "\n") + "\n"
        try Data(log.utf8).write(to: debug.appending(path: "asst.log"))
        let command = FightCommandEvidence.read(from: root).observation
        XCTAssertEqual(command.sanityReading?.isReliable, false)
        XCTAssertTrue(command.mayHaveChangedSanity)
    }

    func testRejectsMalformedOrMisattributedSamples() {
        let valid = report(at: firstTime)
        for line in [
            report("true", at: firstTime), report("2.5", at: firstTime), report("-1", at: firstTime),
            report("2147483648", at: firstTime), report(#""23""#, at: firstTime),
            report(maximum: "81", at: firstTime), report(maximum: "211", at: firstTime),
            report(at: "2025-02-31 09:30:00.125"), report(at: "2999-01-01 00:00:00.000"),
            valid.replacingOccurrences(of: "report_time", with: "timestamp"),
            valid.replacingOccurrences(of: "FightTimesTask", with: "CustomTask"),
            valid.replacingOccurrences(of: #""Fight""#, with: #""StartUp""#),
            valid.replacingOccurrences(of: "SubTaskExtraInfo", with: "SubTaskCompleted"),
            "[2025-06-18 09:29:59.999][INF][Px1][Tx1] " + valid,
            "OCR result: " + valid, "Current sanity: 45/180"
        ] {
            var command = FightObservation()
            command.consume(line)
            XCTAssertNil(command.sanityReading, line)
        }
    }
}
