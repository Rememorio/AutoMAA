import Foundation

/// Runs in an opt-in login agent. The listener never outlives the selected endpoint.
public enum RemoteServer {
    public typealias Start = @MainActor @Sendable (AppConfiguration, UUID, WorkflowRunRequest) async -> Void

    public static func serve(id: UUID, directories: AppDirectories, webRoot: URL,
                             start: @escaping Start) async throws {
        let access = RemoteAccessStore(directories: directories)
        guard let endpoint = try access.endpoint(), endpoint.id == id else { return }
        guard FileManager.default.isReadableFile(atPath: webRoot.appending(path: "index.html").path)
        else { throw RemoteAccessError.unavailable }
        let router = RemoteRouter(endpoint: endpoint, directories: directories, webRoot: webRoot, start: start)
        let identity = try endpoint.certificateID.map(RemoteCertificate.loadIdentity)
        let server = try RemoteHTTPServer(port: endpoint.port, identity: identity) { await router.respond($0) }
        _ = try await server.start()
        do {
            let lease = try ProcessLock(url: access.lease(for: id))
            defer { withExtendedLifetime(lease) {} }
            while server.isRunning, !Task.isCancelled {
                guard try access.endpoint() == endpoint else { break }
                try await Task.sleep(for: .seconds(1))
            }
            guard server.isRunning else { throw RemoteAccessError.unavailable }
        } catch {
            server.stop()
            await router.drain()
            throw error
        }
        server.stop()
        await router.drain()
    }
}

