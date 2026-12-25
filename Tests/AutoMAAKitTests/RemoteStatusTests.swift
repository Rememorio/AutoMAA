import Foundation
import Testing
@testable import AutoMAAKit

@Suite("Local and paired status")
struct RemoteStatusTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let account = AccountConfiguration(name: "private account", accountSelector: "private selector")
    private let plan = AutomationPlan(name: "private plan", schedule: .init(enabled: true))

    private func fixture(_ body: (AppDirectories, AppConfiguration) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let directories = AppDirectories(root: root)
        defer { try? FileManager.default.removeItem(at: root) }
        let client = ClientConfiguration(name: "private client", kind: .official, appPath: root.appending(path: "Fake.app").path,
                                         address: "127.0.0.1:63407", profileName: "private-profile",
                                         bundleIdentifier: "example.test.private", accounts: [account])
        let config = AppConfiguration(cliPath: "/usr/bin/true", clients: [client], plans: [plan])
        try ConfigurationStore(directories: directories).save(config)
        try body(directories, config)
    }

    @Test("snapshot is versioned, excludes arbitrary text, and scopes ordinals and sanity to enabled accounts")
    func sanitizedStatus() throws {
        try fixture { directories, original in
            var config = original
            let first = AccountConfiguration(name: "private other", accountSelector: "private other")
            config.clients[0].accounts = [.init(name: "disabled", enabled: false), first, account]
            config.clients.insert(ClientConfiguration(name: "disabled", kind: .official, appPath: "/fixture/unused",
                address: "127.0.0.1:63408", profileName: "unused", bundleIdentifier: "example.test.unused",
                enabled: false, accounts: [.init(name: "private")]), at: 0)
            let destination = PushSettings()
            config.notifications[.feishu] = destination
            try ConfigurationStore(directories: directories).save(config)
            let client = config.clients[1]
            let sanity = AccountSanityStore(directories: directories)
            try sanity.record(.init(current: 80, maximum: 125, observedAt: now), client: client, account: account)
            try sanity.record(.init(current: 95, maximum: 125, observedAt: now, isReliable: false), client: client, account: first)
            let lock = try ProcessLock(url: directories.lock)
            defer { withExtendedLifetime(lock) {} }
            let identity = WorkflowRunIdentity(runID: UUID(), planID: plan.id, lockID: lock.identity)
            try WorkflowRunControl(directories: directories).activate(identity)
            try HistoryStore(directories: directories).append(.init(timestamp: now, level: .info, message: "private log entry",
                details: "private screenshot and diagnostics", runID: identity.runID, phase: .runningTask, progress: 0.4,
                planID: plan.id, clientID: client.id, accountID: account.id, task: .fight,
                fightResult: .init(status: .failed, stage: "private stage", totalDrops: "private drops")))
            let status = try RemoteStatus.read(in: directories, now: now)
            let data = try status.json()
            let text = String(decoding: data, as: UTF8.self)
            for forbidden in ["private", client.address, "Fake.app", "selectorDigest", client.id.uuidString, account.id.uuidString,
                              lock.identity.uuidString, destination.credentialID.uuidString, "details", "message", "fightResult"] {
                #expect(!text.contains(forbidden))
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let response = try decoder.decode(RemoteStatus.self, from: data)
            #expect(response.schemaVersion == 1 && response.generatedAt == now)
            #expect(response.busy && response.history.isEmpty)
            let active = try #require(response.active)
            #expect(active.id == identity.runID && active.outcome == .running && !active.stale)
            #expect(active.failedSteps == nil && active.unconfirmedSteps == nil)
            #expect(active.accountNumber == 2 && active.accountCount == 2)
            #expect(active.task == TaskKind.fight.title && active.progress == 0.4)
            let summary = try #require(response.plans.first)
            #expect(summary.id == plan.id && summary.number == 1)
            #expect(summary.accountCount == 2 && summary.sanity.count == 1)
            #expect(summary.sanity.first?.accountNumber == 2 && summary.sanity.first?.current == 80)
            config.clients[1].accounts[1].enabled = false
            let updated = try RemoteStatus.read(in: directories, configuration: config, now: now)
            #expect(updated.plans[0].sanity.map(\.accountNumber) == [1])
            let recovered = try RemoteStatus.read(in: directories, now: now.addingTimeInterval(720)).plans[0].sanity[0]
            #expect(recovered.current == 80 && recovered.estimatedCurrent == 82)
            #expect(recovered.fullAt == now.addingTimeInterval(45 * 360))
            #expect(summary.nextRunAt == PlanScheduleFormatter.nextRunDate(plan.schedule, after: now))
            #expect(summary.tasks == plan.enabledTasks.map(\.title))
            let later = try RemoteStatus.read(in: directories, now: now.addingTimeInterval(86_400))
            #expect(later.active?.stale == true)
            #expect(later.plans.first?.sanity.isEmpty == true)
            try HistoryStore(directories: directories).append(.init(timestamp: now, level: .success, message: "done",
                runID: identity.runID, phase: .completed, planID: plan.id,
                runAccounts: [.init(number: 1, client: .official, resolved: 1, total: 1, completed: [.recruit])]))
            #expect(try RemoteStatus.report(for: identity.runID, in: directories) == nil)
        }
    }

    @Test("abandoned identities never resurrect even when a different process holds the lock")
    func abandonedRun() throws {
        try fixture { directories, _ in
            let control = WorkflowRunControl(directories: directories)
            let id = UUID()
            do {
                let lock = try ProcessLock(url: directories.lock)
                defer { withExtendedLifetime(lock) {} }
                let identity = WorkflowRunIdentity(runID: id, planID: plan.id, lockID: lock.identity)
                try control.activate(identity)
                let early = try RemoteStatus.read(in: directories)
                #expect(early.busy && early.active?.id == id && early.active?.stale == true)
                #expect(early.active?.stopping == false)
                try control.requestStop(for: identity)
                #expect(try RemoteStatus.read(in: directories).active?.stopping == true)
                try HistoryStore(directories: directories).append(.init(timestamp: now, level: .info, message: "private",
                    runID: id, phase: .launching, planID: plan.id))
            }
            let idle = try RemoteStatus.read(in: directories)
            #expect(!idle.busy && idle.active == nil)
            #expect(idle.history.first?.outcome == .interrupted)
            #expect(idle.history.first?.stale == true && idle.history.first?.stopping == false)
            let other = try ProcessLock(url: directories.lock)
            defer { withExtendedLifetime(other) {} }
            let busy = try RemoteStatus.read(in: directories)
            #expect(busy.busy && busy.active == nil)
        }
    }

    @Test("terminal outcomes survive notification warnings and exclude unrelated maintenance")
    func outcomes() throws {
        try fixture { directories, _ in
            let store = HistoryStore(directories: directories)
            let failed = UUID()
            try store.append(.init(timestamp: now, level: .error, message: "private failure", runID: failed,
                                   phase: .failed, startBlocker: .screenCapturePermission, planID: plan.id))
            try store.append(.init(timestamp: now.addingTimeInterval(1), level: .warning, message: "private warning",
                                   runID: failed, phase: .completed, progress: 1, planID: plan.id))
            try store.append(.init(timestamp: now.addingTimeInterval(2), level: .info, message: "private maintenance",
                                   runID: UUID(), phase: .updating))
            try store.append(.init(timestamp: now.addingTimeInterval(3), level: .warning, message: "private summary",
                                   runID: UUID(), phase: .completed, progress: 1, planID: plan.id,
                                   runSummary: .init(completedSteps: 4, failedSteps: 1, unexecutedSteps: 2, totalSteps: 7)))
            try store.append(.init(timestamp: now.addingTimeInterval(4), level: .warning, message: "private stopped",
                                   runID: UUID(), phase: .cancelled, planID: plan.id))
            let status = try RemoteStatus.read(in: directories)
            #expect(status.history.map(\.outcome) == [.stopped, .partial, .failed])
            let partial = try #require(status.history.first { $0.outcome == .partial })
            #expect(partial.completedSteps == 4 && partial.unexecutedSteps == 2)
            let failure = try #require(status.history.first { $0.id == failed })
            #expect(failure.reason == WorkflowStartBlocker.screenCapturePermission.title)
            #expect(failure.updatedAt == now && failure.needsAttention)
            #expect(!String(decoding: try status.json(), as: UTF8.self).contains("private"))
        }
    }

    @Test("history distinguishes failed, unconfirmed and unnecessary steps and omits missing counts", arguments: [
        WorkflowRunSummary(completedSteps: 0, failedSteps: 1, unexecutedSteps: 0, totalSteps: 1),
        .init(completedSteps: 0, failedSteps: 0, unexecutedSteps: 0, totalSteps: 1, unconfirmedSteps: 1),
        .init(completedSteps: 0, failedSteps: 0, unexecutedSteps: 0, totalSteps: 1, unnecessarySteps: 1),
        nil
    ])
    func historyStepCounts(_ summary: WorkflowRunSummary?) throws {
        try fixture { directories, _ in
            try HistoryStore(directories: directories).append(.init(timestamp: now, level: .success, message: "done",
                runID: UUID(), phase: .completed, planID: plan.id, runSummary: summary))
            let data = try RemoteStatus.read(in: directories).json()
            let status = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let run = try #require((status["history"] as? [[String: Any]])?.first)
            if let summary {
                #expect(run["failedSteps"] as? Int == summary.failedSteps)
                #expect(run["unconfirmedSteps"] as? Int == summary.unconfirmedSteps)
            } else {
                #expect(run["failedSteps"] == nil)
                #expect(run["unconfirmedSteps"] == nil)
            }
        }
    }

    @Test("history is bounded and a notification alone cannot establish success")
    func boundedHistory() throws {
        try fixture { directories, _ in
            let store = HistoryStore(directories: directories)
            let removedPlan = UUID()
            let expiredID = UUID()
            try store.append(.init(timestamp: now, level: .success, message: "done", runID: expiredID,
                                   phase: .completed, planID: removedPlan,
                                   runAccounts: [.init(number: 1, client: .official, resolved: 1, total: 1)]))
            #expect(try RemoteStatus.report(for: expiredID, in: directories) != nil)
            for offset in 1...20 {
                try store.append(.init(timestamp: now.addingTimeInterval(Double(offset)), level: .success, message: "private",
                                       runID: UUID(), phase: .completed, progress: 1, planID: removedPlan))
            }
            #expect(try RemoteStatus.report(for: expiredID, in: directories) == nil)
            try store.append(.init(timestamp: now.addingTimeInterval(21), level: .warning, message: "private notification",
                                   runID: UUID(), phase: .completed, progress: 1, planID: plan.id))
            let status = try RemoteStatus.read(in: directories)
            #expect(status.history.count == 20)
            #expect(status.history.first?.outcome == .interrupted)
            let oldest = try #require(status.history.last)
            #expect(oldest.startedAt == now.addingTimeInterval(2))
            #expect(oldest.outcome == .completed && oldest.planID == removedPlan && oldest.planNumber == nil)
            #expect(status.history.allSatisfy { !$0.hasReport })
            #expect(try RemoteStatus.report(for: oldest.id, in: directories) == nil)
        }
    }

    @Test("resume is limited to the current game day and never authorizes uncertain battles")
    func rounds() throws {
        try fixture { directories, original in
            var config = original
            config.plans[0].recruit.enabled = false
            config.plans[0].infrast.enabled = false
            config.plans[0].mall.enabled = false
            config.plans[0].award.enabled = false
            try ConfigurationStore(directories: directories).save(config)
            var state = ExecutionState().forGameDays(of: config.clients, at: now)
            let round = state.startRound(for: plan.id, at: now)
            let execution = ExecutionStateStore(directories: directories)
            try execution.save(state)
            let fresh = try #require(try RemoteStatus.read(in: directories, now: now).plans.first)
            #expect(fresh.ready && fresh.canStart)
            #expect(fresh.resumeRoundID == round.id && fresh.restartRoundID == round.id)
            let key = WorkflowStep(planID: plan.id, clientID: config.clients[0].id, accountID: account.id, task: .fight).key
            state.record(.init(status: .unconfirmed, stage: "1-7", reason: .unexpectedStage), for: key, at: now)
            try execution.save(state)
            let pending = try #require(try RemoteStatus.read(in: directories, now: now).plans.first)
            #expect(pending.needsReview && pending.resumeRoundID == nil)
            #expect(pending.canStart && pending.restartRoundID == round.id)
            let expired = try #require(try RemoteStatus.read(in: directories, now: now.addingTimeInterval(90_000)).plans.first)
            #expect(expired.resumeRoundID == nil && expired.restartRoundID == nil && !expired.needsReview)
        }
    }

    @Test("missing and malformed data are never regenerated by status reads")
    func readOnly() throws {
        try fixture { directories, _ in
            try ConfigurationStore(directories: directories).save(.init(cliPath: "/usr/bin/true", clients: []))
            let empty = try RemoteStatus.read(in: directories)
            #expect(empty.plans.allSatisfy { !$0.ready && !$0.canStart })
            try Data("invalid".utf8).write(to: directories.configuration)
            #expect(throws: DecodingError.self) { try RemoteStatus.read(in: directories) }
            #expect(try Data(contentsOf: directories.configuration) == Data("invalid".utf8))
            try FileManager.default.removeItem(at: directories.root)
            #expect(throws: CocoaError.self) { try RemoteStatus.read(in: directories) }
            #expect(!FileManager.default.fileExists(atPath: directories.root.path))
        }
    }
}
