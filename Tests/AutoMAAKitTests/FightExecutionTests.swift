import Foundation
import XCTest
@testable import AutoMAAKit

private func command(_ output: String = "", exit: Int32 = 0, timeout: Bool = false, cancelled: Bool = false) -> CommandResult {
    CommandResult(exitCode: exit, standardOutput: output, standardError: "", timedOut: timeout, cancelled: cancelled)
}

private func callback(_ kind: String, _ payload: String) -> String {
    "[test] Assistant::append_callback | \(kind) \(payload)"
}

private let battleStart = callback("SubTaskStart", #"{"taskchain":"Fight","first":["FightBegin"],"details":{"task":"StartButton2"}}"#)
private let stageDrops = callback("SubTaskExtraInfo", #"{"taskchain":"Fight","what":"StageDrops","details":{"stage":{"stageCode":"1-7"},"cur_times":1,"drops":[]}}"#)
private let noSanity = callback("SubTaskStart", #"{"taskchain":"Fight","first":["FightBegin"],"details":{"task":"NoStone"}}"#)
private let noAnnihilation = callback("SubTaskError", #"{"taskchain":"Fight","first":["Annihilation"],"pre_task":""}"#)
private let chainStart = callback("TaskChainStart", #"{"taskchain":"Fight"}"#)
private let closedAnnihilationEntrance = chainStart + "\n" + noAnnihilation + "\n"
    + callback("TaskChainCompleted", #"{"taskchain":"Fight"}"#)
private let navigationFailure = chainStart + "\n" + callback("SubTaskError", #"{"taskchain":"Fight","subtask":"StageNavigationTask"}"#)
private let lastStageFailure = chainStart + "\n" + callback("SubTaskError", #"{"taskchain":"Fight","subtask":"ProcessTask","first":["LastOrCurBattleBegin"],"pre_task":"Fight@GoLastBattle"}"#)

private func settlementCallbacks(stage: String?, kind: FightKind?, times: Int = 1, weeklyProgress: [Int]? = nil) throws -> String {
    var lines: [String] = []
    var completion: String?
    if let kind {
        let task = kind == .annihilation ? "EndOfActionAnnihilation" : "EndOfAction"
        let event: [String: Any] = ["taskchain": "Fight", "subtask": "ProcessTask", "details": ["task": task]]
        let payload = String(decoding: try JSONSerialization.data(withJSONObject: event), as: UTF8.self)
        lines.append(callback("SubTaskStart", payload))
        completion = callback("SubTaskCompleted", payload)
    }
    var details: [String: Any] = ["stage": stage.map { ["stageCode": $0] } ?? [:], "cur_times": times, "drops": []]
    if let weeklyProgress { details["annihilation_weekly_process"] = weeklyProgress }
    let event: [String: Any] = ["taskchain": "Fight", "what": "StageDrops", "details": details]
    lines.append(callback("SubTaskExtraInfo", String(decoding: try JSONSerialization.data(withJSONObject: event), as: UTF8.self)))
    if let completion { lines.append(completion) }
    return lines.joined(separator: "\n")
}

final class FightExecutionTests: XCTestCase {
    func testFailurePhaseUsesObservedCallbacksWithoutGuessingWhyPreparationFailed() {
        var observation = FightObservation()
        let unknown = observation.result(for: command(exit: 1), configuredStage: nil)
        XCTAssertEqual(unknown.failurePhase, .unknown)
        XCTAssertTrue(unknown.description.contains("具体原因未确认"))
        observation.consume(chainStart)
        observation.consume(callback("SubTaskStart", #"{"taskchain":"Fight","details":{"task":"LastOrCurBattleBegin"}}"#))
        XCTAssertEqual(observation.result(for: command(exit: 1), configuredStage: "ZZ-EX-4").failurePhase, .navigation)
        observation.consume(callback("SubTaskStart", #"{"taskchain":"Fight","first":["FightBegin"],"details":{"task":"StartButton1"}}"#))
        let preparation = observation.result(for: command(exit: 1), configuredStage: "ZZ-EX-4")
        XCTAssertEqual(preparation.status, .failed)
        XCTAssertEqual(preparation.reason, .commandFailed)
        XCTAssertEqual(preparation.failurePhase, .battlePreparation)
        XCTAssertFalse(FightStagePolicy.canChangeStage(after: preparation))
        XCTAssertTrue(preparation.description.contains("目标：ZZ-EX-4"))
        XCTAssertTrue(preparation.description.contains("开战准备阶段"))
        observation.consume(battleStart)
        let interrupted = observation.result(for: command(exit: 1), configuredStage: "ZZ-EX-4")
        XCTAssertEqual(interrupted.status, .unconfirmed)
        XCTAssertEqual(interrupted.failurePhase, .battleOrSettlement)
        XCTAssertFalse(FightStagePolicy.canChangeStage(after: interrupted))
    }

    func testFailurePhaseIsOptionalInExistingHistoryAndRoundTripsInNewResults() throws {
        let old = try JSONDecoder().decode(FightResult.self, from: Data(#"{"status":"failed","times":0,"reason":"commandFailed"}"#.utf8))
        XCTAssertNil(old.failurePhase)
        let value = FightResult(status: .failed, stage: "ZZ-EX-4", reason: .commandFailed, failurePhase: .battlePreparation)
        XCTAssertEqual(try JSONDecoder().decode(FightResult.self, from: JSONEncoder().encode(value)), value)
        XCTAssertFalse(FightResult(status: .completed, stage: "1-7", times: 1, failurePhase: .unknown).description.contains("阶段"))
    }

    func testRejectedExplicitStageCanFallbackOnlyBeforeTheTaskStarts() {
        let rejection = "[test][ERR] Cannot set stage ZZ-7"
        var observation = FightObservation()
        observation.consume(rejection)
        XCTAssertEqual(observation.result(for: command(exit: 1), configuredStage: "ZZ-7").reason, .stageUnavailable)
        for stage in ["ZZ-8", "", "Annihilation"] {
            XCTAssertNotEqual(observation.result(for: command(exit: 1), configuredStage: stage).reason, .stageUnavailable)
        }
        for result in [command(), command(timeout: true), command(cancelled: true), command("GameOffline", exit: 1)] {
            XCTAssertNotEqual(observation.result(for: result, configuredStage: "ZZ-7").reason, .stageUnavailable)
        }
        for evidence in [chainStart, battleStart, stageDrops] {
            var started = observation
            started.consume(evidence)
            XCTAssertNotEqual(started.result(for: command(exit: 1), configuredStage: "ZZ-7").reason, .stageUnavailable)
        }
    }

    func testAnnihilationConfirmationWithoutSettlementStaysUnconfirmed() {
        var observation = FightObservation()
        for line in [chainStart,
                     callback("SubTaskStart", #"{"taskchain":"Fight","first":["LastOrCurBattleBegin"],"details":{"task":"GoLastBattle"}}"#),
                     callback("SubTaskStart", #"{"taskchain":"Fight","first":["FightBegin"],"details":{"task":"AnnihilationConfirm"}}"#),
                     callback("TaskChainCompleted", #"{"taskchain":"Fight"}"#)] {
            observation.consume(line)
        }
        let result = observation.result(for: command(), configuredStage: nil)
        XCTAssertEqual(result.status, .unconfirmed)
        XCTAssertEqual(result.reason, .interruptedBattle)
        var config = FightConfiguration()
        config.fallbackStage = "1-7"
        XCTAssertNil(FightStagePolicy.fallback(in: config, after: result, primaryStage: ""))
    }

    func testClosedAnnihilationEntranceOnlySkipsWhenTheCompleteAttemptNeverEnteredBattle() {
        var observation = FightObservation()
        closedAnnihilationEntrance.components(separatedBy: .newlines).forEach { observation.consume($0) }
        let result = observation.result(for: command(), configuredStage: "Annihilation")
        XCTAssertEqual(result.status, .unnecessary)
        XCTAssertEqual(result.reason, .navigationUnavailable)
        for evidence in [battleStart, stageDrops, noSanity,
                         callback("SubTaskStart", #"{"taskchain":"Fight","details":{"task":"PRTS1"}}"#)] {
            var unsafe = observation
            unsafe.consume(evidence)
            XCTAssertEqual(unsafe.result(for: command(), configuredStage: "Annihilation").status, .unconfirmed)
        }
        for command in [command(timeout: true), command(cancelled: true), command("GameOffline"),
                        command("Fight Annihilation 1 times")] {
            XCTAssertEqual(observation.result(for: command, configuredStage: "Annihilation").status, .unconfirmed)
        }
    }
    func testUnavailableStageRequiresNavigationFailureBeforeAnyFightEvidence() {
        for failure in [navigationFailure, lastStageFailure] {
            var observation = FightObservation()
            failure.components(separatedBy: .newlines).forEach { observation.consume($0) }
            XCTAssertEqual(observation.result(for: command(exit: 1), configuredStage: "AP-5").reason, .stageUnavailable)
            XCTAssertNotEqual(observation.result(for: command(timeout: true), configuredStage: "AP-5").reason, .stageUnavailable)
            XCTAssertNotEqual(observation.result(for: command("GameOffline", exit: 1), configuredStage: "AP-5").reason, .stageUnavailable)
            XCTAssertNotEqual(observation.result(for: command("Fight AP-5 1 times", exit: 1), configuredStage: "AP-5").reason, .stageUnavailable)
            XCTAssertNotEqual(observation.result(for: command(exit: 1), configuredStage: "Annihilation").reason, .stageUnavailable)
            for evidence in [battleStart, stageDrops, noSanity,
                             callback("SubTaskExtraInfo", #"{"taskchain":"Fight","what":"FightTimes","details":{}}"#),
                             callback("SubTaskExtraInfo", #"{"taskchain":"Fight","what":"ExceededLimit","details":{"task":"PRTS1"}}"#)] {
                var unsafe = observation
                unsafe.consume(evidence)
                XCTAssertNotEqual(unsafe.result(for: command(exit: 1), configuredStage: "AP-5").reason, .stageUnavailable)
            }
        }
        var unknown = FightObservation()
        lastStageFailure.replacingOccurrences(of: "Fight@GoLastBattle", with: "ToTerminal")
            .components(separatedBy: .newlines).forEach { unknown.consume($0) }
        XCTAssertNotEqual(unknown.result(for: command(exit: 1), configuredStage: nil).reason, .stageUnavailable)
    }

    func testFallbackPolicyRequiresAnUnusedDistinctRegularTargetAndNoBattle() {
        var configuration = FightConfiguration()
        configuration.fallbackStage = " 1-7 "
        let unavailable = FightResult(status: .failed, reason: .stageUnavailable)
        XCTAssertEqual(FightStagePolicy.fallback(in: configuration, after: unavailable, primaryStage: "AP-5"), "1-7")
        for primary in ["1-7", "Annihilation"] {
            XCTAssertNil(FightStagePolicy.fallback(in: configuration, after: unavailable, primaryStage: primary))
        }
        for result in [FightResult(status: .failed, reason: .commandFailed), .init(status: .unconfirmed, reason: .stageUnavailable),
                       .init(status: .failed, times: 1, reason: .stageUnavailable),
                       .init(status: .failed, reason: .stageUnavailable, fallbackFrom: "AP-5"),
                       .init(status: .unnecessary, reason: .insufficientSanity)] {
            XCTAssertNil(FightStagePolicy.fallback(in: configuration, after: result, primaryStage: "AP-5"))
        }
        configuration.usesCustomSettings = false
        XCTAssertNil(FightStagePolicy.fallback(in: configuration, after: unavailable, primaryStage: "AP-5"))
    }

    func testBatchSizeIsCountedOnlyAfterSettlementWhenDropOCRHasNoCount() {
        var observation = FightObservation()
        let drops = stageDrops.replacingOccurrences(of: "\"cur_times\":1,", with: "")
        for _ in 0..<3 {
            observation.consume(callback("SubTaskExtraInfo", #"{"taskchain":"Fight","what":"FightTimes","details":{"series":6}}"#))
            observation.consume(battleStart)
            observation.consume(drops)
        }
        let result = observation.result(for: command("Fight 1-7 18 times"), configuredStage: "1-7")
        XCTAssertEqual(result.times, 18)
        XCTAssertNil(result.unrecognizedSettlements)
        XCTAssertEqual(result.status, .completed)
        observation.consume(callback("SubTaskExtraInfo", #"{"taskchain":"Fight","what":"FightTimes","details":{"series":6}}"#))
        observation.consume(battleStart)
        let interrupted = observation.result(for: command("Fight 1-7 24 times"), configuredStage: "1-7")
        XCTAssertEqual(interrupted.times, 18)
        XCTAssertEqual(interrupted.status, .unconfirmed)
    }

    func testSettlementOCRWinsOverSelectedSeriesAndBatchSizeDoesNotLeak() {
        var observation = FightObservation()
        observation.consume(callback("SubTaskExtraInfo", #"{"taskchain":"Fight","what":"FightTimes","details":{"series":6}}"#))
        observation.consume(battleStart)
        observation.consume(stageDrops.replacingOccurrences(of: "\"cur_times\":1", with: "\"cur_times\":3"))
        observation.consume(battleStart)
        observation.consume(stageDrops.replacingOccurrences(of: "\"cur_times\":1,", with: ""))
        let result = observation.result(for: command(), configuredStage: nil)
        XCTAssertEqual(result.times, 4)
        XCTAssertEqual(result.unrecognizedSettlements, 1)
        XCTAssertTrue(result.description.contains("至少 4"))
    }

    func testUnrecognizedOrInvalidSeriesNeverPretendsToBeAnExactSingleBattle() {
        for series in [-1, 0, 11] {
            var observation = FightObservation()
            observation.consume(callback("SubTaskExtraInfo", "{\"taskchain\":\"Fight\",\"what\":\"FightTimes\",\"details\":{\"series\":\(series)}}"))
            observation.consume(battleStart)
            observation.consume(stageDrops.replacingOccurrences(of: "\"cur_times\":1,", with: ""))
            let result = observation.result(for: command(), configuredStage: nil)
            XCTAssertEqual(result.status, .completed)
            XCTAssertEqual(result.unrecognizedSettlements, 1)
        }
    }

    func testSeriesSelectionReportsInsufficientSanityWithoutNoStoneCallback() {
        for (sanity, cost, series) in [(27, 90, 3), (1, 36, 6)] {
            var observation = FightObservation()
            observation.consume(stageDrops)
            observation.consume(callback("SubTaskExtraInfo", "{\"taskchain\":\"Fight\",\"what\":\"SanityBeforeStage\",\"details\":{\"current_sanity\":\(sanity)}}"))
            observation.consume(callback("SubTaskExtraInfo", "{\"taskchain\":\"Fight\",\"what\":\"FightTimes\",\"details\":{\"sanity_cost\":\(cost),\"series\":\(series)}}"))
            XCTAssertEqual(observation.result(for: command(), configuredStage: nil).reason, .insufficientSanity)
            XCTAssertEqual(observation.result(for: command(timeout: true), configuredStage: nil).status, .unconfirmed)
        }
    }

    func testInsufficientSanityUsesSingleBattleCostAndFreshPairedObservations() {
        var observation = FightObservation()
        let sanity = callback("SubTaskExtraInfo", #"{"taskchain":"Fight","what":"SanityBeforeStage","details":{"current_sanity":27}}"#)
        let batch = callback("SubTaskExtraInfo", #"{"taskchain":"Fight","what":"FightTimes","details":{"sanity_cost":36,"series":6}}"#)
        observation.consume(sanity)
        observation.consume(batch)
        XCTAssertNotEqual(observation.result(for: command(), configuredStage: nil).reason, .insufficientSanity)
        observation.consume(sanity.replacingOccurrences(of: ":27", with: ":1"))
        observation.consume(batch)
        XCTAssertEqual(observation.result(for: command(), configuredStage: nil).status, .unnecessary)
        observation.consume(batch)
        XCTAssertEqual(observation.result(for: command(), configuredStage: nil).status, .unconfirmed)
    }

    func testFinishedCountWithoutSettlementNeverBecomesSuccessfulCheckpoint() {
        var observation = FightObservation()
        observation.consume(callback("SubTaskExtraInfo", #"{"taskchain":"Fight","what":"FightTimes","details":{"times_finished":6}}"#))
        XCTAssertEqual(observation.result(for: command(), configuredStage: nil).status, .unconfirmed)
        observation.consume(stageDrops)
        observation.consume(callback("SubTaskExtraInfo", #"{"taskchain":"Fight","what":"FightTimes","details":{"times_finished":1,"finished":true}}"#))
        XCTAssertEqual(observation.result(for: command(), configuredStage: nil).reason, .timesLimit)
    }

    func testAnnihilationClassificationDoesNotDependOnServerLanguageOrWeeklyOCR() throws {
        for name in FightStageMemoryTests.mapNames {
            for progress: [Int]? in [nil, [320, 1800], [1800, 1800]] {
                var observation = FightObservation()
                let callbacks = try settlementCallbacks(stage: name, kind: .annihilation, weeklyProgress: progress)
                callbacks.components(separatedBy: "\n").forEach { observation.consume($0) }
                let result = observation.result(for: command(), configuredStage: "")
                XCTAssertEqual(result.kind, .annihilation, name)
                XCTAssertEqual(result.status, .completed)
                XCTAssertEqual(result.reason, progress == [1800, 1800] ? .weeklyLimit : nil)
                let clientID = UUID(), accountID = UUID()
                var memory = FightStageMemory(entries: [.init(clientID: clientID, accountID: accountID, stage: "1-7")])
                XCTAssertTrue(memory.recordSuccessfulFight(result, clientID: clientID, accountID: accountID))
                XCTAssertEqual(memory.stage(clientID: clientID, accountID: accountID), "1-7")
                XCTAssertTrue(memory.requiresRecovery(clientID: clientID, accountID: accountID))
            }
        }
    }

    func testWeeklyProgressIdentifiesAnnihilationBeforeTheCapWithoutSettlementTask() throws {
        var observation = FightObservation()
        let lines = try settlementCallbacks(stage: "Unknown map", kind: nil, weeklyProgress: [320, 1800])
        lines.components(separatedBy: "\n").forEach { observation.consume($0) }
        let result = observation.result(for: command(), configuredStage: nil)
        XCTAssertEqual(result.kind, .annihilation)
        XCTAssertNil(result.reason)
    }

    func testRegularClassificationRequiresItsOwnSettlementAndNeverUsesSummaryStage() throws {
        var observation = FightObservation()
        for (stage, kind): (String?, FightKind?) in [("1-7", .regular), ("CE-6", nil), (nil, .regular)] {
            let lines = try settlementCallbacks(stage: stage, kind: kind)
            lines.components(separatedBy: "\n").forEach { observation.consume($0) }
            let result = observation.result(for: command("Fight SR-6 3 times"), configuredStage: "SR-6")
            XCTAssertEqual(result.kind, kind)
            XCTAssertEqual(result.stage, stage)
        }
    }

    func testUnrelatedAndIncompleteSettlementEventsCannotClassifyRegularFight() throws {
        let completed = callback("SubTaskStart", #"{"taskchain":"Fight","subtask":"ProcessTask","details":{"task":"Fight@EndOfAction"}}"#)
        for line in [completed.replacingOccurrences(of: "SubTaskStart", with: "SubTaskCompleted"),
                     completed.replacingOccurrences(of: "\"Fight\"", with: "\"Mall\""),
                     completed.replacingOccurrences(of: "ProcessTask", with: "OtherPlugin")] {
            var observation = FightObservation()
            observation.consume(line)
            observation.consume(stageDrops)
            XCTAssertNil(observation.result(for: command(), configuredStage: "1-7").kind)
        }
    }

    func testOldResultsRemainUnknownAndNewKindsRoundTrip() throws {
        let old = try JSONDecoder().decode(FightResult.self, from: Data(#"{"status":"completed","stage":"1-7","times":2}"#.utf8))
        XCTAssertNil(old.kind)
        for kind in [FightKind.regular, .annihilation] {
            let result = FightResult(status: .completed, stage: "1-7", times: 2, kind: kind)
            XCTAssertEqual(try JSONDecoder().decode(FightResult.self, from: JSONEncoder().encode(result)), result)
        }
    }

    func testExitZeroWithoutEvidenceIsUnconfirmed() {
        let result = FightObservation().result(for: command("Fight Completed"), configuredStage: "Annihilation")
        XCTAssertEqual(result.status, .unconfirmed)
        XCTAssertEqual(result.reason, .missingEvidence)
    }

    func testPositiveCLICountWithoutSettlementIsStillUnconfirmed() {
        for output in [
            "Fight 1-7 2 times",
            "Fight 1-7 2 times, used 1 medicine (1 expiring), used 1 stone, drops:\ntotal drops: 源岩 × 2",
        ] {
            let result = FightObservation().result(for: command(output), configuredStage: nil)
            XCTAssertEqual(result.status, .unconfirmed)
            XCTAssertEqual(result.times, 0)
        }
    }

    func testSettlementCountsAccumulateAcrossSeries() {
        var observation = FightObservation()
        observation.consume(stageDrops.replacingOccurrences(of: "\"cur_times\":1", with: "\"cur_times\":3"))
        observation.consume(battleStart)
        observation.consume(stageDrops.replacingOccurrences(of: "\"cur_times\":1", with: "\"cur_times\":2"))
        XCTAssertEqual(observation.result(for: command("Fight 1-7 7 times"), configuredStage: nil).times, 5)
    }

    func testSettledBattleIsCompletedAndKeepsActualStage() {
        var observation = FightObservation()
        observation.consume(battleStart)
        observation.consume(stageDrops)
        let result = observation.result(for: command(), configuredStage: "")
        XCTAssertEqual(result, FightResult(status: .completed, stage: "1-7", times: 1))
    }

    func testLaterUnsettledBattleOverridesEarlierCompletion() {
        var observation = FightObservation()
        observation.consume(stageDrops)
        observation.consume(battleStart)
        let result = observation.result(for: command("Fight 1-7 1 times"), configuredStage: nil)
        XCTAssertEqual(result.status, .unconfirmed)
        XCTAssertEqual(result.times, 1)
        XCTAssertEqual(result.reason, .interruptedBattle)
    }

    func testInterruptionOverridesPositiveSummary() {
        for output in [
            "Fight 1-7 2 times",
            "Fight 1-7 2 times, used 1 medicine (1 expiring), used 1 stone, drops:\ntotal drops: 源岩 × 2",
        ] {
            for result in [command(output, exit: 1), command(output, timeout: true),
                           command(output, cancelled: true), command(output + "\nGameOffline")] {
                XCTAssertEqual(FightObservation().result(for: result, configuredStage: nil).status, .unconfirmed)
            }
        }
        XCTAssertEqual(FightObservation().result(for: command(exit: 1), configuredStage: nil).status, .failed)
    }

    func testMissingAnnihilationEntranceDoesNotProveWeeklyLimit() {
        var observation = FightObservation()
        observation.consume(noAnnihilation)
        observation.consume(callback("TaskChainCompleted", #"{"taskchain":"Fight"}"#))
        XCTAssertEqual(observation.result(for: command(), configuredStage: "Annihilation").reason, .navigationUnavailable)
        XCTAssertEqual(observation.result(for: command(), configuredStage: "Annihilation").status, .unconfirmed)
    }

    func testNoOpRequiresFightLoopOrExplicitWeeklyProgress() {
        var observation = FightObservation()
        observation.consume(noSanity.replacingOccurrences(of: "FightBegin", with: "StartUp"))
        XCTAssertEqual(observation.result(for: command(), configuredStage: nil).status, .unconfirmed)
        observation.consume(noSanity)
        XCTAssertEqual(observation.result(for: command(), configuredStage: nil).reason, .insufficientSanity)
        XCTAssertEqual(observation.result(for: command(), configuredStage: nil).status, .unnecessary)
        var weekly = FightObservation()
        weekly.consume(callback("SubTaskExtraInfo", #"{"taskchain":"Fight","what":"StageDrops","details":{"annihilation_weekly_process":[1800,1800]}}"#))
        XCTAssertEqual(weekly.result(for: command(), configuredStage: "Annihilation").reason, .weeklyLimit)
        XCTAssertEqual(weekly.result(for: command(), configuredStage: "Annihilation").status, .unnecessary)
    }

    func testUnrelatedMalformedAndOCRLinesCannotCompleteFight() {
        var observation = FightObservation()
        observation.consume(stageDrops.replacingOccurrences(of: "Fight", with: "Mall"))
        observation.consume("OCR: NoStone Annihilation StageDrops")
        observation.consume(callback("SubTaskExtraInfo", "{broken"))
        XCTAssertEqual(observation.result(for: command(), configuredStage: nil).status, .unconfirmed)
    }

    func testRotatedEvidenceIsReadInOrderAndOnlyCallbacksAreRetained() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appending(path: "debug"), withIntermediateDirectories: true)
        try (battleStart + "\n").write(to: root.appending(path: "debug/asst.bak.log"), atomically: true, encoding: .utf8)
        try ("unrelated OCR text\n" + stageDrops + "\n").write(to: root.appending(path: "debug/asst.log"), atomically: true, encoding: .utf8)
        let evidence = FightCommandEvidence.read(from: root)
        XCTAssertEqual(evidence.observation.result(for: command(), configuredStage: nil).status, .completed)
        XCTAssertFalse(evidence.callbacks.contains("unrelated OCR text"))
    }

    func testWeeklyPolicyRequiresNewSchemaWhileHistoryRemainsReadable() throws {
        let data = Data(#"{"enabled":true,"settingsMode":"custom","stageStrategy":"fixed","stage":"1-7","drGrandet":false}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(FightConfiguration.self, from: data))
        let summary = try JSONDecoder().decode(WorkflowRunSummary.self, from: Data(#"{"completedSteps":1,"failedSteps":0,"unexecutedSteps":0,"totalSteps":1}"#.utf8))
        XCTAssertEqual(summary.unconfirmedSteps, 0)
        XCTAssertEqual(summary.unnecessarySteps, 0)
        XCTAssertEqual(AppConfiguration.currentSchemaVersion, 7)
    }

    func testNoOpDoesNotBecomeSuccessfulCheckpoint() throws {
        let key = "test"
        var state = ExecutionState(dateKey: ExecutionStateStore.todayKey)
        state.record(FightResult(status: .unnecessary, reason: .insufficientSanity), for: key)
        XCTAssertTrue(state.isResolved(key))
        XCTAssertFalse(state.completedSteps.contains(key))
        state.record(FightResult(status: .unconfirmed), for: key)
        XCTAssertFalse(state.isResolved(key))
        XCTAssertTrue(state.needsFightConfirmation(key))
        var progress = FightProgress(regularStage: "1-7")
        progress.annihilation = FightResult(status: .completed, times: 1)
        state.fightProgress = [key: progress]
        XCTAssertFalse(state.needsFightConfirmation(key), "A regular phase that was never dispatched can safely resume")
        state.fightProgress?[key]?.regular = FightResult(status: .unconfirmed)
        XCTAssertTrue(state.needsFightConfirmation(key), "A dispatched phase requires explicit retry")
        XCTAssertEqual(try JSONDecoder().decode(ExecutionState.self, from: JSONEncoder().encode(state)), state)
    }
}

private actor FightTestCommands: CommandRunning {
    struct Reply: Sendable {
        var result: CommandResult
        var callbacks: String? = nil
    }
    struct Call: Sendable {
        let name: String
        let taskJSON: Data
        let statePath: String?
        let stateBeforeDispatch: ExecutionState
        let sanityBeforeDispatch: AccountSanityState?
        let weeklyBeforeDispatch: WeeklyAnnihilationState
    }
    var replies: [Reply]
    var calls: [Call] = []
    let directories: AppDirectories
    let blockStateSave: Bool
    let blockWeeklySave: Bool
    let inspection: FightStageInspection
    let inspectionDetail: String?
    let inspectionFailure: CommandResult?

    init(_ replies: [Reply], directories: AppDirectories, blockStateSave: Bool, blockWeeklySave: Bool,
         inspection: FightStageInspection, inspectionDetail: String?, inspectionFailure: CommandResult?) {
        self.replies = replies
        self.directories = directories
        self.blockStateSave = blockStateSave
        self.blockWeeklySave = blockWeeklySave
        self.inspection = inspection
        self.inspectionDetail = inspectionDetail
        self.inspectionFailure = inspectionFailure
    }

    func run(executable: String, arguments: [String], environment: [String: String], timeout: TimeInterval,
             observeCancellation: Bool, startupScreenshotPolicy: StartupScreenshotPolicy?,
             startupUpdateWait: StartupUpdateWait?) async throws -> CommandResult {
        if arguments.count == 3, arguments[0] == "dir", arguments[2] == "--batch" {
            let path = directories.root.appending(path: "maa-\(arguments[1])").path
            return FileManager.default.fileExists(atPath: path) ? command(path) : command(exit: 1)
        }
        let isStartup = try isStartupTask(arguments: arguments, environment: environment)
        if isStartup, blockStateSave {
            try FileManager.default.removeItem(at: directories.executionState)
            try FileManager.default.createDirectory(at: directories.executionState, withIntermediateDirectories: true)
        }
        if isStartup, blockWeeklySave {
            try FileManager.default.createDirectory(at: directories.weeklyAnnihilation, withIntermediateDirectories: true)
        }
        guard arguments.first == "run", !isStartup else { return command(exit: arguments.first == "dir" ? 1 : 0) }
        let name = arguments[1]
        if name == FightStageInspection.taskName {
            XCTAssertNotEqual(environment["MAA_CONFIG_DIR"], directories.maaConfig.path)
            try writeInspectionFixture(inspection, environment: environment, detail: inspectionDetail)
            return inspectionFailure ?? command()
        }
        let data = try Data(contentsOf: directories.maaConfig.appending(path: "tasks/\(name).json"))
        calls.append(Call(name: name, taskJSON: data, statePath: environment["MAA_STATE_DIR"],
                          stateBeforeDispatch: ExecutionStateStore(directories: directories).loadSnapshot(),
                          sanityBeforeDispatch: try? AccountSanityStore(directories: directories).load(),
                          weeklyBeforeDispatch: try WeeklyAnnihilationStore(directories: directories).load()))
        let reply = replies.isEmpty ? Reply(result: command()) : replies.removeFirst()
        if let callbacks = reply.callbacks, let path = environment["MAA_STATE_DIR"] {
            let root = URL(filePath: path).appending(path: "debug")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try (callbacks + "\n").write(to: root.appending(path: "asst.log"), atomically: true, encoding: .utf8)
        } else {
            try writeFightSettlementFixture(reply.result, environment: environment)
        }
        return reply.result
    }

    func recordedCalls() -> [Call] { calls }
}

@MainActor
private final class FightTestRuntime: PortProbing, GameProcessControlling {
    var running = false
    var launches = 0
    var events: [RunnerEvent] = []
    func inspect(_ value: String, observeCancellation: Bool) async throws -> PortState {
        running ? .listening([testGameInstance.pid]) : .closed
    }
    func instances(for client: ClientConfiguration) -> [GameProcessIdentity] { running ? [testGameInstance] : [] }
    func launch(_ client: ClientConfiguration) async throws -> GameProcessIdentity {
        running = true
        launches += 1
        return testGameInstance
    }

    func isOpen(_ value: String, observeCancellation: Bool) async -> Bool { running }
    func wait(forOpen: Bool, address: String, timeout: TimeInterval, observeCancellation: Bool) async -> Bool {
        if forOpen { running = true }
        return running == forOpen
    }
    func isRunning(_ client: ClientConfiguration) -> Bool { running }
    func terminate(_ client: ClientConfiguration, instance: GameProcessIdentity, force: Bool) -> Bool { running = false; return true }
    func record(_ event: RunnerEvent) { events.append(event) }
}

@MainActor
private final class FightFixture {
    let root = FileManager.default.temporaryDirectory.appending(path: "fight-tests-\(UUID())")
    let account = AccountConfiguration(name: "测试账号")
    var client: ClientConfiguration
    var plan = AutomationPlan.lightRoutine
    var now = ISO8601DateFormatter().date(from: "2026-09-09T00:00:00Z")!
    let runtime = FightTestRuntime()
    var inspection: FightStageInspection = .unknown
    var inspectionDetail: String?
    var inspectionFailure: CommandResult?
    var directories: AppDirectories { AppDirectories(root: root) }
    var configuration: AppConfiguration { AppConfiguration(cliPath: "/usr/bin/true", clients: [client], plans: [plan]) }
    var step: WorkflowStep { WorkflowStep(planID: plan.id, clientID: client.id, accountID: account.id, task: .fight) }
    var state: ExecutionState { ExecutionStateStore(directories: directories).loadSnapshot() }
    var emptyState: ExecutionState {
        var state = ExecutionState().forGameDays(of: [client], at: now)
        state.startRound(for: plan.id, at: now)
        return state
    }

    init(priority: Bool = false, award: Bool = false) throws {
        let app = root.appending(path: "Test.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        client = ClientConfiguration(name: "测试客户端", kind: .yoStarJP, appPath: app.path,
                                     address: "127.0.0.1:65492", profileName: "fight-test",
                                     bundleIdentifier: "dev.automaa.tests.fight", accounts: [account])
        plan.recruit.enabled = false
        plan.infrast.enabled = false
        plan.mall.enabled = false
        plan.award.enabled = award
        plan.fight.stageStrategy = .fixed
        plan.fight.stage = "1-7"
        plan.fight.weeklyAnnihilation.enabled = priority
        plan.policy.hotUpdateBeforeRun = false
        plan.policy.maxRetries = 2
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }

    func writeStageCodes(_ codes: [String]) throws {
        let resources = root.appending(path: "maa-cache/resource")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: codes.map { ["code": $0, "dropInfos": []] as [String: Any] })
        try data.write(to: resources.appending(path: "stages.json"))
    }

    func writeStageActivities() throws {
        let cache = root.appending(path: "maa-cache")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 9 * 3600)
        formatter.dateFormat = "yyyy/MM/dd HH:mm:ss"
        let start = formatter.string(from: now.addingTimeInterval(-3600))
        let end = formatter.string(from: now)
        let later = formatter.string(from: now.addingTimeInterval(3600))
        let json = """
        {"YoStarJP":{"sideStoryStage":{
          "expired":{
            "Activity":{"TimeZone":9,"UtcStartTime":"\(start)","UtcExpireTime":"\(end)"},
            "Stages":[{"Value":"ZZ-7"},{"Value":"ZZ-8"}]
          },
          "open":{
            "Activity":{"TimeZone":9,"UtcStartTime":"\(start)","UtcExpireTime":"\(later)"},
            "Stages":[{"Value":"YY-8"}]
          }
        }}}
        """
        let file = cache.appending(path: "StageActivityV2.json")
        try json.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
    }

    func run(_ replies: [FightTestCommands.Reply], retry: Bool = false, reviewedFight: FightRecoveryItem? = nil, blockStateSave: Bool = false,
             blockWeeklySave: Bool = false, request: WorkflowRunRequest? = nil, includingUncertain: [FightRecoveryItem] = []) async -> (WorkflowReport, [FightTestCommands.Call]) {
        let commands = FightTestCommands(replies, directories: directories, blockStateSave: blockStateSave,
                                         blockWeeklySave: blockWeeklySave, inspection: inspection, inspectionDetail: inspectionDetail,
                                         inspectionFailure: inspectionFailure)
        let runner = WorkflowRunner(directories: directories, portProbe: runtime, gameController: runtime,
                                    shutdownPolicy: ClientShutdownPolicy(maaGracePeriod: 0, systemGracePeriod: 0, forcedGracePeriod: 0),
                                    commandRunner: commands, now: { [self] in now }, eventSink: runtime.record)
        let current = state.currentRound(for: plan.id).flatMap { GameDay.contains($0.startedAt, for: client.kind, at: now) ? $0 : nil }
        let request = request ?? current.map { .resume(roundID: $0.id) } ?? .newRound
        let report = await runner.run(configuration, planID: plan.id, request: request,
                                      retryStep: retry ? step : nil, reviewedFight: reviewedFight, includingUncertainFights: includingUncertain)
        return (report, await commands.recordedCalls())
    }
}

@MainActor
final class FightWorkflowTests: XCTestCase {
    private func settledFight(at date: Date, drops: String = stageDrops) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        let time = formatter.string(from: date)
        let reading = callback("SubTaskExtraInfo", #"{"taskchain":"Fight","subtask":"FightTimesTask","what":"SanityBeforeStage","details":{"current_sanity":12,"max_sanity":135,"report_time":"\#(time)"}}"#)
        return [chainStart, battleStart, drops, reading,
                callback("TaskChainCompleted", #"{"taskchain":"Fight"}"#)].joined(separator: "\n")
    }

    func testReportUsesInstalledItemNamesAndFreshSanityForThisRunOnly() async throws {
        let fixture = try FightFixture()
        defer { fixture.cleanup() }
        for name in ["data", "cache", "library", "resource", "hot-update"] {
            try FileManager.default.createDirectory(at: fixture.root.appending(path: "maa-\(name)"), withIntermediateDirectories: true)
        }
        try Data().write(to: fixture.root.appending(path: "maa-library/libMaaCore.dylib"))
        try Data(#"{"30011":{"name":"源岩"}}"#.utf8).write(to: fixture.root.appending(path: "maa-resource/item_index.json"))
        fixture.now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 60)
        let drops = callback("SubTaskExtraInfo", #"{"taskchain":"Fight","what":"StageDrops","details":{"stage":{"stageCode":"1-7"},"cur_times":1,"drops":[{"itemId":"30011","itemName":"private","quantity":4}]}}"#)
        let (report, _) = await fixture.run([.init(result: command(), callbacks: settledFight(at: fixture.now, drops: drops))])
        XCTAssertTrue(report.isSuccess)
        let account = try XCTUnwrap(report.accounts.first)
        XCTAssertEqual(account.battles.map(\.stage), ["1-7"])
        XCTAssertEqual(account.drops.map(\.summary), ["源岩 × 4"])
        XCTAssertEqual(account.sanity, SanityReading(current: 12, maximum: 135, observedAt: fixture.now))

        try ConfigurationStore(directories: fixture.directories).save(fixture.configuration)
        let status = try RemoteStatus.read(in: fixture.directories, now: fixture.now)
        let run = try XCTUnwrap(status.history.first)
        XCTAssertTrue(run.hasReport)
        let remote = try XCTUnwrap(RemoteStatus.report(for: run.id, in: fixture.directories))
        XCTAssertEqual(remote.accounts.first?.server, "日服")
        XCTAssertEqual(remote.accounts.first?.battles, ["1-7 × 1"])
        XCTAssertEqual(remote.accounts.first?.drops, account.drops)
        XCTAssertEqual(remote.accounts.first?.sanity?.current, 12)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(remote), as: UTF8.self).contains("private"))

        let (resumed, calls) = await fixture.run([])
        XCTAssertTrue(calls.isEmpty)
        XCTAssertTrue(resumed.accounts.allSatisfy { $0.battles.isEmpty && $0.drops.isEmpty && $0.sanity == nil })
    }

    func testSanityIsRestoredAfterRejectedStageButStaysStaleAfterMissingCallbacks() async throws {
        for (reply, reliable) in [(navigationFailure, true), ("", false)] {
            let fixture = try FightFixture()
            defer { fixture.cleanup() }
            let store = AccountSanityStore(directories: fixture.directories)
            let reading = SanityReading(current: 54, maximum: 135, observedAt: fixture.now)
            try store.record(reading, client: fixture.client, account: fixture.account)
            let (_, calls) = await fixture.run([.init(result: command(exit: 1), callbacks: reply)])
            XCTAssertEqual(calls.count, 1)
            XCTAssertEqual(calls.first?.sanityBeforeDispatch?.reading(client: fixture.client, account: fixture.account)?.isReliable, false)
            let saved = try XCTUnwrap(store.load().reading(client: fixture.client, account: fixture.account))
            XCTAssertEqual(saved.observedAt, reading.observedAt)
            XCTAssertEqual(saved.isReliable, reliable)
        }
    }

    func testReadingAfterSettlementSurvivesASkippedFightAndExpiresWhenCreditFightIsDispatched() async throws {
        let fixture = try FightFixture()
        defer { fixture.cleanup() }
        let store = AccountSanityStore(directories: fixture.directories)
        fixture.now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - 60)
        let (older, _) = await fixture.run([.init(result: command(), callbacks: settledFight(at: fixture.now.addingTimeInterval(-120)))])
        XCTAssertTrue(older.isSuccess)
        XCTAssertNil(older.accounts.first?.sanity)
        XCTAssertNil(try store.load().reading(client: fixture.client, account: fixture.account))
        let (first, _) = await fixture.run([.init(result: command(), callbacks: settledFight(at: fixture.now))], request: .newRound)
        XCTAssertTrue(first.isSuccess)
        let reading = try XCTUnwrap(store.load().reading(client: fixture.client, account: fixture.account))
        XCTAssertEqual(reading.current, 12)
        XCTAssertEqual(reading.maximum, 135)
        XCTAssertTrue(reading.isReliable)
        let (_, skipped) = await fixture.run([])
        XCTAssertTrue(skipped.isEmpty)
        XCTAssertEqual(try store.load().reading(client: fixture.client, account: fixture.account), reading)

        fixture.plan.fight.enabled = false
        fixture.plan.mall.enabled = true
        fixture.plan.mall.creditFight = true
        fixture.plan.mall.usesCustomSettings = false
        _ = await fixture.run([], request: .newRound)
        XCTAssertEqual(try store.load().reading(client: fixture.client, account: fixture.account), reading)
        fixture.plan.mall.usesCustomSettings = true
        _ = await fixture.run([], request: .newRound)
        XCTAssertEqual(try store.load().reading(client: fixture.client, account: fixture.account)?.isReliable, false)
    }

    func testUnreadableSanityCacheDoesNotAffectFightCompletion() async throws {
        let fixture = try FightFixture()
        defer { fixture.cleanup() }
        try Data("damaged".utf8).write(to: fixture.directories.accountSanity)
        let (report, _) = await fixture.run([.init(result: command("Fight 1-7 1 times"))])
        XCTAssertTrue(report.isSuccess)
        XCTAssertTrue(fixture.state.completedSteps.contains(fixture.step.key))
        XCTAssertTrue(fixture.runtime.events.contains { $0.log.level == .warning && $0.message.contains("理智记录") })
    }

    func testConfirmedRegularSettlementAfterDropRecognitionErrorPersistsAndRunsAward() async throws {
        let fixture = try FightFixture(award: true)
        defer { fixture.cleanup() }
        let start = callback("SubTaskStart", #"{"taskchain":"Fight","subtask":"ProcessTask","first":["FightBegin"],"details":{"task":"StartButton2"}}"#)
        let settlement = #"{"taskchain":"Fight","subtask":"ProcessTask","first":["FightBegin"],"details":{"task":"EndOfAction"}}"#
        let callbacks = [
            chainStart, start, try settlementCallbacks(stage: "1-7", kind: .regular),
            callback("SubTaskExtraInfo", #"{"taskchain":"Fight","subtask":"FightTimesTask","what":"SanityBeforeStage","details":{"current_sanity":6}}"#),
            callback("SubTaskExtraInfo", #"{"taskchain":"Fight","subtask":"FightTimesTask","what":"FightTimes","details":{"series":1,"times_finished":1,"sanity_cost":6}}"#),
            start,
            callback("SubTaskStart", settlement),
            callback("SubTaskError", #"{"taskchain":"Fight","subtask":"RecognizeDrops","why":"drop recognition error"}"#),
            callback("SubTaskCompleted", settlement),
            callback("SubTaskExtraInfo", #"{"taskchain":"Fight","subtask":"FightTimesTask","what":"SanityBeforeStage","details":{"current_sanity":0}}"#),
            callback("SubTaskExtraInfo", #"{"taskchain":"Fight","subtask":"FightTimesTask","what":"FightTimes","details":{"series":1,"times_finished":2,"sanity_cost":6}}"#),
            callback("TaskChainCompleted", #"{"taskchain":"Fight"}"#)
        ].joined(separator: "\n")
        let (report, calls) = await fixture.run([.init(result: command(), callbacks: callbacks)])
        XCTAssertTrue(report.isSuccess)
        XCTAssertEqual(report.succeededSteps, 2)
        XCTAssertEqual(calls.count, 2)
        XCTAssertTrue(calls.last?.name.hasSuffix("-award") == true)
        let state = fixture.state
        let result = try XCTUnwrap(state.fightResults?[fixture.step.key])
        XCTAssertEqual(result.status, .completed)
        XCTAssertEqual(result.times, 2)
        XCTAssertTrue(result.description.contains("掉落"))
        XCTAssertTrue(state.completedSteps.contains(fixture.step.key))
        XCTAssertFalse(state.needsFightConfirmation(fixture.step.key))
        let (_, repeated) = await fixture.run([])
        XCTAssertTrue(repeated.isEmpty)
    }

    func testNewRoundRunsConfiguredFightAndKeepsInterruptedRoundInHistory() async throws {
        let fixture = try FightFixture(award: true)
        defer { fixture.cleanup() }
        fixture.plan.fight.times = 4
        fixture.plan.fight.series = 2
        fixture.plan.fight.medicine = 1
        _ = await fixture.run([.init(result: command(timeout: true))])
        let previous = try XCTUnwrap(fixture.state.currentRound(for: fixture.plan.id))
        let (report, calls) = await fixture.run([.init(result: command("Fight 1-7 2 times")), .init(result: command())], request: .newRound)
        XCTAssertEqual(report.succeededSteps, 2)
        XCTAssertEqual(report.unconfirmedSteps, 0)
        XCTAssertEqual(calls.count, 2)
        let settings = try parameters(XCTUnwrap(calls.first))
        XCTAssertEqual(settings["stage"] as? String, "1-7")
        XCTAssertEqual(settings["times"] as? Int, 4)
        XCTAssertEqual(settings["series"] as? Int, 2)
        XCTAssertEqual(settings["medicine"] as? Int, 1)
        XCTAssertTrue(calls.last?.name.hasSuffix("-award") == true)
        XCTAssertNotEqual(fixture.state.currentRound(for: fixture.plan.id)?.id, previous.id)
        XCTAssertEqual(fixture.state.fightResults?[fixture.step.key]?.status, .completed)
        XCTAssertTrue(HistoryStore(directories: fixture.directories).load().contains {
            $0.roundID == previous.id && $0.fightResult?.status == .unconfirmed
        })
    }

    func testRestartRequiresTheSameUnfinishedRoundBeforeOpeningAClient() async throws {
        let fixture = try FightFixture(award: true)
        defer { fixture.cleanup() }
        var state = fixture.emptyState
        let round = try XCTUnwrap(state.currentRound(for: fixture.plan.id))
        state.record(.init(status: .unconfirmed, stage: "1-7", reason: .interruptedBattle), for: fixture.step.key, at: fixture.now)
        try ExecutionStateStore(directories: fixture.directories).save(state)

        let (stale, skipped) = await fixture.run([], request: .restart(roundID: UUID()))
        XCTAssertNotNil(stale.fatalError)
        XCTAssertTrue(skipped.isEmpty)
        XCTAssertEqual(fixture.state.currentRound(for: fixture.plan.id), round)

        let (restarted, calls) = await fixture.run([.init(result: command("Fight 1-7 1 times")), .init(result: command())],
                                                   request: .restart(roundID: round.id))
        XCTAssertNil(restarted.fatalError)
        XCTAssertEqual(calls.count, 2)
        XCTAssertTrue(calls.last?.name.hasSuffix("-award") == true)
        XCTAssertNotEqual(fixture.state.currentRound(for: fixture.plan.id)?.id, round.id)
        XCTAssertFalse(fixture.state.needsFightConfirmation(fixture.step.key))
    }

    func testNewRoundKeepsWeeklyCompletionAndRepeatsRegularFight() async throws {
        let fixture = try FightFixture(priority: true)
        defer { fixture.cleanup() }
        let weekly = try settlementCallbacks(stage: "Map", kind: .annihilation, weeklyProgress: [1800, 1800])
        _ = await fixture.run([.init(result: command(), callbacks: weekly), .init(result: command("Fight 1-7 1 times"))])
        let (report, calls) = await fixture.run([.init(result: command("Fight 1-7 1 times"))], request: .newRound)
        XCTAssertTrue(report.isSuccess)
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(try parameters(XCTUnwrap(calls.first))["stage"] as? String, "1-7")
        let state = try WeeklyAnnihilationStore(directories: fixture.directories).load()
        XCTAssertEqual(state.status(for: fixture.plan.fight.weeklyAnnihilation, client: fixture.client,
                                    accountID: fixture.account.id, at: fixture.now), .completed)
    }

    func testFailedCurrentStageKeepsConfirmedTargetAndDoesNotStartFallbackOrMarkCompletion() async throws {
        let fixture = try FightFixture()
        defer { fixture.cleanup() }
        fixture.plan.fight.stageStrategy = .rememberedRegular
        fixture.plan.fight.fallbackStage = "1-7"
        fixture.inspection = .regular("ZZ-EX-4")
        let callbacks = chainStart + "\n" + callback("SubTaskStart", #"{"taskchain":"Fight","first":["FightBegin"],"details":{"task":"StartButton1"}}"#)
            + "\n" + callback("TaskChainError", #"{"taskchain":"Fight"}"#)
        let (report, calls) = await fixture.run([.init(result: command(exit: 1), callbacks: callbacks)])
        XCTAssertFalse(report.isSuccess)
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(try parameters(calls[0])["stage"] as? String, "")
        let result = try XCTUnwrap(fixture.state.fightResults?[fixture.step.key])
        XCTAssertEqual(result.stage, "ZZ-EX-4")
        XCTAssertEqual(result.failurePhase, .battlePreparation)
        XCTAssertEqual(result.reason, .commandFailed)
        XCTAssertNil(result.fallbackFrom)
        XCTAssertFalse(fixture.state.completedSteps.contains(fixture.step.key))
        XCTAssertTrue(fixture.runtime.events.contains {
            $0.log.level == .error && $0.message.contains("ZZ-EX-4") && $0.message.contains("开战准备阶段")
        })
    }

    func testManualHandlingSkipsRegularWithoutBlockingOtherTasksOrWeeklyTopUps() async throws {
        for priority in [false, true] {
            let fixture = try FightFixture(priority: priority, award: true)
            defer { fixture.cleanup() }
            let original = FightResult(status: .unconfirmed, stage: "1-7", reason: .interruptedBattle, kind: .regular)
            var state = fixture.emptyState
            var progress = FightProgress(regularStage: "1-7")
            progress.regular = original
            if priority { progress.annihilation = .init(status: .unnecessary, reason: .insufficientSanity) }
            state.fightProgress = [fixture.step.key: progress]
            state.record(original, for: fixture.step.key)
            try state.handleRegularWithoutRetry(fixture.step, expected: original, at: fixture.now)
            try ExecutionStateStore(directories: fixture.directories).save(state)
            let report: WorkflowReport
            let calls: [FightTestCommands.Call]
            if priority {
                (report, calls) = await fixture.run([.init(result: command(), callbacks: closedAnnihilationEntrance)])
                XCTAssertEqual(calls.count, 2)
                XCTAssertEqual(try parameters(calls[0])["stage"] as? String, "Annihilation")
            } else {
                (report, calls) = await fixture.run([])
                XCTAssertEqual(calls.count, 1)
            }
            XCTAssertTrue(report.isSuccess)
            XCTAssertEqual(report.runSummary?.completedSteps, 1)
            XCTAssertEqual(report.runSummary?.manuallyHandledSteps, 1)
            XCTAssertFalse(fixture.state.completedSteps.contains(fixture.step.key))
            XCTAssertEqual(fixture.state.fightProgress?[fixture.step.key]?.regular, original)
            XCTAssertEqual(fixture.state.fightResults?[fixture.step.key]?.status, .manuallyHandled)
            let phases = fixture.runtime.events.last { $0.log.fightResult?.status == .manuallyHandled }?.log.executedFightPhases
            if priority { XCTAssertEqual(phases?.map(\.status), [.unnecessary]) }
            else { XCTAssertTrue(phases?.isEmpty ?? true) }
            let continuation = PlanContinuation(configuration: fixture.configuration, planID: fixture.plan.id,
                state: fixture.state, history: [], now: fixture.now)
            XCTAssertEqual(continuation.unconfirmed, 0)
            XCTAssertEqual(continuation.manuallyHandled, 1)
            XCTAssertTrue(continuation.fightRecoveryItems.isEmpty)
            XCTAssertFalse(fixture.runtime.running)
        }
    }

    func testInspectionFailureTimeoutAndCancellationNeverDispatchAFightOrFallback() async throws {
        for failure in [command(exit: 1), command(timeout: true), command(cancelled: true)] {
            let fixture = try FightFixture(priority: true)
            defer { fixture.cleanup() }
            fixture.plan.fight.stageStrategy = .rememberedRegular
            fixture.plan.fight.fallbackStage = "1-7"
            fixture.inspection = .regular("PA-8")
            fixture.inspectionFailure = failure
            let (report, calls) = await fixture.run([])
            XCTAssertFalse(report.isSuccess)
            XCTAssertTrue(calls.isEmpty)
            XCTAssertNil(fixture.state.fightResults?[fixture.step.key])
            XCTAssertFalse(fixture.runtime.running)
            XCTAssertEqual(report.cancelled, failure.cancelled)
        }
    }

    func testUnrecognizedInspectionPageContinuesOtherTasksWithoutDispatchingFight() async throws {
        let fixture = try FightFixture(priority: true, award: true)
        defer { fixture.cleanup() }
        fixture.plan.fight.stageStrategy = .rememberedRegular
        fixture.plan.fight.fallbackStage = "1-7"
        fixture.plan.policy.continueAfterStepFailure = true
        fixture.inspection = .pageUnrecognized

        let (report, calls) = await fixture.run([])
        XCTAssertEqual(report.failedSteps, 1)
        XCTAssertEqual(report.succeededSteps, 1)
        XCTAssertEqual(calls.count, 1)
        XCTAssertTrue(String(decoding: try XCTUnwrap(calls.first).taskJSON, as: UTF8.self).contains("Award"))
        XCTAssertFalse(fixture.state.isResolved(fixture.step.key))
        XCTAssertFalse(fixture.state.needsFightConfirmation(fixture.step.key))
        XCTAssertFalse(fixture.runtime.running)
    }

    func testUnconfirmedObservedStageRetryUsesFrozenStageInsteadOfInspectingAgain() async throws {
        let fixture = try FightFixture()
        defer { fixture.cleanup() }
        fixture.plan.fight.stageStrategy = .rememberedRegular
        fixture.inspection = .regular("PA-8")
        _ = await fixture.run([.init(result: command(timeout: true))])
        XCTAssertTrue(fixture.state.needsFightConfirmation(fixture.step.key))
        fixture.inspection = .regular("CE-6")
        fixture.inspectionFailure = command(exit: 1)
        let (report, calls) = await fixture.run([.init(result: command("Fight PA-8 1 times"))], retry: true)
        XCTAssertTrue(report.isSuccess)
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(try parameters(calls[0])["stage"] as? String, "PA-8")
    }

    func testStageLabelFragmentIsCheckedBeforeDispatchAndSettlement() async throws {
        for times in [1, 8] {
            let fixture = try FightFixture(award: true)
            defer { fixture.cleanup() }
            fixture.plan.fight.stageStrategy = .rememberedRegular
            try fixture.writeStageCodes(["UR-5", "1-7"])
            fixture.inspection = .regular("ONUR-5")
            fixture.inspectionDetail = "UR-5"
            let settlement = try settlementCallbacks(stage: "UR-5", kind: .regular, times: times)
            let (report, calls) = await fixture.run([.init(result: command(), callbacks: settlement), .init(result: command())])
            XCTAssertTrue(report.isSuccess)
            XCTAssertEqual(report.unconfirmedSteps, 0)
            XCTAssertEqual(calls.count, 2)
            let fight = try XCTUnwrap(calls.first)
            XCTAssertEqual(try parameters(fight)["stage"] as? String, "")
            XCTAssertEqual(fight.stateBeforeDispatch.fightProgress?[fixture.step.key]?.regularStage, "UR-5")
            XCTAssertEqual(fixture.state.fightResults?[fixture.step.key]?.times, times)
            XCTAssertEqual(try FightStageMemoryStore(directories: fixture.directories).load().stage(
                clientID: fixture.client.id, accountID: fixture.account.id), "UR-5")
        }
    }

    func testConflictingLabelReadingsNeverDispatchAGuessedTarget() async throws {
        for known in [nil, "CE-6"] {
            let fixture = try FightFixture()
            defer { fixture.cleanup() }
            fixture.plan.fight.stageStrategy = .rememberedRegular
            fixture.plan.fight.fallbackStage = ""
            try fixture.writeStageCodes(["UR-5", "CE-6"])
            fixture.inspection = .regular("ONUR-5")
            fixture.inspectionDetail = "R-5"
            let store = FightStageMemoryStore(directories: fixture.directories)
            var memory = FightStageMemory()
            if let known {
                memory.remember(known, clientID: fixture.client.id, accountID: fixture.account.id)
                try store.save(memory)
            }
            let (_, calls) = await fixture.run([.init(result: command(), callbacks: noSanity)])
            XCTAssertEqual(try calls.map { try parameters($0)["stage"] as? String }, known.map { [$0] } ?? [])
            if known == nil { XCTAssertEqual(fixture.state.fightResults?[fixture.step.key]?.reason, .missingRegularTarget) }
            XCTAssertEqual(try store.load().stage(clientID: fixture.client.id, accountID: fixture.account.id), known)
        }
    }

    func testCorrectedTargetStillRequiresMatchingSettlementAndCannotAutoRetry() async throws {
        let fixture = try FightFixture()
        defer { fixture.cleanup() }
        fixture.plan.fight.stageStrategy = .rememberedRegular
        fixture.plan.fight.fallbackStage = "1-7"
        try fixture.writeStageCodes(["UR-5", "1-7"])
        fixture.inspection = .regular("ONUR-5")
        fixture.inspectionDetail = "UR-5"
        let wrong = try settlementCallbacks(stage: "CE-6", kind: .regular)
        let (report, calls) = await fixture.run([.init(result: command(), callbacks: wrong)])
        XCTAssertEqual(report.unconfirmedSteps, 1)
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(fixture.state.fightProgress?[fixture.step.key]?.regularStage, "UR-5")
        XCTAssertEqual(fixture.state.fightResults?[fixture.step.key]?.reason, .unexpectedStage)
        XCTAssertTrue(fixture.state.needsFightConfirmation(fixture.step.key))
        XCTAssertFalse(fixture.state.completedSteps.contains(fixture.step.key))
        XCTAssertNil(try FightStageMemoryStore(directories: fixture.directories).load().stage(
            clientID: fixture.client.id, accountID: fixture.account.id))
        let (_, resumeCalls) = await fixture.run([])
        XCTAssertTrue(resumeCalls.isEmpty)
        XCTAssertTrue(fixture.state.needsFightConfirmation(fixture.step.key))
    }

    func testPollutedRecoveryDoesNotOverrideKnownTargetAfterTemporaryStage() async throws {
        let fixture = try FightFixture()
        defer { fixture.cleanup() }
        fixture.plan.fight.stageStrategy = .rememberedRegular
        try fixture.writeStageCodes(["UR-5", "1-7"])
        var memory = FightStageMemory()
        memory.remember("UR-5", clientID: fixture.client.id, accountID: fixture.account.id)
        memory.markRecoveryRequired(clientID: fixture.client.id, accountID: fixture.account.id,
                                    stage: "ONUR-5", temporaryStage: "1-7", at: fixture.now)
        let store = FightStageMemoryStore(directories: fixture.directories)
        try store.save(memory)
        fixture.inspection = .regular("ON1-7")
        fixture.inspectionDetail = "1-7"
        let (_, calls) = await fixture.run([.init(result: command(), callbacks: noSanity)])
        XCTAssertEqual(try calls.map { try parameters($0)["stage"] as? String }, ["UR-5"])
        let saved = try store.load()
        XCTAssertEqual(saved.stage(clientID: fixture.client.id, accountID: fixture.account.id), "UR-5")
        XCTAssertEqual(saved.entries.first?.temporaryStage, "1-7")
        XCTAssertEqual(saved.entries.first?.recoveryRequiredAt, fixture.now)
    }

    func testUnexpectedSettlementAfterInspectionRemainsUnconfirmedWithoutLearningOrFallback() async throws {
        for kind in [FightKind.regular, .annihilation] {
            let fixture = try FightFixture()
            defer { fixture.cleanup() }
            fixture.plan.fight.stageStrategy = .rememberedRegular
            fixture.plan.fight.fallbackStage = "1-7"
            fixture.inspection = .regular("PA-8")
            let callbacks = try settlementCallbacks(stage: kind == .regular ? "CE-6" : "Annihilation", kind: kind)
            let (report, calls) = await fixture.run([.init(result: command(), callbacks: callbacks)])
            XCTAssertFalse(report.isSuccess)
            XCTAssertEqual(calls.count, 1)
            XCTAssertEqual(fixture.state.fightResults?[fixture.step.key]?.reason, .unexpectedStage)
            XCTAssertEqual(fixture.state.fightResults?[fixture.step.key]?.failurePhase, .battleOrSettlement)
            XCTAssertTrue(fixture.state.needsFightConfirmation(fixture.step.key))
            XCTAssertNil(try FightStageMemoryStore(directories: fixture.directories).load().stage(
                clientID: fixture.client.id, accountID: fixture.account.id))
        }
    }

    func testUnavailableLastBattleCanUseConfiguredFallbackWithoutLearningIt() async throws {
        let fixture = try FightFixture()
        defer { fixture.cleanup() }
        fixture.plan.fight.stageStrategy = .rememberedRegular
        fixture.plan.fight.fallbackStage = "1-7"
        fixture.inspection = .unavailable
        let (report, calls) = await fixture.run([.init(result: command("Fight 1-7 1 times"))])
        XCTAssertTrue(report.isSuccess)
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(try parameters(calls[0])["stage"] as? String, "1-7")
        XCTAssertEqual(fixture.state.fightResults?[fixture.step.key]?.fallbackFrom, "")
        XCTAssertNil(try FightStageMemoryStore(directories: fixture.directories).load().stage(
            clientID: fixture.client.id, accountID: fixture.account.id))
    }

    func testFailedFixedStageDoesNotReplaceAnotherPlansRecoveryTarget() async throws {
        let fixture = try FightFixture()
        defer { fixture.cleanup() }
        fixture.plan.fight.stage = "AP-5"
        fixture.plan.fight.fallbackStage = "1-7"
        var memory = FightStageMemory()
        memory.remember("PA-8", clientID: fixture.client.id, accountID: fixture.account.id)
        let store = FightStageMemoryStore(directories: fixture.directories)
        try store.save(memory)
        let (report, _) = await fixture.run([
            .init(result: command(exit: 1), callbacks: navigationFailure), .init(result: command("Fight 1-7 1 times"))
        ])
        XCTAssertTrue(report.isSuccess)
        XCTAssertEqual(try store.load().stage(clientID: fixture.client.id, accountID: fixture.account.id), "PA-8")
    }

    func testCurrentRegularStageOverridesOldMemoryWhenWeekIsComplete() async throws {
        for weeklyEnabled in [false, true] {
            let fixture = try FightFixture(priority: weeklyEnabled)
            defer { fixture.cleanup() }
            fixture.plan.fight.stageStrategy = .rememberedRegular
            fixture.inspection = .regular("PA-8")
            var memory = FightStageMemory()
            memory.remember("1-7", clientID: fixture.client.id, accountID: fixture.account.id)
            let store = FightStageMemoryStore(directories: fixture.directories)
            try store.save(memory)
            var weekly = WeeklyAnnihilationState()
            weekly.record(.init(status: .unnecessary, reason: .weeklyLimit), client: fixture.client,
                          accountID: fixture.account.id, weekStart: GameWeek(client: fixture.client.kind, at: fixture.now).start)
            try WeeklyAnnihilationStore(directories: fixture.directories).save(weekly)
            let (report, calls) = await fixture.run([.init(result: command("Fight PA-8 2 times"))])
            XCTAssertTrue(report.isSuccess)
            XCTAssertEqual(calls.count, 1)
            XCTAssertEqual(try parameters(calls[0])["stage"] as? String, "")
            XCTAssertEqual(calls[0].stateBeforeDispatch.fightProgress?[fixture.step.key]?.regularStage, "PA-8")
            XCTAssertEqual(try store.load().stage(clientID: fixture.client.id, accountID: fixture.account.id), "PA-8")
        }
    }

    func testFirstRunCanLearnGameStageWithoutAStoredTarget() async throws {
        let fixture = try FightFixture()
        defer { fixture.cleanup() }
        fixture.plan.fight.stageStrategy = .rememberedRegular
        fixture.inspection = .regular("PA-7")
        let (report, calls) = await fixture.run([.init(result: command("Fight PA-7 1 times"))])
        XCTAssertTrue(report.isSuccess)
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(try FightStageMemoryStore(directories: fixture.directories).load().stage(
            clientID: fixture.client.id, accountID: fixture.account.id), "PA-7")
    }

    func testAnnihilationIsIdentifiedBeforeAnyFightAndRestoresMemory() async throws {
        let fixture = try FightFixture()
        defer { fixture.cleanup() }
        fixture.plan.fight.stageStrategy = .rememberedRegular
        fixture.inspection = .annihilation
        var memory = FightStageMemory()
        memory.remember("PA-8", clientID: fixture.client.id, accountID: fixture.account.id)
        try FightStageMemoryStore(directories: fixture.directories).save(memory)
        let (report, calls) = await fixture.run([.init(result: command("Fight PA-8 1 times"))])
        XCTAssertTrue(report.isSuccess)
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(try parameters(calls[0])["stage"] as? String, "PA-8")
    }

    func testWeeklyAnnihilationSnapshotsObservedStageBeforeReplacingGameLastBattle() async throws {
        let fixture = try FightFixture(priority: true)
        defer { fixture.cleanup() }
        fixture.plan.fight.stageStrategy = .rememberedRegular
        try fixture.writeStageCodes(["PA-8"])
        fixture.inspection = .regular("ONPA-8")
        fixture.inspectionDetail = "PA-8"
        let callbacks = try settlementCallbacks(stage: "Annihilation", kind: .annihilation, weeklyProgress: [1800, 1800])
        let (report, calls) = await fixture.run([
            .init(result: command(), callbacks: callbacks), .init(result: command("Fight PA-8 2 times"))
        ])
        XCTAssertTrue(report.isSuccess)
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(try parameters(calls[0])["stage"] as? String, "Annihilation")
        XCTAssertEqual(calls[0].stateBeforeDispatch.fightProgress?[fixture.step.key]?.regularStage, "PA-8")
        XCTAssertEqual(try parameters(calls[1])["stage"] as? String, "PA-8")
    }

    func testTemporaryFallbackDoesNotBecomeTheNextGameTargetAndManualChangeWins() async throws {
        let fixture = try FightFixture()
        defer { fixture.cleanup() }
        fixture.plan.fight.stageStrategy = .rememberedRegular
        fixture.plan.fight.fallbackStage = "1-7"
        fixture.inspection = .regular("PA-8")
        let store = FightStageMemoryStore(directories: fixture.directories)
        let (first, calls) = await fixture.run([
            .init(result: command(exit: 1), callbacks: lastStageFailure), .init(result: command("Fight 1-7 2 times"))
        ])
        XCTAssertTrue(first.isSuccess)
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(try store.load().stage(clientID: fixture.client.id, accountID: fixture.account.id), "PA-8")
        fixture.plan.id = UUID()
        fixture.inspection = .regular("1-7")
        let (second, restored) = await fixture.run([.init(result: command("Fight PA-8 1 times"))])
        XCTAssertTrue(second.isSuccess)
        XCTAssertEqual(try parameters(restored[0])["stage"] as? String, "PA-8")
        fixture.plan.id = UUID()
        fixture.inspection = .regular("CE-6")
        let (third, changed) = await fixture.run([.init(result: command("Fight CE-6 1 times"))])
        XCTAssertTrue(third.isSuccess)
        XCTAssertEqual(try parameters(changed[0])["stage"] as? String, "")
        XCTAssertEqual(try store.load().stage(clientID: fixture.client.id, accountID: fixture.account.id), "CE-6")
    }

    func testFailedCurrentStageTriesMemoryThenConfiguredFallbackOnceEach() async throws {
        let fixture = try FightFixture()
        defer { fixture.cleanup() }
        fixture.plan.fight.stageStrategy = .rememberedRegular
        fixture.plan.fight.fallbackStage = "1-7"
        fixture.inspection = .regular("PA-8")
        var memory = FightStageMemory()
        memory.remember("AP-5", clientID: fixture.client.id, accountID: fixture.account.id)
        let store = FightStageMemoryStore(directories: fixture.directories)
        try store.save(memory)
        let (report, calls) = await fixture.run([
            .init(result: command(exit: 1), callbacks: lastStageFailure),
            .init(result: command(exit: 1), callbacks: navigationFailure),
            .init(result: command("Fight 1-7 1 times"))
        ])
        XCTAssertTrue(report.isSuccess)
        XCTAssertEqual(try calls.map { try parameters($0)["stage"] as? String }, ["", "AP-5", "1-7"])
        XCTAssertEqual(try store.load().stage(clientID: fixture.client.id, accountID: fixture.account.id), "PA-8")
        XCTAssertEqual(fixture.state.fightResults?[fixture.step.key]?.fallbackFrom, "PA-8")
    }

    func testCompletedWeekKeepsAnExplicitRegularTargetInEveryParameterMode() async throws {
        for custom in [true, false] {
            let fixture = try FightFixture(priority: true)
            defer { fixture.cleanup() }
            fixture.plan.fight.stageStrategy = .gameCurrentOrLast
            fixture.plan.fight.usesCustomSettings = custom
            var memory = FightStageMemory()
            memory.remember("1-7", clientID: fixture.client.id, accountID: fixture.account.id)
            try FightStageMemoryStore(directories: fixture.directories).save(memory)
            var weekly = WeeklyAnnihilationState()
            weekly.record(.init(status: .unnecessary, reason: .weeklyLimit), client: fixture.client,
                          accountID: fixture.account.id, weekStart: GameWeek(client: fixture.client.kind, at: fixture.now).start)
            try WeeklyAnnihilationStore(directories: fixture.directories).save(weekly)
            let (report, calls) = await fixture.run([.init(result: command("Fight 1-7 1 times"))])
            XCTAssertTrue(report.isSuccess)
            XCTAssertEqual(calls.count, 1)
            XCTAssertEqual(try parameters(XCTUnwrap(calls.first))["stage"] as? String, "1-7")
        }
    }

    func testExpiredRememberedActivityGoesStraightToFallbackWithoutReplacingMemory() async throws {
        for inspection in [FightStageInspection.annihilation, .unavailable, .unknown] {
            let fixture = try FightFixture()
            defer { fixture.cleanup() }
            try fixture.writeStageActivities()
            fixture.plan.fight.stageStrategy = .rememberedRegular
            fixture.plan.fight.fallbackStage = "1-7"
            fixture.inspection = inspection
            let store = FightStageMemoryStore(directories: fixture.directories)
            var memory = FightStageMemory()
            memory.remember("ZZ-7", clientID: fixture.client.id, accountID: fixture.account.id)
            try store.save(memory)

            let (report, calls) = await fixture.run([.init(result: command("Fight 1-7 1 times"))])
            XCTAssertTrue(report.isSuccess)
            XCTAssertEqual(try calls.map { try parameters($0)["stage"] as? String }, ["1-7"])
            XCTAssertEqual(fixture.runtime.launches, 1)
            XCTAssertEqual(fixture.runtime.events.filter { $0.phase == .switchingAccount && $0.log.level == .success }.count, 1)
            let progress = try XCTUnwrap(calls.first?.stateBeforeDispatch.fightProgress?[fixture.step.key])
            XCTAssertEqual(progress.regularStage, "ZZ-7")
            XCTAssertEqual(progress.fallbackStage, "1-7")
            XCTAssertEqual(fixture.state.fightResults?[fixture.step.key]?.fallbackFrom, "ZZ-7")
            let saved = try store.load()
            XCTAssertEqual(saved.stage(clientID: fixture.client.id, accountID: fixture.account.id), "ZZ-7")
            XCTAssertTrue(saved.requiresRecovery(clientID: fixture.client.id, accountID: fixture.account.id))
            XCTAssertFalse(fixture.runtime.running)
        }
    }

    func testExpiredFixedActivityWithoutUsableFallbackFailsBeforeDispatch() async throws {
        for fallback in ["", "ZZ-8"] {
            let fixture = try FightFixture()
            defer { fixture.cleanup() }
            try fixture.writeStageActivities()
            fixture.plan.fight.stage = "ZZ-7"
            fixture.plan.fight.fallbackStage = fallback
            let (report, calls) = await fixture.run([])
            XCTAssertEqual(report.failedSteps, 1)
            XCTAssertTrue(calls.isEmpty)
            let result = try XCTUnwrap(fixture.state.fightResults?[fixture.step.key])
            XCTAssertEqual(result.status, .failed)
            XCTAssertEqual(result.reason, .stageUnavailable)
            XCTAssertEqual(result.failurePhase, .navigation)
            XCTAssertEqual(result.times, 0)
            XCTAssertFalse(fixture.state.isResolved(fixture.step.key))
            XCTAssertFalse(fixture.state.needsFightConfirmation(fixture.step.key))
        }
    }

    func testExpiredFallbackIsNotDispatchedAfterNavigationFailure() async throws {
        let fixture = try FightFixture()
        defer { fixture.cleanup() }
        try fixture.writeStageActivities()
        fixture.plan.fight.fallbackStage = "ZZ-7"
        let (report, calls) = await fixture.run([.init(result: command(exit: 1), callbacks: navigationFailure)])
        XCTAssertEqual(report.failedSteps, 1)
        XCTAssertEqual(try calls.map { try parameters($0)["stage"] as? String }, ["1-7"])
        XCTAssertFalse(fixture.state.isResolved(fixture.step.key))
    }

    func testExpiredStageCannotReplaceAnUnconfirmedBattleOnRetry() async throws {
        let fixture = try FightFixture()
        defer { fixture.cleanup() }
        fixture.plan.fight.stage = "ZZ-7"
        fixture.plan.fight.fallbackStage = "1-7"
        let interrupted = try [chainStart, settlementCallbacks(stage: "ZZ-7", kind: .regular, times: 2), battleStart]
            .joined(separator: "\n")
        _ = await fixture.run([.init(result: command("Fight ZZ-7 2 times", timeout: true), callbacks: interrupted)])
        let previous = try XCTUnwrap(fixture.state.fightProgress?[fixture.step.key])
        XCTAssertEqual(previous.regular?.status, .unconfirmed)
        XCTAssertEqual(previous.regular?.times, 2)
        try fixture.writeStageActivities()
        fixture.runtime.events.removeAll()
        let (_, calls) = await fixture.run([], retry: true)
        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(fixture.state.fightProgress?[fixture.step.key], previous)
        XCTAssertTrue(fixture.state.needsFightConfirmation(fixture.step.key))
        XCTAssertTrue(fixture.runtime.events.contains { $0.message.contains("ZZ-7 已结束") })
        let event = try XCTUnwrap(fixture.runtime.events.last { $0.log.fightResult != nil })
        XCTAssertEqual(event.log.carriedForwardFight, true)
        XCTAssertNil(event.log.fightResult?.totalDrops)
        XCTAssertTrue(event.log.executedFightPhases?.isEmpty ?? true)
    }

    func testExpiredStageAfterAnnihilationCanResumeWithoutRepeatingAnnihilation() async throws {
        let fixture = try FightFixture(priority: true)
        defer { fixture.cleanup() }
        fixture.plan.fight.stage = "ZZ-7"
        fixture.plan.fight.times = 3
        try fixture.writeStageActivities()
        let (_, calls) = await fixture.run([.init(result: command("Fight Annihilation 1 times"))])
        XCTAssertEqual(try calls.map { try parameters($0)["stage"] as? String }, ["Annihilation"])
        XCTAssertEqual(fixture.state.fightProgress?[fixture.step.key]?.regular?.retryBudget?.remaining, 3)
        fixture.plan.fight.fallbackStage = "1-7"
        let (report, resumed) = await fixture.run([.init(result: command("Fight 1-7 3 times"))])
        XCTAssertTrue(report.isSuccess)
        XCTAssertEqual(try resumed.map { try parameters($0)["stage"] as? String }, ["1-7"])
        XCTAssertEqual(try parameters(XCTUnwrap(resumed.first))["times"] as? Int, 3)
    }

    func testBadOrStaleCalendarLeavesStageSelectionToMAA() async throws {
        for corrupt in [true, false] {
            let fixture = try FightFixture()
            defer { fixture.cleanup() }
            try fixture.writeStageActivities()
            let file = fixture.root.appending(path: "maa-cache/StageActivityV2.json")
            if corrupt {
                try Data("invalid".utf8).write(to: file, options: .atomic)
                try FileManager.default.setAttributes([.modificationDate: fixture.now], ofItemAtPath: file.path)
            } else {
                let old = fixture.now.addingTimeInterval(-31 * 86400)
                try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file.path)
            }
            fixture.plan.fight.stage = "ZZ-7"
            fixture.plan.fight.fallbackStage = "1-7"
            let (report, calls) = await fixture.run([.init(result: command("Fight ZZ-7 1 times"))])
            XCTAssertTrue(report.isSuccess)
            XCTAssertEqual(try calls.map { try parameters($0)["stage"] as? String }, ["ZZ-7"])
        }
    }

    func testOpenAndUnlistedActivitiesStillDispatchTheRequestedStage() async throws {
        for stage in ["YY-8", "XX-7"] {
            let fixture = try FightFixture()
            defer { fixture.cleanup() }
            try fixture.writeStageActivities()
            fixture.plan.fight.stage = stage
            fixture.plan.fight.fallbackStage = "1-7"
            let (report, calls) = await fixture.run([.init(result: command("Fight \(stage) 1 times"))])
            XCTAssertTrue(report.isSuccess)
            XCTAssertEqual(try calls.map { try parameters($0)["stage"] as? String }, [stage])
            XCTAssertNil(fixture.state.fightResults?[fixture.step.key]?.fallbackFrom)
        }
    }

    func testCompletedWeekAndUnavailableRememberedActivityUseFallbackAcrossPlans() async throws {
        let fixture = try FightFixture(priority: true)
        defer { fixture.cleanup() }
        fixture.plan.fight.stageStrategy = .rememberedRegular
        fixture.plan.fight.fallbackStage = "1-7"
        var memory = FightStageMemory()
        memory.remember("ZZ-7", clientID: fixture.client.id, accountID: fixture.account.id)
        try FightStageMemoryStore(directories: fixture.directories).save(memory)
        var weekly = WeeklyAnnihilationState()
        weekly.record(.init(status: .completed, stage: "Annihilation", times: 1, reason: .weeklyLimit, kind: .annihilation),
                      client: fixture.client, accountID: fixture.account.id,
                      weekStart: GameWeek(client: fixture.client.kind, at: fixture.now).start, at: fixture.now)
        try WeeklyAnnihilationStore(directories: fixture.directories).save(weekly)
        for _ in 0..<2 {
            let (report, calls) = await fixture.run([
                .init(result: command(exit: 1), callbacks: navigationFailure),
                .init(result: command("Fight 1-7 3 times"))
            ])
            XCTAssertTrue(report.isSuccess)
            XCTAssertEqual(calls.count, 2)
            XCTAssertEqual(try parameters(calls[0])["stage"] as? String, "ZZ-7")
            XCTAssertEqual(try parameters(calls[1])["stage"] as? String, "1-7")
            XCTAssertEqual(calls[1].stateBeforeDispatch.fightProgress?[fixture.step.key]?.fallbackStage, "1-7")
            XCTAssertEqual(fixture.state.fightResults?[fixture.step.key]?.fallbackFrom, "ZZ-7")
            XCTAssertEqual(try WeeklyAnnihilationStore(directories: fixture.directories).load(), weekly)
            XCTAssertEqual(try FightStageMemoryStore(directories: fixture.directories).load().stage(
                clientID: fixture.client.id, accountID: fixture.account.id), "ZZ-7")
            fixture.plan.id = UUID()
        }
        XCTAssertTrue(fixture.runtime.events.contains { $0.message.contains("已跳过剿灭") })
        XCTAssertTrue(fixture.runtime.events.contains { $0.message.contains("ZZ-7 无法进入，改试 1-7") })
        XCTAssertFalse(fixture.runtime.running)
    }

    func testLegacyEmptyRegularTargetNeverResumesThroughLastBattleAfterWeekCompletion() async throws {
        for unconfirmed in [false, true] {
            let fixture = try FightFixture(priority: true)
            defer { fixture.cleanup() }
            fixture.plan.fight.stageStrategy = .rememberedRegular
            var memory = FightStageMemory()
            memory.remember("1-7", clientID: fixture.client.id, accountID: fixture.account.id)
            try FightStageMemoryStore(directories: fixture.directories).save(memory)
            var weekly = WeeklyAnnihilationState()
            weekly.record(.init(status: .unnecessary, reason: .weeklyLimit), client: fixture.client,
                          accountID: fixture.account.id, weekStart: GameWeek(client: fixture.client.kind, at: fixture.now).start)
            try WeeklyAnnihilationStore(directories: fixture.directories).save(weekly)
            var progress = FightProgress(regularStage: "")
            progress.regular = .init(status: unconfirmed ? .unconfirmed : .failed, reason: .commandFailed)
            var state = fixture.emptyState
            state.fightProgress = [fixture.step.key: progress]
            state.record(progress.regular!, for: fixture.step.key)
            try ExecutionStateStore(directories: fixture.directories).save(state)
            if unconfirmed {
                let (_, automatic) = await fixture.run([])
                XCTAssertTrue(automatic.isEmpty)
            }
            let (report, calls) = await fixture.run([.init(result: command("Fight 1-7 1 times"))], retry: unconfirmed)
            XCTAssertTrue(report.isSuccess)
            XCTAssertEqual(calls.count, 1)
            XCTAssertEqual(try parameters(XCTUnwrap(calls.first))["stage"] as? String, "1-7")
        }
    }

    func testRejectedRecoveryTargetCannotDisplaceKnownStageButNavigationFailureKeepsRecovery() async throws {
        for rejected in [true, false] {
            let fixture = try FightFixture()
            defer { fixture.cleanup() }
            fixture.plan.fight.stageStrategy = .rememberedRegular
            fixture.plan.fight.fallbackStage = "1-7"
            fixture.inspection = .regular("AP-5")
            var memory = FightStageMemory()
            memory.remember("AP-5", clientID: fixture.client.id, accountID: fixture.account.id)
            memory.markRecoveryRequired(clientID: fixture.client.id, accountID: fixture.account.id,
                                        stage: "ZZ-7", temporaryStage: "AP-5")
            let store = FightStageMemoryStore(directories: fixture.directories)
            try store.save(memory)
            let (report, calls) = await fixture.run([
                .init(result: command(exit: 1), callbacks: rejected ? "[test][ERR] Cannot set stage ZZ-7" : navigationFailure),
                .init(result: command("Fight 1-7 1 times"))
            ])
            XCTAssertTrue(report.isSuccess)
            XCTAssertEqual(try calls.map { try parameters($0)["stage"] as? String }, ["ZZ-7", "1-7"])
            let saved = try store.load()
            XCTAssertEqual(saved.stage(clientID: fixture.client.id, accountID: fixture.account.id), rejected ? "AP-5" : "ZZ-7")
            XCTAssertEqual(saved.entry(clientID: fixture.client.id, accountID: fixture.account.id)?.temporaryStage, "1-7")
            XCTAssertEqual(fixture.state.fightResults?[fixture.step.key]?.fallbackFrom, "ZZ-7")
        }
    }

    func testUnsupportedPrimaryAndFallbackStopAfterTwoAttemptsWithoutLearningEither() async throws {
        let fixture = try FightFixture()
        defer { fixture.cleanup() }
        fixture.plan.fight.stageStrategy = .rememberedRegular
        fixture.plan.fight.fallbackStage = "YY-2"
        var memory = FightStageMemory()
        memory.remember("ZZ-7", clientID: fixture.client.id, accountID: fixture.account.id)
        let store = FightStageMemoryStore(directories: fixture.directories)
        try store.save(memory)
        let (report, calls) = await fixture.run([
            .init(result: command(exit: 1), callbacks: "[test][ERR] Cannot set stage ZZ-7"),
            .init(result: command(exit: 1), callbacks: "[test][ERR] Cannot set stage YY-2")
        ])
        XCTAssertEqual(report.failedSteps, 1)
        XCTAssertEqual(calls.count, 2)
        XCTAssertFalse(fixture.state.isResolved(fixture.step.key))
        XCTAssertEqual(fixture.state.fightResults?[fixture.step.key]?.fallbackFrom, "ZZ-7")
        XCTAssertEqual(fixture.state.fightResults?[fixture.step.key]?.stage, "YY-2")
        XCTAssertEqual(try store.load().stage(clientID: fixture.client.id, accountID: fixture.account.id), "ZZ-7")
        XCTAssertFalse(fixture.runtime.running)
    }

    func testUnsupportedExplicitStageFallsBackUsingIsolatedCoreEvidence() async throws {
        let fixture = try FightFixture()
        defer { fixture.cleanup() }
        fixture.plan.fight.stage = "ZZ-7"
        fixture.plan.fight.fallbackStage = "1-7"
        var memory = FightStageMemory()
        memory.remember("AP-5", clientID: fixture.client.id, accountID: fixture.account.id)
        memory.markRecoveryRequired(clientID: fixture.client.id, accountID: fixture.account.id, stage: "ZZ-7")
        let store = FightStageMemoryStore(directories: fixture.directories)
        try store.save(memory)
        let (report, calls) = await fixture.run([
            .init(result: command(exit: 1), callbacks: "[test][ERR] Cannot set stage ZZ-7"),
            .init(result: command("Fight 1-7 2 times"))
        ])
        XCTAssertTrue(report.isSuccess)
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(fixture.state.fightResults?[fixture.step.key]?.fallbackFrom, "ZZ-7")
        XCTAssertEqual(try store.load().stage(clientID: fixture.client.id, accountID: fixture.account.id), "ZZ-7")
    }

    func testCompletedRoutineReportsWeeklyWorkStillPendingAfterInsufficientSanity() async throws {
        let fixture = try FightFixture(priority: true, award: true)
        defer { fixture.cleanup() }
        let (report, _) = await fixture.run([
            .init(result: command(), callbacks: noSanity),
            .init(result: command("Fight 1-7 1 times")),
            .init(result: command())
        ])
        XCTAssertTrue(report.isSuccess)
        let completion = try XCTUnwrap(fixture.runtime.events.last)
        XCTAssertTrue(completion.message.contains("本周剿灭还没完成"))
        XCTAssertEqual(completion.log.runSummary?.pendingWeeklyAnnihilation, 1)
        XCTAssertFalse(completion.log.runSummary?.isPartial ?? true)
        XCTAssertFalse(completion.message.contains("已全部完成"))
        let (_, calls) = await fixture.run([.init(result: command(), callbacks: noSanity)])
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(try parameters(XCTUnwrap(calls.first))["stage"] as? String, "Annihilation")
        XCTAssertTrue(fixture.runtime.events.last?.message.contains("本周剿灭还没完成") == true)
    }

    func testClosedEntranceContinuesRegularAndOtherTasksWithoutCompletingTheWeek() async throws {
        for kind in ClientKind.allCases {
            let fixture = try FightFixture(priority: true, award: true)
            defer { fixture.cleanup() }
            fixture.client.kind = kind
            let (report, calls) = await fixture.run([
                .init(result: command(), callbacks: closedAnnihilationEntrance),
                .init(result: command("Fight 1-7 1 times")), .init(result: command())
            ])
            XCTAssertTrue(report.isSuccess)
            XCTAssertEqual(calls.count, 3)
            XCTAssertFalse(fixture.runtime.running)
            XCTAssertTrue(fixture.runtime.events.contains { $0.log.level == .warning && $0.log.message.contains("剿灭本次跳过") })
            let weekly = try WeeklyAnnihilationStore(directories: fixture.directories).load()
            XCTAssertEqual(weekly.status(for: fixture.plan.fight.weeklyAnnihilation, client: fixture.client,
                                         accountID: fixture.account.id, at: fixture.now), .pending)
            XCTAssertTrue(weekly.canConfirmComplete(client: fixture.client, accountID: fixture.account.id, at: fixture.now))
            let (_, retry) = await fixture.run([.init(result: command(), callbacks: closedAnnihilationEntrance)])
            XCTAssertEqual(retry.count, 1)
            XCTAssertEqual(try parameters(XCTUnwrap(retry.first))["stage"] as? String, "Annihilation")
        }
    }
    func testWeeklyWriteFailurePreventsDispatchAndClosesTheClient() async throws {
        let fixture = try FightFixture(priority: true)
        defer { fixture.cleanup() }
        let (report, calls) = await fixture.run([], blockWeeklySave: true)
        XCTAssertNotNil(report.fatalError)
        XCTAssertTrue(calls.isEmpty)
        XCTAssertFalse(fixture.runtime.running)
        XCTAssertTrue(fixture.state.needsFightConfirmation(fixture.step.key))
    }
    func testNoSanityCanBeRetriedWithoutRepeatingDailyRegularOrAward() async throws {
        let fixture = try FightFixture(priority: true, award: true)
        defer { fixture.cleanup() }
        let (first, initial) = await fixture.run([.init(result: command(), callbacks: noSanity),
                                                .init(result: command("Fight 1-7 1 times")), .init(result: command())])
        XCTAssertTrue(first.isSuccess)
        XCTAssertEqual(initial.count, 3)
        let award = WorkflowStep(planID: fixture.plan.id, clientID: fixture.client.id, accountID: fixture.account.id, task: .award)
        XCTAssertTrue(fixture.state.isResolved(award.key))
        let weekly = callback("SubTaskExtraInfo", #"{"taskchain":"Fight","what":"StageDrops","details":{"annihilation_weekly_process":[1800,1800]}}"#)
        let (second, resumed) = await fixture.run([.init(result: command(), callbacks: weekly)])
        XCTAssertTrue(second.isSuccess)
        XCTAssertEqual(resumed.count, 1)
        XCTAssertEqual(try parameters(XCTUnwrap(resumed.first))["stage"] as? String, "Annihilation")
        XCTAssertTrue(fixture.state.isResolved(award.key))
        XCTAssertEqual(fixture.state.fightProgress?[fixture.step.key]?.regular?.times, 1)
        let (_, third) = await fixture.run([])
        XCTAssertTrue(third.isEmpty)
    }

    func testLightAndFullPlansShareWeeklyGoalAcrossEveryServer() async throws {
        for kind in ClientKind.allCases {
            let fixture = try FightFixture(priority: true)
            defer { fixture.cleanup() }
            fixture.client.kind = kind
            let light = fixture.plan
            let partial = try settlementCallbacks(stage: "Map", kind: .annihilation, weeklyProgress: [400, 1800]) + "\n" + noSanity
            let (morning, _) = await fixture.run([.init(result: command(), callbacks: partial), .init(result: command("Fight 1-7 1 times"))])
            XCTAssertTrue(morning.isSuccess, "\(kind)")
            let store = WeeklyAnnihilationStore(directories: fixture.directories)
            XCTAssertEqual(try store.load().status(for: light.fight.weeklyAnnihilation, client: fixture.client,
                                                  accountID: fixture.account.id, at: fixture.now), .pending)
            fixture.plan.id = UUID()
            fixture.plan.name = "完整日常"
            fixture.plan.fight.stage = "CE-6"
            let full = try settlementCallbacks(stage: "Map", kind: .annihilation, weeklyProgress: [1800, 1800])
            let (evening, calls) = await fixture.run([.init(result: command(), callbacks: full), .init(result: command("Fight CE-6 1 times"))])
            XCTAssertTrue(evening.isSuccess, "\(kind)")
            XCTAssertEqual(calls.count, 2)
            let dispatched = try XCTUnwrap(calls.first).weeklyBeforeDispatch.entry(clientID: fixture.client.id, accountID: fixture.account.id)
            XCTAssertEqual(dispatched?.result.status, .unconfirmed)
            XCTAssertEqual(try store.load().status(for: light.fight.weeklyAnnihilation, client: fixture.client,
                                                  accountID: fixture.account.id, at: fixture.now), .completed)
            fixture.plan = light
            let (_, morningAgain) = await fixture.run([])
            XCTAssertTrue(morningAgain.isEmpty)
            let (tomorrow, next) = await fixture.run([.init(result: command("Fight 1-7 1 times"))], request: .newRound)
            XCTAssertTrue(tomorrow.isSuccess)
            XCTAssertEqual(next.count, 1)
            XCTAssertEqual(try parameters(XCTUnwrap(next.first))["stage"] as? String, "1-7")
        }
    }

    func testUnconfirmedWeeklyAttemptAllowsRegularFightsWithoutRepeatingEitherPhaseOnResume() async throws {
        let fixture = try FightFixture(priority: true)
        defer { fixture.cleanup() }
        _ = await fixture.run([.init(result: command(timeout: true))])
        let weeklyStore = WeeklyAnnihilationStore(directories: fixture.directories)
        let original = try weeklyStore.load()
        for newPlan in [false, true] {
            if newPlan { fixture.plan.id = UUID() }
            let (regular, calls) = await fixture.run([.init(result: command("Fight 1-7 1 times"))])
            XCTAssertEqual(calls.count, 1)
            XCTAssertEqual(try parameters(XCTUnwrap(calls.first))["stage"] as? String, "1-7")
            XCTAssertEqual(regular.unconfirmedSteps, 1)
            XCTAssertEqual(fixture.state.fightProgress?[fixture.step.key]?.regular?.status, .completed)
            XCTAssertTrue(fixture.state.needsFightConfirmation(fixture.step.key))
            XCTAssertEqual(try weeklyStore.load(), original)
            let before = fixture.runtime.launches
            let (_, held) = await fixture.run([])
            XCTAssertTrue(held.isEmpty)
            XCTAssertEqual(fixture.runtime.launches, before)
        }

        let (retried, repeated) = await fixture.run([.init(result: command(), callbacks: noSanity)], retry: true)
        XCTAssertTrue(retried.isSuccess)
        XCTAssertEqual(repeated.count, 1)
        XCTAssertEqual(try parameters(XCTUnwrap(repeated.first))["stage"] as? String, "Annihilation")
    }

    func testConfirmingWeeklyLimitFromAnotherPlanIsSharedWithOriginalPlan() async throws {
        let fixture = try FightFixture(priority: true)
        defer { fixture.cleanup() }
        let firstPlan = fixture.plan
        _ = await fixture.run([.init(result: command(), callbacks: noAnnihilation)])
        fixture.plan.id = UUID()
        try WeeklyAnnihilationStore(directories: fixture.directories).confirmComplete(client: fixture.client, accountID: fixture.account.id, at: fixture.now)
        let (confirmed, calls) = await fixture.run([.init(result: command("Fight 1-7 1 times"))])
        XCTAssertTrue(confirmed.isSuccess)
        XCTAssertEqual(calls.count, 1)
        fixture.plan = firstPlan
        let (original, remaining) = await fixture.run([.init(result: command("Fight 1-7 1 times"))])
        XCTAssertTrue(original.isSuccess)
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(try parameters(XCTUnwrap(remaining.first))["stage"] as? String, "1-7")
    }

    func testUncertainWeeklyAttemptAlsoProtectsFixedAndCurrentGameTargets() async throws {
        let fixture = try FightFixture(priority: true)
        defer { fixture.cleanup() }
        _ = await fixture.run([.init(result: command(timeout: true))])
        let store = WeeklyAnnihilationStore(directories: fixture.directories)
        let weekly = try store.load()
        fixture.plan.id = UUID()
        fixture.plan.fight.weeklyAnnihilation.enabled = false
        fixture.plan.fight.stage = "Annihilation"
        let (held, calls) = await fixture.run([], request: .newRound)
        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(held.unconfirmedSteps, 1)
        XCTAssertEqual(try store.load(), weekly)

        fixture.plan.fight.stageStrategy = .gameCurrentOrLast
        fixture.plan.fight.stage = ""
        fixture.inspection = .annihilation
        let (_, unknown) = await fixture.run([], request: .newRound)
        XCTAssertTrue(unknown.isEmpty)
        fixture.inspection = .regular("1-7")
        let (regular, verified) = await fixture.run([.init(result: command("Fight 1-7 1 times"))], request: .newRound)
        XCTAssertTrue(regular.isSuccess)
        XCTAssertEqual(verified.count, 1)
        XCTAssertEqual(try store.load(), weekly)
    }

    func testUnconfirmedWeeklyAndRegularAttemptsKeepIndependentBudgets() async throws {
        let fixture = try FightFixture(priority: true)
        defer { fixture.cleanup() }
        fixture.plan.fight.times = 5
        var state = fixture.emptyState
        var interrupted = FightResult(status: .unconfirmed, stage: "1-7", times: 3, reason: .interruptedBattle, kind: .regular)
        interrupted.interruptedBatchSize = 1
        state.record(interrupted, for: fixture.step.key, at: fixture.now)
        try ExecutionStateStore(directories: fixture.directories).save(state)
        var weekly = WeeklyAnnihilationState()
        weekly.record(.init(status: .unconfirmed, stage: "Annihilation", reason: .missingEvidence, kind: .annihilation),
                      client: fixture.client, accountID: fixture.account.id,
                      weekStart: GameWeek(client: fixture.client.kind, at: fixture.now).start, at: fixture.now)
        let store = WeeklyAnnihilationStore(directories: fixture.directories)
        try store.save(weekly)
        let (_, calls) = await fixture.run([.init(result: command("Fight 1-7 1 times"))])
        XCTAssertEqual(calls.count, 1)
        let settings = try parameters(XCTUnwrap(calls.first))
        XCTAssertEqual(settings["stage"] as? String, "1-7")
        XCTAssertEqual(settings["times"] as? Int, 1)
        let (_, held) = await fixture.run([])
        XCTAssertTrue(held.isEmpty)
        XCTAssertEqual(try store.load(), weekly)
    }

    func testBeforeStartDayRunsRegularAndNextWeekDoesNotReuseCompletion() async throws {
        let fixture = try FightFixture(priority: true)
        defer { fixture.cleanup() }
        fixture.plan.fight.weeklyAnnihilation.startDay = .friday
        let (before, first) = await fixture.run([.init(result: command("Fight 1-7 1 times"))])
        XCTAssertTrue(before.isSuccess)
        XCTAssertEqual(first.count, 1)
        let store = WeeklyAnnihilationStore(directories: fixture.directories)
        XCTAssertTrue(try store.load().entries.isEmpty)
        fixture.now = ISO8601DateFormatter().date(from: "2026-09-11T00:00:00Z")!
        let full = try settlementCallbacks(stage: "Map", kind: .annihilation, weeklyProgress: [1800, 1800])
        let (fridayReport, friday) = await fixture.run([.init(result: command(), callbacks: full),
                                                       .init(result: command("Fight 1-7 1 times"))])
        XCTAssertTrue(fridayReport.isSuccess)
        XCTAssertEqual(friday.count, 2)
        fixture.now = fixture.now.addingTimeInterval(7 * 86400)
        let (newWeek, next) = await fixture.run([.init(result: command(), callbacks: noSanity), .init(result: command("Fight 1-7 1 times"))])
        XCTAssertTrue(newWeek.isSuccess)
        XCTAssertEqual(next.count, 2)
        XCTAssertEqual(try store.load().status(for: fixture.plan.fight.weeklyAnnihilation, client: fixture.client,
                                              accountID: fixture.account.id, at: fixture.now), .pending)
    }

    func testDisabledPlanDoesNotTakeOverPendingWeeklyWork() async throws {
        let fixture = try FightFixture(priority: true)
        defer { fixture.cleanup() }
        _ = await fixture.run([.init(result: command(), callbacks: noSanity), .init(result: command("Fight 1-7 1 times"))])
        fixture.plan.id = UUID()
        fixture.plan.fight.weeklyAnnihilation.enabled = false
        let (_, calls) = await fixture.run([.init(result: command("Fight 1-7 1 times"))])
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(try parameters(XCTUnwrap(calls.first))["stage"] as? String, "1-7")
    }

    func testUnreadableWeeklyStateStopsBeforeLaunchingAnyClient() async throws {
        let fixture = try FightFixture(priority: true)
        defer { fixture.cleanup() }
        try fixture.directories.prepare()
        try Data("invalid".utf8).write(to: fixture.directories.weeklyAnnihilation)
        let (report, calls) = await fixture.run([])
        XCTAssertNotNil(report.fatalError)
        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(fixture.runtime.launches, 0)
    }

    func testUnavailableRegularStageCanChangeWithoutRepeatingAnnihilation() async throws {
        let fixture = try FightFixture(priority: true)
        defer { fixture.cleanup() }
        fixture.plan.fight.stage = "AP-5"
        _ = await fixture.run([.init(result: command("Fight Annihilation 1 times")),
                               .init(result: command(exit: 1), callbacks: navigationFailure)])
        XCTAssertTrue(fixture.state.fightProgress?[fixture.step.key]?.canReselectRegularStage == true)
        fixture.plan.fight.stage = "CE-6"
        let (report, calls) = await fixture.run([.init(result: command("Fight CE-6 1 times"))])
        XCTAssertTrue(report.isSuccess)
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(try parameters(calls[0])["stage"] as? String, "CE-6")
        XCTAssertEqual(fixture.state.fightProgress?[fixture.step.key]?.annihilation?.times, 1)
    }

    func testUnconfirmedFallbackKeepsItsDispatchedTargetDespiteConfigurationChanges() async throws {
        let fixture = try FightFixture(priority: true)
        defer { fixture.cleanup() }
        fixture.plan.fight.stage = "AP-5"
        fixture.plan.fight.fallbackStage = "1-7"
        _ = await fixture.run([.init(result: command("Fight Annihilation 1 times")),
                               .init(result: command(exit: 1), callbacks: navigationFailure),
                               .init(result: command(timeout: true), callbacks: battleStart)])
        XCTAssertEqual(fixture.state.fightProgress?[fixture.step.key]?.pendingStage, "1-7")
        XCTAssertFalse(fixture.state.fightProgress?[fixture.step.key]?.canReselectRegularStage == true)
        fixture.plan.fight.stage = "CE-6"
        fixture.plan.fight.fallbackStage = ""
        let (report, calls) = await fixture.run([.init(result: command("Fight 1-7 1 times"))])
        XCTAssertTrue(report.isSuccess)
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(try parameters(calls[0])["stage"] as? String, "1-7")
        XCTAssertEqual(fixture.state.fightResults?[fixture.step.key]?.fallbackFrom, "AP-5")
    }

    func testUnavailableFallbackCanUseNewSettingsOnContinuation() async throws {
        let fixture = try FightFixture()
        defer { fixture.cleanup() }
        fixture.plan.fight.stage = "AP-5"
        fixture.plan.fight.fallbackStage = "CE-6"
        _ = await fixture.run([.init(result: command(exit: 1), callbacks: navigationFailure),
                               .init(result: command(exit: 1), callbacks: navigationFailure)])
        XCTAssertTrue(fixture.state.fightProgress?[fixture.step.key]?.canReselectRegularStage == true)
        fixture.plan.fight.fallbackStage = "1-7"
        let (report, calls) = await fixture.run([.init(result: command(exit: 1), callbacks: navigationFailure),
                                               .init(result: command("Fight 1-7 1 times"))])
        XCTAssertTrue(report.isSuccess)
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(try parameters(calls[1])["stage"] as? String, "1-7")
    }

    func testFallbackUsesTheSameWorkflowForEveryClientAndStageStrategy() async throws {
        for kind in ClientKind.allCases {
            for strategy in FightStageStrategy.allCases {
                let fixture = try FightFixture()
                defer { fixture.cleanup() }
                fixture.client.kind = kind
                fixture.client.accounts[0].accountSelector = kind.supportsAccountSwitching ? "fixture-selector" : ""
                fixture.plan.fight.stageStrategy = strategy
                fixture.plan.fight.stage = "AP-5"
                fixture.plan.fight.fallbackStage = "1-7"
                fixture.plan.fight.times = 2
                let store = FightStageMemoryStore(directories: fixture.directories)
                var memory = FightStageMemory()
                memory.remember("AP-5", clientID: fixture.client.id, accountID: fixture.account.id)
                if strategy == .rememberedRegular { memory.markRecoveryRequired(clientID: fixture.client.id, accountID: fixture.account.id) }
                try store.save(memory)
                let failure = strategy == .gameCurrentOrLast ? lastStageFailure : navigationFailure
                let (report, calls) = await fixture.run([.init(result: command(exit: 1), callbacks: failure),
                                                       .init(result: command("Fight 1-7 2 times"))])
                XCTAssertTrue(report.isSuccess, "\(kind) / \(strategy)")
                XCTAssertEqual(calls.count, 2)
                XCTAssertEqual(try parameters(calls[1])["stage"] as? String, "1-7")
                XCTAssertEqual(try parameters(calls[1])["times"] as? Int, 2)
                XCTAssertNil(try parameters(calls[1])["fallbackStage"])
                let result = try XCTUnwrap(fixture.state.fightResults?[fixture.step.key])
                XCTAssertEqual(result.fallbackFrom, strategy == .gameCurrentOrLast ? "" : "AP-5")
                XCTAssertEqual(result.stage, "1-7")
                XCTAssertTrue(result.description.contains("临时换关"))
                XCTAssertEqual(try store.load().stage(clientID: fixture.client.id, accountID: fixture.account.id), "AP-5")
                XCTAssertEqual(calls[1].stateBeforeDispatch.fightProgress?[fixture.step.key]?.fallbackStage, "1-7")
                XCTAssertTrue(calls[1].stateBeforeDispatch.needsFightConfirmation(fixture.step.key))
                XCTAssertFalse(fixture.runtime.running)
            }
        }
    }

    func testTemporaryFallbackPreservesRecoveryUntilThePrimaryStageSucceeds() async throws {
        let fixture = try FightFixture(priority: true)
        defer { fixture.cleanup() }
        fixture.plan.fight.stageStrategy = .rememberedRegular
        fixture.plan.fight.fallbackStage = "1-7"
        let store = FightStageMemoryStore(directories: fixture.directories)
        var memory = FightStageMemory()
        memory.remember("AP-5", clientID: fixture.client.id, accountID: fixture.account.id)
        try store.save(memory)
        let weekly = callback("SubTaskExtraInfo", #"{"taskchain":"Fight","what":"StageDrops","details":{"annihilation_weekly_process":[1800,1800]}}"#)
        let (report, calls) = await fixture.run([.init(result: command(), callbacks: weekly),
                                               .init(result: command(exit: 1), callbacks: navigationFailure),
                                               .init(result: command("Fight 1-7 2 times"))])
        XCTAssertTrue(report.isSuccess)
        XCTAssertEqual(calls.count, 3)
        XCTAssertEqual(fixture.state.fightProgress?[fixture.step.key]?.regularStage, "AP-5")
        XCTAssertTrue(try store.load().requiresRecovery(clientID: fixture.client.id, accountID: fixture.account.id))
        fixture.plan.fight.weeklyAnnihilation.enabled = false
        try ExecutionStateStore(directories: fixture.directories).save(.init(dateKey: ExecutionStateStore.todayKey))
        let (restored, next) = await fixture.run([.init(result: command("Fight AP-5 1 times"))])
        XCTAssertTrue(restored.isSuccess)
        XCTAssertEqual(try parameters(next[0])["stage"] as? String, "AP-5")
        XCTAssertFalse(try store.load().requiresRecovery(clientID: fixture.client.id, accountID: fixture.account.id))
    }

    func testFallbackIsNeverRepeatedWithinOneRunAndNoSanityDoesNotSwitchStages() async throws {
        for reply in [FightTestCommands.Reply(result: command(exit: 1), callbacks: navigationFailure),
                      .init(result: command(), callbacks: noSanity), .init(result: command(timeout: true))] {
            let fixture = try FightFixture()
            defer { fixture.cleanup() }
            fixture.plan.fight.stage = "AP-5"
            fixture.plan.fight.fallbackStage = "1-7"
            let (_, calls) = await fixture.run([reply, reply, reply])
            XCTAssertEqual(calls.count, reply.callbacks == navigationFailure ? 2 : 1)
            XCTAssertFalse(fixture.runtime.running)
        }
    }

    func testInvalidFallbackIsRejectedBeforeLaunchingAndDormantValuesArePreserved() async throws {
        let fixture = try FightFixture()
        defer { fixture.cleanup() }
        for stage in ["Annihilation", "../1-7", "カズデル", "_INVALID_"] {
            fixture.plan.fight.fallbackStage = stage
            let (report, calls) = await fixture.run([])
            XCTAssertNotNil(report.fatalError)
            XCTAssertTrue(calls.isEmpty)
            XCTAssertEqual(fixture.runtime.launches, 0)
        }
        fixture.plan.fight.usesCustomSettings = false
        XCTAssertTrue(ConfigurationValidator.structuralProblems(in: fixture.configuration).isEmpty)
        let value = try JSONDecoder().decode(FightConfiguration.self, from: JSONEncoder().encode(fixture.plan.fight))
        XCTAssertEqual(value.fallbackStage, "_INVALID_")
    }

    func testOnlyFollowingGameMayAcceptAnnihilationAsItsRegularPhase() async throws {
        let names: [ClientKind: String] = [.official: "切尔诺伯格", .bilibili: "切尔诺伯格", .txwy: "切爾諾伯格",
                                          .yoStarEN: "Chernobog", .yoStarJP: "カズデル", .yoStarKR: "체르노보그"]
        for kind in ClientKind.allCases {
            for strategy in [FightStageStrategy.gameCurrentOrLast, .rememberedRegular] {
                let fixture = try FightFixture()
                defer { fixture.cleanup() }
                fixture.client.kind = kind
                fixture.client.accounts[0].accountSelector = kind.supportsAccountSwitching ? "fixture-selector" : ""
                fixture.plan.fight.stageStrategy = strategy
                fixture.plan.fight.stage = ""
                let store = FightStageMemoryStore(directories: fixture.directories)
                var memory = FightStageMemory()
                memory.remember("1-7", clientID: fixture.client.id, accountID: fixture.account.id)
                try store.save(memory)
                let callbacks = try settlementCallbacks(stage: names[kind], kind: .annihilation)
                let (report, calls) = await fixture.run([.init(result: command(), callbacks: callbacks)])
                XCTAssertEqual(report.isSuccess, strategy == .gameCurrentOrLast, kind.rawValue)
                XCTAssertEqual(calls.count, 1)
                XCTAssertEqual(fixture.state.fightResults?[fixture.step.key]?.kind, .annihilation)
                memory = try store.load()
                XCTAssertEqual(memory.stage(clientID: fixture.client.id, accountID: fixture.account.id), "1-7")
                XCTAssertEqual(memory.requiresRecovery(clientID: fixture.client.id, accountID: fixture.account.id), strategy == .gameCurrentOrLast)
                if strategy == .rememberedRegular {
                    XCTAssertEqual(fixture.state.fightResults?[fixture.step.key]?.reason, .unexpectedStage)
                    XCTAssertTrue(fixture.state.needsFightConfirmation(fixture.step.key))
                    let (_, automatic) = await fixture.run([])
                    XCTAssertTrue(automatic.isEmpty)
                    let (restored, next) = await fixture.run([.init(result: command("Fight 1-7 1 times"))], retry: true)
                    XCTAssertTrue(restored.isSuccess)
                    XCTAssertEqual(try parameters(XCTUnwrap(next.first))["stage"] as? String, "1-7")
                    XCTAssertFalse(try store.load().requiresRecovery(clientID: fixture.client.id, accountID: fixture.account.id))
                }
            }
        }
    }

    func testInvalidFrozenStageUsesCorrectedTargetWithoutRepeatingAnnihilation() async throws {
        let fixture = try FightFixture(priority: true)
        defer { fixture.cleanup() }
        var state = fixture.emptyState
        var progress = FightProgress(regularStage: "カズデル")
        progress.annihilation = FightResult(status: .completed, times: 1, kind: .annihilation)
        progress.regular = FightResult(status: .failed)
        state.fightProgress = [fixture.step.key: progress]
        state.record(.init(status: .failed), for: fixture.step.key)
        try ExecutionStateStore(directories: fixture.directories).save(state)
        let (report, calls) = await fixture.run([.init(result: command("Fight 1-7 1 times"))])
        XCTAssertTrue(report.isSuccess)
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(try parameters(XCTUnwrap(calls.first))["stage"] as? String, "1-7")
        XCTAssertEqual(fixture.state.fightProgress?[fixture.step.key]?.regularStage, "1-7")
    }

    func testPriorityRejectsMapNamesAsFixedRegularTargetsBeforeLaunching() async throws {
        let fixture = try FightFixture(priority: true)
        defer { fixture.cleanup() }
        for stage in FightStageMemoryTests.mapNames + ["_INVALID_"] {
            fixture.plan.fight.stage = stage
            let (report, calls) = await fixture.run([])
            XCTAssertNotNil(report.fatalError)
            XCTAssertTrue(calls.isEmpty)
            XCTAssertEqual(fixture.runtime.launches, 0)
        }
    }

    func testReviewedRetryRejectsAnIdenticalResultFromAnotherRoundBeforeOpeningANewRound() async throws {
        let fixture = try FightFixture()
        defer { fixture.cleanup() }
        let store = ExecutionStateStore(directories: fixture.directories)
        var state = fixture.emptyState
        state.record(.init(status: .unconfirmed, stage: "1-7", kind: .regular), for: fixture.step.key, at: fixture.now)
        let reviewed = try XCTUnwrap(PlanContinuation(configuration: fixture.configuration, planID: fixture.plan.id,
            state: state, history: [], now: fixture.now).fightRecoveryItems.first)
        let replacement = state.startRound(for: fixture.plan.id, at: fixture.now)
        state.record(reviewed.result, for: fixture.step.key, at: fixture.now)
        try store.save(state)

        let (report, calls) = await fixture.run([], reviewedFight: reviewed, request: .newRound)
        XCTAssertNotNil(report.fatalError)
        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(fixture.runtime.launches, 0)
        XCTAssertEqual(fixture.state.currentRound(for: fixture.plan.id), replacement)
        XCTAssertTrue(fixture.state.needsFightConfirmation(fixture.step.key))
    }

    func testCurrentRetryAuthorizationCannotBeUsedToStartAnotherRound() async throws {
        let fixture = try FightFixture()
        defer { fixture.cleanup() }
        _ = await fixture.run([.init(result: command(timeout: true))])
        let round = try XCTUnwrap(fixture.state.currentRound(for: fixture.plan.id))
        let review = try XCTUnwrap(PlanContinuation(configuration: fixture.configuration, planID: fixture.plan.id,
            state: fixture.state, history: [], now: fixture.now).fightRecoveryItems.first)
        for request in [WorkflowRunRequest.newRound, .restart(roundID: round.id)] {
            let attempt = await fixture.run([], retry: true, request: request)
            let reviewed = await fixture.run([], reviewedFight: review, request: request)
            let approved = await fixture.run([], request: request, includingUncertain: [review])
            for (report, calls) in [attempt, reviewed, approved] {
                XCTAssertNotNil(report.fatalError)
                XCTAssertTrue(calls.isEmpty)
            }
        }
        XCTAssertEqual(fixture.state.currentRound(for: fixture.plan.id), round)
        XCTAssertEqual(fixture.runtime.launches, 1)
    }

    func testMissingTargetClearsWhenChangedPolicyCanDispatchWithoutAnExplicitStage() async throws {
        for usesCustomSettings in [true, false] {
            let fixture = try FightFixture()
            defer { fixture.cleanup() }
            fixture.plan.fight.stageStrategy = .rememberedRegular
            _ = await fixture.run([])
            XCTAssertEqual(fixture.state.fightResults?[fixture.step.key]?.reason, .missingRegularTarget)
            fixture.plan.fight.stageStrategy = .gameCurrentOrLast
            fixture.plan.fight.usesCustomSettings = usesCustomSettings
            let current = PlanContinuation(configuration: fixture.configuration, planID: fixture.plan.id,
                                           state: fixture.state, history: [], now: fixture.now)
            XCTAssertTrue(current.fightRecoveryItems.isEmpty)
            XCTAssertNil(current.pendingItems.first?.reason)
            let (report, calls) = await fixture.run([.init(result: command("Fight 1-7 1 times"))])
            XCTAssertTrue(report.isSuccess)
            XCTAssertEqual(calls.count, 1)
            XCTAssertEqual(try parameters(XCTUnwrap(calls.first))["stage"] as? String, usesCustomSettings ? "" : nil)
        }
    }

    func testUnfinishedRegularPhaseCanUseRememberedTargetAfterWeeklyPolicyWasDisabled() async throws {
        let fixture = try FightFixture()
        defer { fixture.cleanup() }
        fixture.plan.fight.stageStrategy = .gameCurrentOrLast
        fixture.inspection = .annihilation
        let missing = FightResult(status: .failed, reason: .missingRegularTarget, kind: .regular)
        var progress = FightProgress(regularStage: "")
        progress.annihilation = .init(status: .completed, stage: "Annihilation", times: 1, kind: .annihilation)
        progress.regular = missing
        var state = fixture.emptyState
        state.fightProgress = [fixture.step.key: progress]
        state.record(missing, for: fixture.step.key, at: fixture.now)
        try ExecutionStateStore(directories: fixture.directories).save(state)
        var memory = FightStageMemory()
        func continuation() -> PlanContinuation {
            PlanContinuation(configuration: fixture.configuration, planID: fixture.plan.id, state: fixture.state,
                             history: [], stageMemory: memory, now: fixture.now)
        }
        let item = try XCTUnwrap(continuation().fightRecoveryItems.first)
        memory.remember("CE-6", clientID: fixture.client.id, accountID: fixture.account.id)
        try FightStageMemoryStore(directories: fixture.directories).save(memory)
        XCTAssertTrue(continuation().fightRecoveryItems.isEmpty)
        let (stale, attempts) = await fixture.run([], reviewedFight: item)
        XCTAssertNotNil(stale.fatalError)
        XCTAssertTrue(attempts.isEmpty)
        XCTAssertEqual(fixture.runtime.launches, 0)

        let (resumed, calls) = await fixture.run([.init(result: command("Fight CE-6 1 times"))])
        XCTAssertTrue(resumed.isSuccess)
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(try parameters(XCTUnwrap(calls.first))["stage"] as? String, "CE-6")
        XCTAssertEqual(fixture.state.fightProgress?[fixture.step.key]?.annihilation, progress.annihilation)
    }

    func testUnboundedEvidenceWithFixedTargetAllowsOtherTasksAndExplicitSingleRetry() async throws {
        let fixture = try FightFixture(award: true)
        fixture.plan.fight.times = 3
        defer { fixture.cleanup() }
        let (report, calls) = await fixture.run([.init(result: command())])
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(report.unconfirmedSteps, 1)
        XCTAssertEqual(report.unexecutedSteps, 1)
        XCTAssertFalse(report.isSuccess)
        XCTAssertFalse(fixture.state.completedSteps.contains(fixture.step.key))
        XCTAssertFalse(fixture.runtime.running)
        let (continued, remaining) = await fixture.run([.init(result: command())])
        XCTAssertEqual(remaining.count, 1)
        XCTAssertTrue(remaining.first?.name.hasSuffix("award") == true)
        XCTAssertEqual(continued.unconfirmedSteps, 1)
        let reviewed = try XCTUnwrap(PlanContinuation(configuration: fixture.configuration, planID: fixture.plan.id,
            state: fixture.state, history: [], now: fixture.now).fightRecoveryItems.first)
        let (retried, selected) = await fixture.run([.init(result: command("Fight 1-7 2 times"))], reviewedFight: reviewed)
        XCTAssertTrue(retried.isSuccess)
        XCTAssertEqual(selected.count, 1)
        XCTAssertTrue(fixture.state.completedSteps.contains(fixture.step.key))
        XCTAssertEqual(fixture.state.completedSteps.count, 2)
    }

    func testNoOpPersistsSeparatelyAndDoesNotRunAgain() async throws {
        let fixture = try FightFixture()
        defer { fixture.cleanup() }
        let (report, calls) = await fixture.run([.init(result: command(), callbacks: noSanity)])
        XCTAssertEqual(calls.count, 1)
        XCTAssertTrue(report.isSuccess)
        XCTAssertEqual(report.unnecessarySteps, 1)
        XCTAssertEqual(report.runSummary?.completedSteps, 0)
        XCTAssertTrue(fixture.state.completedSteps.isEmpty)
        let (_, second) = await fixture.run([])
        XCTAssertTrue(second.isEmpty)
        XCTAssertEqual(fixture.runtime.launches, 1)
        let (stale, repeated) = await fixture.run([], retry: true)
        XCTAssertNotNil(stale.fatalError)
        XCTAssertTrue(repeated.isEmpty)
        XCTAssertEqual(fixture.runtime.launches, 1)
    }

    func testFightSummaryKeepsPhaseCountsReasonsAndDrops() async throws {
        for regularRuns in [false, true] {
            let fixture = try FightFixture(priority: true)
            defer { fixture.cleanup() }
            let annihilation = FightTestCommands.Reply(
                result: command("Fight TestMap 2 times, drops:\ntotal drops: 合成玉 × 740"),
                callbacks: try settlementCallbacks(stage: "TestMap", kind: .annihilation, times: 2, weeklyProgress: [1800, 1800]))
            let regular = regularRuns
                ? FightTestCommands.Reply(result: command("Fight 1-7 3 times, drops:\ntotal drops: 源岩 × 6"))
                : FightTestCommands.Reply(result: command(), callbacks: noSanity)
            let (report, _) = await fixture.run([annihilation, regular])
            XCTAssertTrue(report.isSuccess)
            let event = try XCTUnwrap(fixture.runtime.events.last { $0.message.contains("：理智作战") && $0.log.fightResult != nil })
            XCTAssertTrue(event.message.contains("剿灭已完成（TestMap × 2） · 本周剿灭奖励已满"))
            XCTAssertTrue(event.message.contains(regularRuns ? "常规已完成（1-7 × 3）" : "常规无需作战 · 理智不足"))
            XCTAssertTrue(event.log.details?.contains("剿灭：合成玉 × 740") == true)
            if regularRuns { XCTAssertTrue(event.log.details?.contains("常规：源岩 × 6") == true) }
            XCTAssertEqual(event.log.fightResult?.times, regularRuns ? 5 : 2)
            XCTAssertEqual(event.log.executedFightPhases?.map(\.times), regularRuns ? [2, 3] : [2, 0])
            XCTAssertEqual(report.accounts.first?.battles.map(\.count), regularRuns ? [2, 3] : [2, 0])
            XCTAssertEqual(report.accounts.first?.battles.first?.stage, "剿灭")
            XCTAssertTrue(report.accounts.first?.drops.isEmpty == true, "Never forward raw CLI drop text")
            XCTAssertEqual(event.log.executedFightPhases?.first?.totalDrops, "合成玉 × 740")
            XCTAssertEqual(report.pendingWeeklyAnnihilation, 0)
        }
    }

    func testUnconfirmedRegularSummaryRetainsCompletedPhaseWithoutResolvingCheckpoint() async throws {
        let fixture = try FightFixture(priority: true, award: true)
        defer { fixture.cleanup() }
        let (report, _) = await fixture.run([
            .init(result: command("Fight Annihilation 1 times, drops:\ntotal drops: 合成玉 × 370"),
                  callbacks: try settlementCallbacks(stage: "Annihilation", kind: .annihilation, weeklyProgress: [1800, 1800])),
            .init(result: command(timeout: true))
        ])
        XCTAssertEqual(report.unconfirmedSteps, 1)
        XCTAssertTrue(fixture.state.needsFightConfirmation(fixture.step.key))
        XCTAssertFalse(fixture.state.completedSteps.contains(fixture.step.key))
        let event = try XCTUnwrap(fixture.runtime.events.last { $0.message.contains("：理智作战") && $0.log.fightResult != nil })
        XCTAssertTrue(event.message.contains("剿灭已完成"))
        XCTAssertTrue(event.message.contains("常规结果未确认"))
        XCTAssertTrue(event.log.details?.contains("剿灭：合成玉 × 370") == true)
        XCTAssertEqual(event.log.fightResult?.status, .unconfirmed)

        XCTAssertEqual(event.log.executedFightPhases?.map(\.status), [.completed, .unconfirmed])
        let (_, calls) = await fixture.run([.init(result: command("Fight 1-7 1 times")), .init(result: command())], request: .newRound)
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(try parameters(XCTUnwrap(calls.first))["stage"] as? String, "1-7")
        let fresh = try XCTUnwrap(fixture.runtime.events.last { $0.log.task == .fight && $0.log.fightResult != nil })
        XCTAssertNotEqual(fresh.log.carriedForwardFight, true)
        XCTAssertEqual(fresh.log.executedFightPhases?.map(\.stage), ["1-7"])
        XCTAssertFalse(fresh.log.details?.contains("合成玉") == true)
        XCTAssertEqual(fixture.state.fightResults?[fixture.step.key]?.status, .completed)
    }

    func testPriorityFreezesRegularStageAndKeepsResourceLimitsInRegularPhase() async throws {
        let fixture = try FightFixture(priority: true)
        defer { fixture.cleanup() }
        fixture.plan.fight.stageStrategy = .gameCurrentOrLast
        fixture.plan.fight.medicine = 2
        fixture.plan.fight.stone = 1
        fixture.plan.fight.times = 4
        fixture.plan.fight.medicineExpireDays = 3
        var memory = FightStageMemory()
        memory.remember("1-7", clientID: fixture.client.id, accountID: fixture.account.id)
        try FightStageMemoryStore(directories: fixture.directories).save(memory)
        let (report, calls) = await fixture.run([.init(result: command("Fight Annihilation 1 times")), .init(result: command("Fight 1-7 4 times"))])
        XCTAssertTrue(report.isSuccess)
        XCTAssertEqual(calls.count, 2)
        let first = try parameters(calls[0])
        let second = try parameters(calls[1])
        XCTAssertEqual(first["stage"] as? String, "Annihilation")
        for field in ["medicine", "stone", "times", "medicine_expire_days"] { XCTAssertNil(first[field]) }
        XCTAssertEqual(second["stage"] as? String, "1-7")
        XCTAssertEqual(second["medicine"] as? Int, 2)
        XCTAssertEqual(second["stone"] as? Int, 1)
        XCTAssertEqual(second["times"] as? Int, 4)
        XCTAssertEqual(second["medicine_expire_days"] as? Int, 3)
        XCTAssertNotEqual(calls[0].statePath, calls[1].statePath)
        for call in calls {
            XCTAssertTrue(call.stateBeforeDispatch.needsFightConfirmation(fixture.step.key))
            XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(call.statePath)))
        }
        XCTAssertEqual(fixture.state.fightProgress?[fixture.step.key]?.regularStage, "1-7")
        XCTAssertEqual(fixture.state.fightResults?[fixture.step.key]?.times, 5)
        XCTAssertFalse(try FightStageMemoryStore(directories: fixture.directories).load().requiresRecovery(clientID: fixture.client.id, accountID: fixture.account.id))
    }

    func testRetryOfRegularPhaseDoesNotRepeatCompletedAnnihilation() async throws {
        let fixture = try FightFixture(priority: true)
        defer { fixture.cleanup() }
        let (failed, _) = await fixture.run([.init(result: command("Fight Annihilation 1 times")), .init(result: command(exit: 1))])
        XCTAssertEqual(failed.failedSteps, 1)
        XCTAssertFalse(fixture.state.isResolved(fixture.step.key))
        fixture.plan.fight.stage = "CE-6"
        let (resumed, calls) = await fixture.run([.init(result: command("Fight 1-7 1 times"))])
        XCTAssertTrue(resumed.isSuccess)
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(try parameters(calls[0])["stage"] as? String, "1-7", "Retry uses the frozen stage")
        XCTAssertEqual(fixture.state.fightResults?[fixture.step.key]?.times, 1, "This run must not recount an earlier phase")
        XCTAssertEqual(resumed.accounts.first?.battles.map(\.stage), ["1-7"])
        let event = try XCTUnwrap(fixture.runtime.events.last { $0.message.contains("：理智作战") && $0.log.fightResult != nil })
        XCTAssertFalse(event.message.contains("剿灭"))
        XCTAssertEqual(event.log.executedFightPhases?.map(\.stage), ["1-7"])
    }

    func testMissingEntrancePausesUntilManualConfirmationThenOnlyRunsRegular() async throws {
        let fixture = try FightFixture(priority: true)
        defer { fixture.cleanup() }
        let (initial, calls) = await fixture.run([.init(result: command(), callbacks: noAnnihilation)])
        XCTAssertEqual(initial.unconfirmedSteps, 1)
        XCTAssertEqual(calls.count, 1)
        try WeeklyAnnihilationStore(directories: fixture.directories).confirmComplete(client: fixture.client, accountID: fixture.account.id, at: fixture.now)
        let (confirmed, remaining) = await fixture.run([.init(result: command("Fight 1-7 1 times"))])
        XCTAssertTrue(confirmed.isSuccess)
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(try parameters(remaining[0])["stage"] as? String, "1-7")
        XCTAssertEqual(fixture.state.fightProgress?[fixture.step.key]?.annihilation?.reason, .confirmedWeeklyLimit)
    }

    func testCancellationPreservesCompletedPhaseAndMarksDispatchedRegularUnknown() async throws {
        let fixture = try FightFixture(priority: true)
        defer { fixture.cleanup() }
        let (report, calls) = await fixture.run([.init(result: command("Fight Annihilation 1 times")), .init(result: command(cancelled: true))])
        XCTAssertTrue(report.cancelled)
        XCTAssertEqual(calls.count, 2)
        XCTAssertTrue(fixture.state.fightProgress?[fixture.step.key]?.annihilation?.isResolved == true)
        XCTAssertTrue(fixture.state.needsFightConfirmation(fixture.step.key))
        XCTAssertFalse(fixture.runtime.running)
        let status = try RemoteStatus.read(in: fixture.directories, configuration: fixture.configuration, now: fixture.now)
        let stopped = try XCTUnwrap(status.history.first)
        XCTAssertEqual(stopped.outcome, .stopped)
        XCTAssertTrue(stopped.hasReport)
        XCTAssertEqual(stopped.totalSteps, report.totalSteps)
        XCTAssertEqual(stopped.unexecutedSteps, report.unexecutedSteps)
        let (_, retry) = await fixture.run([.init(result: command("Fight 1-7 1 times"))], retry: true)
        XCTAssertEqual(retry.count, 1)
        XCTAssertEqual(try parameters(retry[0])["stage"] as? String, "1-7")
    }

    func testPriorityWithoutAnIdentifiableRegularTargetNeverDispatchesAnnihilation() async throws {
        let fixture = try FightFixture(priority: true)
        defer { fixture.cleanup() }
        fixture.plan.fight.stageStrategy = .gameCurrentOrLast
        let (missing, calls) = await fixture.run([])
        XCTAssertFalse(missing.isSuccess)
        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(fixture.runtime.launches, 1)
        XCTAssertFalse(fixture.runtime.running)
        fixture.plan.fight.stageStrategy = .fixed
        fixture.plan.fight.stage = "Annihilation"
        XCTAssertFalse(ConfigurationValidator.structuralProblems(in: fixture.configuration).isEmpty)
        let (invalid, _) = await fixture.run([])
        XCTAssertNotNil(invalid.fatalError)
        XCTAssertEqual(fixture.runtime.launches, 1)
    }

    func testManualWeeklyConfirmationRejectsOtherUnconfirmedResults() async throws {
        let fixture = try FightFixture(priority: true)
        defer { fixture.cleanup() }
        _ = await fixture.run([.init(result: command(timeout: true))])
        let launches = fixture.runtime.launches
        XCTAssertThrowsError(try WeeklyAnnihilationStore(directories: fixture.directories).confirmComplete(
            client: fixture.client, accountID: fixture.account.id, at: fixture.now))
        XCTAssertEqual(fixture.runtime.launches, launches)
    }

    func testContinuationIncludesUnattemptedTasksAndExpiresAtServerReset() throws {
        let fixture = try FightFixture(award: true)
        defer { fixture.cleanup() }
        var state = fixture.emptyState
        var continuation = PlanContinuation(configuration: fixture.configuration, planID: fixture.plan.id,
                                             state: state, history: [], now: fixture.now)
        XCTAssertTrue(continuation.hasStarted)
        XCTAssertEqual(continuation.pending, 2)
        state.record(FightResult(status: .unconfirmed), for: fixture.step.key, at: fixture.now)
        continuation = PlanContinuation(configuration: fixture.configuration, planID: fixture.plan.id,
                                        state: state, history: [], now: fixture.now)
        XCTAssertEqual(continuation.pending, 1)
        XCTAssertEqual(continuation.unconfirmed, 1)
        state.record(.init(status: .completed), for: fixture.step.key, at: fixture.now)
        let tomorrow = fixture.now.addingTimeInterval(86_400)
        continuation = PlanContinuation(configuration: fixture.configuration, planID: fixture.plan.id,
                                        state: state, history: [], now: tomorrow)
        XCTAssertEqual(continuation.pending, 0)
        XCTAssertTrue(continuation.hasExpiredScope)
        XCTAssertFalse(continuation.hasStarted)
        state = state.forGameDays(of: [fixture.client], at: tomorrow)
        state.startRound(for: fixture.plan.id, at: tomorrow)
        continuation = PlanContinuation(configuration: fixture.configuration, planID: fixture.plan.id,
                                        state: state, history: [], now: tomorrow)
        XCTAssertEqual(continuation.pending, 2)
        XCTAssertEqual(PlanContinuation(configuration: fixture.configuration, planID: UUID(), state: state, history: []).pending, 0)
    }

    func testContinuationTargetsFollowPhaseCheckpointsAndWeeklyPolicy() throws {
        let fixture = try FightFixture(priority: true)
        defer { fixture.cleanup() }
        let now = Date()
        var state = ExecutionState(dateKey: ExecutionStateStore.todayKey)
        var weekly = WeeklyAnnihilationState()
        func continuation() -> PlanContinuation {
            PlanContinuation(configuration: fixture.configuration, planID: fixture.plan.id, state: state,
                             history: [], weeklyAnnihilation: weekly, now: now)
        }
        XCTAssertEqual(continuation().pendingItems.first?.targets, [.weeklyAnnihilation, .regularFight])
        var progress = FightProgress(regularStage: "1-7")
        progress.annihilation = .init(status: .completed, times: 1, reason: .timesLimit)
        progress.regular = .init(status: .failed, reason: .stageUnavailable)
        state.fightProgress = [fixture.step.key: progress]
        state.record(progress.regular!, for: fixture.step.key)
        XCTAssertEqual(continuation().pendingItems.first?.targets, [.regularFight])
        XCTAssertEqual(continuation().pendingItems.first?.reason, .stageUnavailable)
        progress.regular = .init(status: .completed, stage: "1-7", times: 2)
        state.fightProgress = [fixture.step.key: progress]
        state.record(progress.regular!, for: fixture.step.key)
        weekly.record(.init(status: .unnecessary, reason: .insufficientSanity), client: fixture.client,
                      accountID: fixture.account.id, weekStart: GameWeek(client: fixture.client.kind, at: now).start)
        XCTAssertEqual(continuation().pendingItems.first?.targets, [.weeklyAnnihilation])
        XCTAssertEqual(continuation().pendingItems.first?.reason, .insufficientSanity)
        XCTAssertTrue(continuation().hasStarted)
        weekly.record(.init(status: .unnecessary, reason: .weeklyLimit), client: fixture.client,
                      accountID: fixture.account.id, weekStart: GameWeek(client: fixture.client.kind, at: now).start)
        XCTAssertTrue(continuation().pendingItems.isEmpty)
        weekly = .init()
        fixture.plan.fight.weeklyAnnihilation.enabled = false
        XCTAssertTrue(continuation().pendingItems.isEmpty)
    }

    func testPendingTaskUsesOnlyItsLatestSameDayFailure() throws {
        let fixture = try FightFixture(award: true)
        defer { fixture.cleanup() }
        let state = ExecutionState(dateKey: ExecutionStateStore.todayKey)
        let failure = LogEntry(level: .error, message: "领取奖励失败", planID: fixture.plan.id,
                               clientID: fixture.client.id, accountID: fixture.account.id, task: .award)
        var history = [failure]
        func pending() -> PendingWorkflowItem? {
            PlanContinuation(configuration: fixture.configuration, planID: fixture.plan.id, state: state,
                             history: history).pendingItems.last
        }
        XCTAssertEqual(pending()?.lastFailure, failure.message)
        var later = failure
        later.level = .success
        history.append(later)
        XCTAssertNil(pending()?.lastFailure)
        history = [failure]
        history[0].timestamp = .distantPast
        XCTAssertNil(pending()?.lastFailure)
        history[0] = failure
        history[0].planID = UUID()
        XCTAssertNil(pending()?.lastFailure)
    }

    func testRunSummaryPreservesWeeklyPendingWithoutChangingSuccessOrOldHistory() throws {
        let old = Data(#"{"completedSteps":1,"failedSteps":0,"unexecutedSteps":0,"totalSteps":1}"#.utf8)
        var summary = try JSONDecoder().decode(WorkflowRunSummary.self, from: old)
        XCTAssertEqual(summary.pendingWeeklyAnnihilation, 0)
        summary.pendingWeeklyAnnihilation = 2
        XCTAssertFalse(summary.isPartial)
        XCTAssertTrue(summary.successMessage(planName: "测试方案").contains("2 个账号"))
        XCTAssertEqual(try JSONDecoder().decode(WorkflowRunSummary.self, from: JSONEncoder().encode(summary)), summary)
    }

    func testOnlyUncertainFixedCountWithoutApprovalDoesNotLaunchClient() async throws {
        let fixture = try FightFixture()
        fixture.plan.fight.times = 4
        defer { fixture.cleanup() }
        _ = await fixture.run([.init(result: command())])
        let (report, calls) = await fixture.run([])
        XCTAssertEqual(report.unconfirmedSteps, 1)
        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(fixture.runtime.launches, 1)
    }

    func testSupplementUsesOnlySafeRunsThenRequiresConsentForOutstandingBatch() async throws {
        let fixture = try FightFixture(award: true)
        defer { fixture.cleanup() }
        fixture.plan.fight.times = 5
        fixture.plan.fight.series = 3
        fixture.plan.fight.medicine = 1
        fixture.plan.fight.medicineExpireDays = 2
        fixture.plan.fight.stone = 1
        let counted = callback("SubTaskExtraInfo", #"{"taskchain":"Fight","what":"FightTimes","details":{"times_finished":3,"series":1}}"#)
        let interrupted = try [chainStart, settlementCallbacks(stage: "1-7", kind: .regular, times: 3),
                               counted, battleStart].joined(separator: "\n")
        _ = await fixture.run([.init(result: command(timeout: true), callbacks: interrupted)])
        let initial = try XCTUnwrap(fixture.state.fightProgress?[fixture.step.key]?.regular?.retryBudget)
        XCTAssertEqual(initial.confirmed, 3)
        XCTAssertEqual(initial.safeRemaining, 1)
        XCTAssertEqual(initial.remaining, 2)

        // Editing the plan cannot renew the round's original allowance.
        fixture.plan.fight.times = 10
        let (partial, calls) = await fixture.run([.init(result: command("Fight 1-7 1 times")), .init(result: command())])
        XCTAssertEqual(calls.count, 2)
        let dispatch = try XCTUnwrap(calls.first)
        let reserved = try XCTUnwrap(dispatch.stateBeforeDispatch.fightProgress?[fixture.step.key]?.regular?.retryBudget)
        XCTAssertEqual(reserved.confirmed, 3)
        XCTAssertEqual(reserved.remaining, 2)
        XCTAssertEqual(reserved.safeRemaining, 0, "A crash after sending the safe run must not grant another one")
        let params = try parameters(dispatch)
        XCTAssertEqual(params["times"] as? Int, 1)
        XCTAssertEqual(params["series"] as? Int, 1)
        for key in ["medicine", "medicine_expire_days", "stone"] { XCTAssertNil(params[key]) }
        XCTAssertTrue(calls.last?.name.hasSuffix("-award") == true)
        XCTAssertEqual(partial.unconfirmedSteps, 1)
        XCTAssertFalse(fixture.state.completedSteps.contains(fixture.step.key))
        let saved = try XCTUnwrap(fixture.state.fightProgress?[fixture.step.key]?.regular?.retryBudget)
        XCTAssertEqual(saved.confirmed, 4)
        XCTAssertEqual(saved.safeRemaining, 0)
        let (_, postponed) = await fixture.run([])
        XCTAssertTrue(postponed.isEmpty)

        let current = PlanContinuation(configuration: fixture.configuration, planID: fixture.plan.id,
                                       state: fixture.state, history: [], now: fixture.now)
        let review = try XCTUnwrap(current.fightRecoveryItems.first)
        let (finished, final) = await fixture.run([.init(result: command("Fight 1-7 1 times"))], includingUncertain: [review])
        XCTAssertTrue(finished.isSuccess)
        XCTAssertEqual(final.count, 1)
        XCTAssertEqual(try parameters(XCTUnwrap(final.first))["times"] as? Int, 1)
        XCTAssertEqual(fixture.state.fightProgress?[fixture.step.key]?.regular?.retryBudget?.confirmed, 5)
        XCTAssertEqual(fixture.state.fightResults?[fixture.step.key]?.times, 1)
    }

    func testUncappedSupplementContinuesRegularFightUsingAvailableSanity() async throws {
        let fixture = try FightFixture()
        defer { fixture.cleanup() }
        fixture.plan.fight.medicine = 2
        fixture.plan.fight.medicineExpireDays = 2
        fixture.plan.fight.stone = 1
        let interrupted = try settlementCallbacks(stage: "1-7", kind: .regular, times: 6) + "\n" + battleStart
        _ = await fixture.run([.init(result: command(cancelled: true), callbacks: interrupted)])
        let (finished, calls) = await fixture.run([.init(result: command("Fight 1-7 1 times"))])
        XCTAssertTrue(finished.isSuccess)
        XCTAssertEqual(calls.count, 1)
        let params = try parameters(XCTUnwrap(calls.first))
        XCTAssertEqual(params["stage"] as? String, "1-7")
        for key in ["times", "medicine", "medicine_expire_days", "stone"] { XCTAssertNil(params[key]) }
        XCTAssertEqual(fixture.state.fightProgress?[fixture.step.key]?.regular?.retryBudget?.confirmed, 7)
    }

    func testHistoricalContinuationCannotLaunchAfterServerRefresh() async throws {
        let fixture = try FightFixture()
        defer { fixture.cleanup() }
        let original = ISO8601DateFormatter().date(from: "2026-11-08T12:00:00Z")!
        var state = fixture.emptyState
        let round = state.startRound(for: fixture.plan.id, at: original)
        try ExecutionStateStore(directories: fixture.directories).save(state)
        fixture.now = ISO8601DateFormatter().date(from: "2026-11-08T19:00:00Z")!
        let (report, calls) = await fixture.run([], request: .resume(roundID: round.id))
        XCTAssertNotNil(report.fatalError)
        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(fixture.runtime.launches, 0)
    }

    func testUndispatchedRegularPhaseResumesWithoutRepeatingAnnihilation() async throws {
        let fixture = try FightFixture(priority: true)
        defer { fixture.cleanup() }
        var state = fixture.emptyState
        state.record(FightResult(status: .unconfirmed), for: fixture.step.key)
        var progress = FightProgress(regularStage: "1-7")
        progress.annihilation = FightResult(status: .completed, stage: "Annihilation", times: 1)
        state.fightProgress = [fixture.step.key: progress]
        let otherKey = WorkflowStep(planID: UUID(), clientID: fixture.client.id, accountID: fixture.account.id, task: .fight).key
        state.completedSteps.insert(otherKey)
        try ExecutionStateStore(directories: fixture.directories).save(state)
        let (report, calls) = await fixture.run([.init(result: command("Fight 1-7 1 times"))])
        XCTAssertTrue(report.isSuccess)
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(try parameters(calls[0])["stage"] as? String, "1-7")
        XCTAssertTrue(fixture.state.completedSteps.contains(otherKey))
    }

    func testUnreadableCheckpointStopsBeforeStartingGame() async throws {
        let fixture = try FightFixture()
        defer { fixture.cleanup() }
        try fixture.directories.prepare()
        try Data("invalid state".utf8).write(to: fixture.directories.executionState)
        let (report, calls) = await fixture.run([])
        XCTAssertNotNil(report.fatalError)
        XCTAssertTrue(calls.isEmpty)
        XCTAssertEqual(fixture.runtime.launches, 0)
    }

    func testRecommendedModeRunsWeeklyPolicyWithoutUsingDormantCustomParameters() async throws {
        let fixture = try FightFixture(priority: true)
        defer { fixture.cleanup() }
        fixture.plan.fight.usesCustomSettings = false
        fixture.plan.fight.medicine = -1
        fixture.plan.fight.stone = -1
        fixture.plan.fight.times = -1
        var memory = FightStageMemory()
        memory.remember("1-7", clientID: fixture.client.id, accountID: fixture.account.id)
        try FightStageMemoryStore(directories: fixture.directories).save(memory)
        let (report, calls) = await fixture.run([.init(result: command(), callbacks: noSanity), .init(result: command("Fight 1-7 1 times"))])
        XCTAssertTrue(report.isSuccess)
        XCTAssertEqual(calls.count, 2)
        XCTAssertEqual(try parameters(XCTUnwrap(calls.first))["stage"] as? String, "Annihilation")
        XCTAssertEqual(try parameters(XCTUnwrap(calls.last))["stage"] as? String, "1-7")
        for call in calls {
            for field in ["medicine", "medicine_expire_days", "stone", "times", "series"] { XCTAssertNil(try parameters(call)[field]) }
        }
        XCTAssertTrue(fixture.plan.fight.weeklyAnnihilation.enabled)
        XCTAssertEqual(fixture.state.fightProgress?[fixture.step.key]?.annihilation?.reason, .insufficientSanity)
        XCTAssertNil(fixture.state.fightProgress?[fixture.step.key]?.fallbackStage)
    }

    func testCheckpointWriteFailurePreventsFightDispatchAndClosesClient() async throws {
        let fixture = try FightFixture()
        defer { fixture.cleanup() }
        let (report, calls) = await fixture.run([], blockStateSave: true)
        XCTAssertNotNil(report.fatalError)
        XCTAssertTrue(calls.isEmpty)
        XCTAssertFalse(fixture.runtime.running)
    }

    func testIsolatedCallbacksAndFailureDetailsUseConfiguredRedaction() async throws {
        let fixture = try FightFixture()
        defer { fixture.cleanup() }
        fixture.client.kind = .official
        fixture.client.accounts[0].accountSelector = "fixture-private-token"
        let evidence = noAnnihilation.replacingOccurrences(of: "\"pre_task\":\"\"", with: "\"pre_task\":\"\",\"private\":\"fixture-private-token\"")
        _ = await fixture.run([.init(result: command("fixture-private-token user@example.com"), callbacks: evidence)])
        let files = try FileManager.default.contentsOfDirectory(at: fixture.directories.logs, includingPropertiesForKeys: nil)
        let output = try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined()
        XCTAssertTrue(output.contains("Fight callbacks"))
        XCTAssertFalse(output.contains("fixture-private-token"))
        XCTAssertFalse(output.contains("user@example.com"))
        XCTAssertFalse(fixture.runtime.events.contains { ($0.log.details ?? "").contains("fixture-private-token") })
    }

    private func parameters(_ call: FightTestCommands.Call) throws -> [String: Any] {
        let document = try XCTUnwrap(JSONSerialization.jsonObject(with: call.taskJSON) as? [String: Any])
        let tasks = try XCTUnwrap(document["tasks"] as? [[String: Any]])
        return try XCTUnwrap(tasks.first?["params"] as? [String: Any])
    }
}

func writeFightSettlementFixture(_ result: CommandResult, environment: [String: String]) throws {
    guard let path = environment["MAA_STATE_DIR"], result.exitCode == 0, !result.timedOut, !result.cancelled,
          let summary = MAAOutputSummaryParser.fightSummary(in: result.combinedOutput), summary.times > 0 else { return }
    let root = URL(filePath: path).appending(path: "debug")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let lines = try settlementCallbacks(stage: summary.stage,
        kind: FightStagePolicy.isAnnihilation(summary.stage) ? .annihilation : .regular, times: summary.times)
    try (lines + "\n").write(to: root.appending(path: "asst.log"), atomically: true, encoding: .utf8)
}