actor RemoteRouter {
    let endpoint: RemoteEndpoint
    let directories: AppDirectories
    let access: RemoteAccessStore
    private let webRoot: URL
    private let start: RemoteServer.Start
    private var workflow: Task<Void, Never>?
    private var revision: Revision?
    private var recentRequests: [UUID] = []
    private var closing = false

    init(endpoint: RemoteEndpoint, directories: AppDirectories, webRoot: URL, start: @escaping RemoteServer.Start) {
        self.endpoint = endpoint
        self.directories = directories
        access = RemoteAccessStore(directories: directories)
        self.webRoot = webRoot
        self.start = start
    }

    func drain() async {
        closing = true
        await workflow?.value
    }

    private struct Pair: Decodable { let code: String; let name: String }
    private struct Session: Encodable { let name: String; let canControl: Bool }
    private struct Snapshot: Encodable { let status: RemoteStatus; let device: Session; let revision: UUID }

    private func cookie(_ token: String) -> String {
        "__Host-AutoMAA=\(token); Path=/; HttpOnly; SameSite=Strict; Secure; Max-Age=\(token.isEmpty ? 0 : 7776000)"
    }

    private func sessionToken(_ headers: [String: String]) throws -> String {
        // A cookie on 127.0.0.1 would be sent to every local port.
        if endpoint.localOnly {
            guard let value = headers["authorization"], value.hasPrefix("Bearer ") else { throw RemoteAccessError.unauthorized }
            return String(value.dropFirst(7))
        }
        let prefix = "__Host-AutoMAA="
        let tokens = (headers["cookie"] ?? "").split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.hasPrefix(prefix) }
        guard tokens.count == 1 else { throw RemoteAccessError.unauthorized }
        return String(tokens[0].dropFirst(prefix.count))
    }

    func respond(_ request: RemoteHTTPRequest, now: Date = Date()) -> RemoteHTTPResponse {
        let headers = request.headers
        let post = request.method == "POST"
        guard !closing, !Task.isCancelled, headers["host"]?.lowercased() == endpoint.authority,
              headers["origin"].map({ $0 == endpoint.origin }) ?? !post,
              (try? access.endpoint()) == endpoint else { return .error(403, "请确认访问地址和服务状态。") }
        if !request.path.hasPrefix("/api/") {
            guard ["GET", "HEAD"].contains(request.method) else { return .error(405) }
            return page(request.path)
        }
        guard headers["x-automaa"] == "1",
              headers["sec-fetch-site"].map({ $0 == "same-origin" }) ?? true,
              !post || headers["content-type"]?.split(separator: ";").first?.lowercased() == "application/json"
        else { return .error(403, "请从配对页面访问。") }
        do {
            if post, request.path == "/api/v1/pair" {
                guard let pair = try? JSONDecoder().decode(Pair.self, from: request.body) else { return .badRequest }
                let token = try access.pair(endpoint: endpoint, code: pair.code, name: pair.name, now: now)
                if endpoint.localOnly { return try .encoded(["token": token]) }
                return .json(cookie: cookie(token))
            }
            let token = try sessionToken(headers)
            let device = try access.authenticate(endpoint: endpoint, token: token, now: now)
            switch (request.method, request.path) {
            case ("POST", "/api/v1/logout"):
                try access.revoke(device.id)
                return .json(cookie: endpoint.localOnly ? nil : cookie(""))
            case ("GET", "/api/v1/status"):
                let (configuration, status) = try snapshot(now: now)
                _ = try access.authenticate(endpoint: endpoint, token: token, now: now)
                let current = Revision(configuration: configuration, status: status)
                if revision?.matches(current) != true { revision = current }
                let session = Session(name: device.name, canControl: device.canControl)
                return try .encoded(Snapshot(status: status, device: session, revision: revision?.id ?? current.id))
            case ("GET", let path) where path.hasPrefix("/api/v1/reports/"):
                let value = path.dropFirst("/api/v1/reports/".count)
                guard value.utf8.count == 36, let id = UUID(uuidString: String(value)),
                      let report = try RemoteStatus.report(for: id, in: directories)
                else { return .error(404, "这次战报已不可用，请刷新记录。") }
                _ = try access.authenticate(endpoint: endpoint, token: token, now: now)
                return try .encoded(report)
            case ("POST", "/api/v1/command"):
                guard device.canControl else { return .error(403, "这台设备仅可查看。") }
                guard let command = try? JSONDecoder().decode(RemoteCommand.self, from: request.body) else { return .badRequest }
                guard command.revision == revision?.id, !recentRequests.contains(command.requestID)
                else { return .conflict }
                let (configuration, status) = try snapshot(now: now)
                guard revision?.matches(Revision(configuration: configuration, status: status)) == true,
                      !Task.isCancelled else { return .conflict }
                let action = try command.validate(status)
                // Check revocation again after the potentially slow status read.
                _ = try access.authenticate(endpoint: endpoint, token: token, now: now)
                switch action {
                case .stop(let runID):
                    let control = WorkflowRunControl(directories: directories)
                    guard let run = control.activeRun(), run.runID == runID, run.planID == command.planID
                    else { return .conflict }
                    try control.requestStop(for: run)
                case .run(let request):
                    guard workflow == nil, !ProcessLock.isHeld(at: directories.lock) else { return .conflict }
                    workflow = Task {
                        await start(configuration, command.planID, request)
                        workflow = nil
                    }
                }
                recentRequests = recentRequests.suffix(63) + [command.requestID]
                revision = nil
                return .json(status: 202)
            default: return .error(404)
            }
        } catch RemoteAccessError.unauthorized {
            return .error(401, "请重新配对。")
        } catch RemoteAccessError.expired {
            return .error(403, RemoteAccessError.expired.localizedDescription)
        } catch RemoteAccessError.limit {
            return .error(429, RemoteAccessError.limit.localizedDescription)
        } catch is WorkflowRunControlError {
            return .conflict
        } catch {
            return .error(503, "无法读取状态或执行操作，请在 Mac 上检查。")
        }
    }

    private func snapshot(now: Date) throws -> (AppConfiguration, RemoteStatus) {
        let configuration = try ConfigurationStore(directories: directories).readExisting()
        let status = try RemoteStatus.read(in: directories, configuration: configuration, now: now)
        return (configuration, status)
    }

    /// Changes to progress alone must not invalidate a stop confirmation.
    private struct Revision {
        let id = UUID()
        let configuration: AppConfiguration
        let status: RemoteStatus

        func matches(_ other: Self) -> Bool {
            let age = other.status.generatedAt.timeIntervalSince(status.generatedAt)
            return (0...90).contains(age) && configuration == other.configuration &&
                status.busy == other.status.busy && status.active?.id == other.status.active?.id &&
                status.history.first?.id == other.status.history.first?.id &&
                (status.busy || status.plans.elementsEqual(other.status.plans) {
                    $0.id == $1.id && $0.resumeRoundID == $1.resumeRoundID && $0.restartRoundID == $1.restartRoundID &&
                        $0.canStart == $1.canStart && $0.needsReview == $1.needsReview
                })
        }
    }

    private static let files = [
        "index.html": "text/html; charset=utf-8", "app.css": "text/css; charset=utf-8",
        "app.js": "text/javascript; charset=utf-8", "sw.js": "text/javascript; charset=utf-8",
        "manifest.webmanifest": "application/manifest+json",
        "icon.png": "image/png", "icon-192.png": "image/png", "overview.png": "image/png"
    ]

    private func page(_ path: String) -> RemoteHTTPResponse {
        let file = path == "/" ? "index.html" : String(path.dropFirst())
        guard let type = Self.files[file], let data = try? Data(contentsOf: webRoot.appending(path: file))
        else { return .error(404) }
        return .init(status: 200, headers: Self.headers(type, cache: "no-cache"), body: data)
    }

    static func headers(_ type: String, cache: String = "no-store") -> [String: String] {
        ["Content-Type": type, "Cache-Control": cache, "X-Content-Type-Options": "nosniff",
         "Referrer-Policy": "same-origin", "Cross-Origin-Resource-Policy": "same-origin",
         "Content-Security-Policy": "default-src 'self'; frame-ancestors 'none'; object-src 'none'; base-uri 'none'; form-action 'none'"]
    }
}

