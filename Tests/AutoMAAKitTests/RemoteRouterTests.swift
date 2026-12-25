import Foundation
import Testing
@testable import AutoMAAKit

@MainActor
@Suite("Paired remote routes")
final class RemoteRouterTests {
    private struct Snapshot: Decodable {
        struct Device: Decodable { let name: String; let canControl: Bool }
        let status: RemoteStatus
        let device: Device
        let revision: UUID
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let directories = AppDirectories(root: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    private var store: RemoteAccessStore { RemoteAccessStore(directories: directories) }
    private var endpoint: RemoteEndpoint
    private let plan = AutomationPlan(name: "private plan")
    private let configuration: AppConfiguration
    private var cookie: String?
    private var starts: [WorkflowRunRequest] = []
    private lazy var router = RemoteRouter(endpoint: endpoint, directories: directories, webRoot: directories.root) {
        [weak self] config, planID, request in
        guard let self else { return }
        #expect(config == self.configuration)
        #expect(planID == self.plan.id)
        self.starts.append(request)
    }

    init() throws {
        endpoint = try RemoteEndpoint(origin: "https://remote.example", port: 62480)
        let client = ClientConfiguration(name: "private client", kind: .official,
            appPath: directories.root.appending(path: "Fake.app").path, address: "127.0.0.1:62481",
            profileName: "private-profile", bundleIdentifier: "example.test.private",
            accounts: [.init(name: "private account", accountSelector: "private selector")])
        configuration = .init(cliPath: "/usr/bin/true", clients: [client], plans: [plan])
        try ConfigurationStore(directories: directories).save(configuration)
        try store.configure(endpoint)
    }

    deinit { try? FileManager.default.removeItem(at: directories.root) }

    private func send(_ path: String, body: Data? = nil, headers: [String: String?] = [:],
                      after seconds: TimeInterval = 0) async -> RemoteHTTPResponse {
        var fields = ["host": endpoint.authority, "x-automaa": "1", "sec-fetch-site": "same-origin"]
        fields["cookie"] = cookie
        if body != nil {
            fields["content-type"] = "application/json; charset=utf-8"
            fields["origin"] = endpoint.origin
        }
        for (key, value) in headers { fields[key] = value }
        let request = RemoteHTTPRequest(method: body == nil ? "GET" : "POST", path: path, headers: fields, body: body ?? Data())
        return await router.respond(request, now: now.addingTimeInterval(seconds))
    }

    private func invitation(control: Bool = true) throws -> Data {
        let invitation = try store.invite(for: endpoint, canControl: control, now: now)
        return try JSONEncoder().encode(["code": invitation.code, "name": "测试设备"])
    }

    private func pair(control: Bool = true) async throws {
        let response = await send("/api/v1/pair", body: try invitation(control: control))
        try #require(response.status == 200)
        let header = try #require(response.headers["Set-Cookie"])
        cookie = header.components(separatedBy: ";").first
        #expect(header.hasPrefix("__Host-AutoMAA="))
        for flag in ["Path=/", "HttpOnly", "SameSite=Strict", "Secure"] {
            #expect(header.components(separatedBy: "; ").contains(flag))
        }
        #expect(response.body == Data("{}".utf8))
    }

    private func snapshot(after seconds: TimeInterval = 0) async throws -> Snapshot {
        let response = await send("/api/v1/status", after: seconds)
        try #require(response.status == 200)
        #expect(response.headers["Cache-Control"] == "no-store")
        let text = String(decoding: response.body, as: UTF8.self)
        #expect(!text.contains("private") && !text.contains("tokenHash"))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Snapshot.self, from: response.body)
    }

    private func command(_ action: RemoteCommand.Action, _ revision: UUID, planID: UUID? = nil, run: UUID? = nil,
                         round: UUID? = nil, id: UUID = UUID(), after seconds: TimeInterval = 0) async throws -> Int {
        let value = RemoteCommand(action: action, planID: planID ?? plan.id, revision: revision,
                                  requestID: id, runID: run, roundID: round)
        return await send("/api/v1/command", body: try JSONEncoder().encode(value), after: seconds).status
    }

    @Test("only bundled page paths are public, and changing or disabling the endpoint closes access")
    func publicFiles() async throws {
        let html = Data("<html></html>".utf8)
        try html.write(to: directories.root.appending(path: "index.html"))
        let home = await send("/")
        #expect(home.status == 200 && home.body == html)
        try html.write(to: directories.root.appending(path: "overview.png"))
        let illustration = await send("/overview.png")
        #expect(illustration.status == 200 && illustration.headers["Content-Type"] == "image/png")
        #expect(home.headers["Content-Security-Policy"]?.contains("frame-ancestors 'none'") == true)
        #expect(home.headers["Referrer-Policy"] == "same-origin")
        #expect(await send("/config.json").status == 404)
        #expect(await send("/../index.html").status == 404)
        #expect(await send("/", body: Data()).status == 405)
        #expect(await send("/api/v1/status").status == 401)
        try await pair()
        #expect(await send("/api/v1/unknown").status == 404)
        try store.configure(nil)
        #expect(await send("/api/v1/status").status == 403)
        #expect(await send("/").status == 403)
    }

    @Test("paired reports are fetched on demand without raw history, credentials or control privileges")
    func reports() async throws {
        let history = HistoryStore(directories: directories)
        let id = UUID()
        let path = "/api/v1/reports/" + id.uuidString
        let result = FightResult(status: .completed, stage: "1-7", times: 3, totalDrops: "private drops")
        let accounts: [RunDigest.Account] = [
            .init(number: 1, client: .official, resolved: 2, total: 2, completed: [.recruit],
                  battles: [.init(result, sensitiveValues: [])],
                  drops: [.init(name: "源岩", quantity: 4), .init(name: "private selector", quantity: 3),
                          .init(name: "private@example.org", quantity: 1)],
                  sanity: .init(current: 20, maximum: 135, observedAt: now.addingTimeInterval(-720))),
            .init(number: 2, client: .yoStarJP, resolved: 1, total: 2, completed: [.recruit],
                  failures: [.infrast], attention: .connection),
            .init(number: 3, client: .official, resolved: 2, total: 2)
        ]
        try history.append(.init(timestamp: now, level: .warning, message: "private log", details: "private details",
                                 runID: id, phase: .completed, planID: plan.id,
                                 runSummary: .init(completedSteps: 5, failedSteps: 1, unexecutedSteps: 0, totalSteps: 6),
                                 runAccounts: accounts))
        try history.append(.init(timestamp: now.addingTimeInterval(1), level: .warning, message: "private push failure",
                                 runID: id, phase: .completed, planID: plan.id))
        #expect(await send(path).status == 401)
        try await pair(control: false)
        let status = try await snapshot()
        let run = try #require(status.status.history.first)
        #expect(run.hasReport)
        #expect(run.reason == "基建失败")
        #expect(run.stepSummary == "5/6 个步骤完成，1 个失败")
        #expect(run.failedSteps == 1 && run.unconfirmedSteps == 0)
        #expect(!String(decoding: try status.status.json(), as: UTF8.self).contains("源岩"))
        #expect(await send(path, headers: ["origin": "https://other.example"]).status == 403)
        #expect(await send(path, headers: ["x-automaa": nil]).status == 403)
        #expect(await send(path + "/extra").status == 404)
        let response = await send(path)
        #expect(response.status == 200 && response.headers["Cache-Control"] == "no-store")
        let data = String(decoding: response.body, as: UTF8.self)
        for hidden in ["private", "details", "message", "itemId", "credentials", "selector", "fightResult"] {
            #expect(!data.contains(hidden))
        }
        let body = try #require(JSONSerialization.jsonObject(with: response.body) as? [String: Any])
        #expect(body["carried"] as? Int == 1)
        #expect(body["commonTasks"] as? [String] == ["公开招募"])
        let rows = try #require(body["accounts"] as? [[String: Any]])
        #expect(rows.compactMap { $0["number"] as? Int } == [2, 1])
        #expect(data.contains("基建失败") && data.contains("连接异常"))
        #expect(data.contains("1-7 × 3") && data.contains("源岩"))
        #expect((rows.last?["sanity"] as? [String: Any])?["current"] as? Int == 22)
        let later = try #require(JSONSerialization.jsonObject(with: await send(path, after: 720).body) as? NSDictionary)
        #expect(later.isEqual(to: body))
        try Data("invalid".utf8).write(to: directories.configuration)
        #expect(await send(path).status == 503)
        try ConfigurationStore(directories: directories).save(configuration)
        try history.clear()
        #expect(await send(path).status == 404)
        #expect(await send("/api/v1/logout", body: Data("{}".utf8)).status == 200)
        #expect(await send(path).status == 401)
    }

    @Test("cross-site or incorrectly framed requests cannot consume an invitation or access a paired session")
    func sameOrigin() async throws {
        let invitation = try invitation()
        for headers: [String: String?] in [
            ["host": "other.example"], ["origin": nil], ["origin": "null"], ["origin": "https://other.example"],
            ["sec-fetch-site": "cross-site"], ["x-automaa": nil], ["content-type": "text/plain"]
        ] {
            let response = await send("/api/v1/pair", body: invitation, headers: headers)
            #expect(response.status == 403 && response.headers["Set-Cookie"] == nil)
            #expect(response.headers["Access-Control-Allow-Origin"] == nil)
        }
        #expect(await send("/api/v1/pair", body: Data()).status == 400)
        let paired = await send("/api/v1/pair", body: invitation)
        try #require(paired.status == 200)
        cookie = paired.headers["Set-Cookie"]?.components(separatedBy: ";").first
        #expect(await send("/api/v1/pair", body: invitation).status == 403)
        #expect(await send("/api/v1/status", headers: ["origin": "https://other.example"]).status == 403)
        #expect(await send("/api/v1/status", headers: ["sec-fetch-site": "same-site"]).status == 403)
        #expect(await send("/api/v1/status", headers: ["x-automaa": nil]).status == 403)
        let session = try #require(cookie)
        #expect(await send("/api/v1/status", headers: ["cookie": session + "; " + session]).status == 401)
        #expect(await send("/api/v1/status", headers: ["sec-fetch-site": nil]).status == 200)
        let token = session.dropFirst("__Host-AutoMAA=".count)
        #expect(await send("/api/v1/status", headers: ["cookie": nil, "authorization": "Bearer " + token]).status == 401)
    }

    @Test("expired or exhausted pair attempts never create a device")
    func refusedPairing() async throws {
        let body = try invitation()
        #expect(await send("/api/v1/pair", body: body, after: 180).status == 403)
        let next = try invitation()
        let invalid = try JSONEncoder().encode(["name": "Test", "code": "wrong"])
        for _ in 0..<5 { #expect(await send("/api/v1/pair", body: invalid).status == 403) }
        #expect(await send("/api/v1/pair", body: next).status == 429)
        #expect(try store.devices(now: now).isEmpty)
    }

    @Test("loopback uses a one-hour bearer session with no cookie")
    func localSession() async throws {
        endpoint = try RemoteEndpoint(origin: "http://127.0.0.1:62480", port: 62480)
        try store.configure(endpoint)
        let paired = await send("/api/v1/pair", body: try invitation())
        #expect(paired.status == 200 && paired.headers["Set-Cookie"] == nil)
        let token = try #require(try JSONDecoder().decode([String: String].self, from: paired.body)["token"])
        let headers = ["authorization": "Bearer " + token]
        #expect(await send("/api/v1/status", headers: ["cookie": "__Host-AutoMAA=" + token]).status == 401)
        #expect(await send("/api/v1/status", headers: headers, after: 3599).status == 200)
        #expect(await send("/api/v1/status", headers: headers, after: 3600).status == 401)
    }

    @Test("view-only devices cannot issue commands, and logout, revocation and expiry all invalidate sessions")
    func permissions() async throws {
        try await pair(control: false)
        let view = try await snapshot()
        #expect(view.device.name == "测试设备" && !view.device.canControl)
        #expect(try await command(.start, view.revision) == 403)
        let logout = await send("/api/v1/logout", body: Data("{}".utf8))
        #expect(logout.status == 200 && logout.headers["Set-Cookie"]?.contains("Max-Age=0") == true)
        #expect(await send("/api/v1/status").status == 401)
        try await pair()
        let current = try await snapshot()
        #expect(current.device.canControl)
        #expect(await send("/api/v1/status", after: 90 * 86400).status == 401)
        try store.revoke(#require(try store.devices(now: now).first).id)
        #expect(try await command(.start, current.revision) == 401)
        await router.drain()
        #expect(starts.isEmpty)
    }

    @Test("starting requires a ready plan and a fresh revision, and consumes the revision and request ID")
    func start() async throws {
        try await pair()
        let first = try await snapshot()
        #expect(first.status.plans.first?.canStart == true)
        let revision = first.revision
        #expect(try await command(.start, UUID()) == 409)
        #expect(try await command(.start, revision, planID: UUID()) == 409)
        #expect(try await command(.start, revision, run: UUID()) == 409)
        #expect(try await command(.start, revision, round: UUID()) == 409)
        #expect(try await command(.resume, revision) == 409)
        #expect(try await command(.stop, revision, run: UUID()) == 409)
        #expect(try await command(.start, revision, after: 91) == 409)
        let renewed = try await snapshot(after: 92)
        #expect(renewed.revision != revision)
        let id = UUID()
        #expect(try await command(.start, renewed.revision, id: id, after: 92) == 202)
        #expect(try await command(.start, renewed.revision, after: 92) == 409)
        let next = try await snapshot(after: 93)
        #expect(next.revision != renewed.revision)
        #expect(try await command(.start, next.revision, id: id, after: 93) == 409)
        await router.drain()
        #expect(starts == [.newRound])
        #expect(await send("/api/v1/status").status == 403)
    }

    @Test("even a private configuration edit invalidates confirmation, and corrupt storage is a service failure")
    func staleConfiguration() async throws {
        try await pair()
        let first = try await snapshot()
        let configurationStore = ConfigurationStore(directories: directories)
        var edited = configuration
        edited.clients[0].accounts[0].accountSelector = "private changed selector"
        try configurationStore.save(edited)
        #expect(try await command(.start, first.revision) == 409)
        let changed = try await snapshot()
        #expect(changed.revision != first.revision)
        edited.clients[0].enabled = false
        try configurationStore.save(edited)
        let invalid = try await snapshot()
        #expect(invalid.status.plans.first?.ready == false)
        #expect(try await command(.start, invalid.revision) == 409)
        #expect(await send("/api/v1/command", body: Data("{}".utf8)).status == 400)
        try Data("private damaged file".utf8).write(to: directories.configuration)
        let failure = await send("/api/v1/status")
        #expect(failure.status == 503 && !String(decoding: failure.body, as: UTF8.self).contains("private"))
        #expect(try await command(.start, invalid.revision) == 503)
        await router.drain()
        #expect(starts.isEmpty)
    }

    @Test("resume and explicit restart are bound to the currently unfinished round", arguments: [true, false])
    func unfinishedRound(resume: Bool) async throws {
        try await pair()
        var state = ExecutionState().forGameDays(of: configuration.clients, at: now)
        let round = state.startRound(for: plan.id, at: now)
        let execution = ExecutionStateStore(directories: directories)
        try execution.save(state)
        let first = try await snapshot()
        #expect(try await command(.start, first.revision) == 409)
        #expect(try await command(.resume, first.revision) == 409)
        #expect(try await command(.resume, first.revision, run: UUID(), round: round.id) == 409)
        let next = state.startRound(for: plan.id, at: now)
        try execution.save(state)
        #expect(try await command(.resume, first.revision, round: round.id) == 409)
        #expect(try await command(.start, first.revision, round: round.id) == 409)
        let fresh = try await snapshot()
        #expect(fresh.revision != first.revision)
        #expect(fresh.status.plans.first?.resumeRoundID == next.id)
        #expect(fresh.status.plans.first?.restartRoundID == next.id)
        #expect(try await command(resume ? .resume : .start, fresh.revision, round: next.id) == 202)
        await router.drain()
        #expect(starts == [resume ? .resume(roundID: next.id) : .restart(roundID: next.id)])
    }

    @Test("a known round ID never grants permission to retry a battle awaiting a manual decision")
    func uncertainBattle() async throws {
        try await pair()
        var state = ExecutionState().forGameDays(of: configuration.clients, at: now)
        let round = state.startRound(for: plan.id, at: now)
        let client = configuration.clients[0]
        for task in plan.enabledTasks {
            let step = WorkflowStep(planID: plan.id, clientID: client.id, accountID: client.accounts[0].id, task: task)
            if task == .fight {
                state.record(.init(status: .unconfirmed, stage: "1-7", reason: .unexpectedStage), for: step.key, at: now)
            } else {
                state.completedSteps.insert(step.key)
            }
        }
        try ExecutionStateStore(directories: directories).save(state)
        let current = try await snapshot()
        #expect(current.status.plans.first?.needsReview == true)
        #expect(try await command(.resume, current.revision, round: round.id) == 409)
        #expect(try await command(.start, current.revision) == 409)
        await router.drain()
        #expect(starts.isEmpty)
    }

    @Test("safety stop targets the same live run despite progress, never a replacement or a different plan")
    func stop() async throws {
        try await pair()
        let idle = try await snapshot()
        let lock = try ProcessLock(url: directories.lock)
        defer { withExtendedLifetime(lock) {} }
        let control = WorkflowRunControl(directories: directories)
        let old = WorkflowRunIdentity(runID: UUID(), planID: plan.id, lockID: lock.identity)
        try control.activate(old)
        let previous = try await snapshot()
        let live = WorkflowRunIdentity(runID: UUID(), planID: plan.id, lockID: lock.identity)
        try control.activate(live)
        #expect(try await command(.start, idle.revision) == 409)
        #expect(try await command(.stop, previous.revision, run: old.runID) == 409)
        let current = try await snapshot()
        let revision = current.revision
        #expect(current.status.active?.id == live.runID)
        #expect(try await command(.start, revision) == 409)
        #expect(try await command(.stop, revision) == 409)
        #expect(try await command(.stop, revision, planID: UUID(), run: live.runID) == 409)
        #expect(try await command(.stop, revision, run: old.runID) == 409)
        #expect(try await command(.stop, revision, run: live.runID, round: UUID()) == 409)
        #expect(!control.isStopRequested(for: live))
        try HistoryStore(directories: directories).append(.init(timestamp: now, level: .info, message: "private",
            runID: live.runID, phase: .runningTask, progress: 0.5, planID: plan.id))
        #expect(try await command(.stop, revision, run: live.runID) == 202)
        #expect(control.isStopRequested(for: live))
        let stopping = try await snapshot()
        #expect(stopping.status.active?.stopping == true)
        #expect(try await command(.stop, stopping.revision, run: live.runID) == 409)
        await router.drain()
        #expect(starts.isEmpty)
    }
}