struct RemoteCommand: Codable, Sendable {
    enum Action: String, Codable { case start, resume, stop }
    enum Operation: Equatable { case run(WorkflowRunRequest), stop(UUID) }
    let action: Action
    let planID: UUID
    let revision: UUID
    let requestID: UUID
    let runID: UUID?
    let roundID: UUID?

    func validate(_ status: RemoteStatus) throws -> Operation {
        let conflict = WorkflowRunControlError.runEnded
        if action == .stop {
            guard roundID == nil, let runID, let active = status.active,
                  runID == active.id, active.planID == planID, !active.stopping else { throw conflict }
            return .stop(runID)
        }
        guard runID == nil, !status.busy, let plan = status.plans.first(where: { $0.id == planID }),
              plan.ready else { throw conflict }
        if action == .resume {
            guard let roundID, plan.resumeRoundID == roundID, !plan.needsReview else { throw conflict }
            return .run(.resume(roundID: roundID))
        }
        guard plan.canStart, plan.restartRoundID == roundID else { throw conflict }
        return .run(roundID.map { .restart(roundID: $0) } ?? .newRound)
    }
}

private extension RemoteHTTPResponse {
    static var badRequest: Self { .error(400, "请求格式有误，请刷新页面。") }
    static var conflict: Self { .error(409, "运行状态或方案已变化，请刷新后重试。") }

    static func error(_ status: Int, _ reason: String = "请求无效。") -> Self {
        let data = try? JSONEncoder().encode(["error": reason])
        return json(data ?? Data(), status: status)
    }

    static func encoded(_ value: some Encodable) throws -> Self {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try json(encoder.encode(value))
    }

    static func json(_ data: Data = Data("{}".utf8), status: Int = 200, cookie: String? = nil) -> Self {
        var headers = RemoteRouter.headers("application/json; charset=utf-8")
        headers["Set-Cookie"] = cookie
        return Self(status: status, headers: headers, body: data)
    }
}
