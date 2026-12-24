import Foundation
import Network
import Security
import os

struct RemoteHTTPRequest: Sendable {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data

    enum Failure: Int, Error {
        case invalid = 400, payloadTooLarge = 413, headersTooLarge = 431
    }

    // Exactly one HTTP/1.1 request, with a fixed-size body. Never interpret forwarded framing.
    struct Decoder {
        private static let separator = Data("\r\n\r\n".utf8)
        private static let headerLimit = 16_384
        private static let bodyLimit = 8_192
        private var buffer = Data()
        private var head: (method: String, path: String, headers: [String: String], length: Int)?

        mutating func append(_ chunk: Data) throws -> RemoteHTTPRequest? {
            let searchStart = max(0, buffer.count - 3)
            buffer.append(chunk)
            if head == nil {
                guard let marker = buffer.range(of: Self.separator, in: searchStart..<buffer.count) else {
                    guard buffer.count < Self.headerLimit else { throw Failure.headersTooLarge }
                    return nil
                }
                guard marker.upperBound <= Self.headerLimit else { throw Failure.headersTooLarge }
                guard let text = String(data: buffer.prefix(marker.lowerBound), encoding: .ascii) else {
                    throw Failure.invalid
                }
                let lines = text.components(separatedBy: "\r\n")
                let parts = lines[0].components(separatedBy: " ")
                guard parts.count == 3, !parts[0].isEmpty, parts[0].utf8.allSatisfy({ (65...90).contains($0) }),
                      parts[1].hasPrefix("/"), !parts[1].hasPrefix("//"), !parts[1].contains("#"),
                      !parts[1].contains("\\"), parts[1].utf8.allSatisfy({ (33...126).contains($0) }),
                      parts[2] == "HTTP/1.1" else { throw Failure.invalid }

                var headers: [String: String] = [:]
                for line in lines.dropFirst() {
                    guard let colon = line.firstIndex(of: ":") else { throw Failure.invalid }
                    let name = line[..<colon].lowercased()
                    let value = line[line.index(after: colon)...]
                    guard validHeader(name, value), headers[name] == nil else { throw Failure.invalid }
                    headers[name] = value.trimmingCharacters(in: .whitespaces)
                }
                guard let host = headers["host"], !host.isEmpty,
                      !host.contains(where: { $0.isWhitespace || $0 == "," }),
                      headers["transfer-encoding"] == nil, headers["expect"] == nil,
                      headers["upgrade"] == nil, headers["trailer"] == nil else { throw Failure.invalid }
                let length = headers["content-length"] ?? "0"
                guard !length.isEmpty, length.utf8.allSatisfy({ (48...57).contains($0) }),
                      parts[0] != "POST" || headers["content-length"] != nil else { throw Failure.invalid }
                guard let count = Int(length), count <= Self.bodyLimit else { throw Failure.payloadTooLarge }
                guard count == 0 || parts[0] == "POST" else { throw Failure.invalid }
                head = (parts[0], parts[1], headers, count)
                buffer = buffer.subdata(in: marker.upperBound..<buffer.count)
            }
            guard let head, buffer.count >= head.length else { return nil }
            guard buffer.count == head.length else { throw Failure.invalid }
            return RemoteHTTPRequest(method: head.method, path: head.path, headers: head.headers, body: buffer)
        }
    }
}

private func validHeader(_ name: String, _ value: some StringProtocol) -> Bool {
    !name.isEmpty && name.utf8.allSatisfy {
        (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
    } && value.utf8.allSatisfy { $0 == 9 || (32...126).contains($0) }
}

struct RemoteHTTPResponse: Sendable {
    let status: Int
    let headers: [String: String]
    let body: Data

    func data(headOnly: Bool) -> Data {
        var text = "HTTP/1.1 \(status) \(status < 400 ? "OK" : "Error")\r\nConnection: close\r\n"
        for (name, value) in headers {
            guard validHeader(name, value), !["connection", "transfer-encoding", "content-length"].contains(name.lowercased())
            else { return Data("HTTP/1.1 500 Error\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8) }
            text += "\(name): \(value)\r\n"
        }
        let allowsBody = status != 204 && status != 304
        if allowsBody { text += "Content-Length: \(body.count)\r\n" }
        var output = Data((text + "\r\n").utf8)
        if allowsBody && !headOnly { output.append(body) }
        return output
    }
}

final class RemoteHTTPServer: Sendable {
    typealias Handler = @Sendable (RemoteHTTPRequest) async -> RemoteHTTPResponse

    private struct State {
        var started = false
        var stopped = false
        var startup: CheckedContinuation<UInt16, Error>?
        var clients: [ObjectIdentifier: (connection: NWConnection, task: Task<Void, Never>)] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let queue = DispatchQueue(label: "AutoMAA.RemoteHTTP")
    private let listener: NWListener
    private let handler: Handler

    init(port: UInt16, identity: sec_identity_t? = nil, handler: @escaping Handler) throws {
        let parameters: NWParameters
        if let identity {
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
            sec_protocol_options_set_local_identity(tls.securityProtocolOptions, identity)
            parameters = NWParameters(tls: tls)
        } else {
            parameters = .tcp
        }

        // Plain HTTP and ephemeral test listeners are always private to this Mac.
        let endpointPort = NWEndpoint.Port(rawValue: port) ?? .any
        if identity == nil || port == 0 {
            parameters.requiredInterfaceType = .loopback
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: endpointPort)
            listener = try NWListener(using: parameters)
        } else {
            listener = try NWListener(using: parameters, on: endpointPort)
        }
        self.handler = handler
    }

    var isRunning: Bool {
        state.withLock { $0.started && $0.startup == nil && !$0.stopped }
    }

    deinit { stop() }

    func start() async throws -> UInt16 {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                state.withLock { state in
                    guard !state.started, !state.stopped else {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    state.started = true
                    state.startup = continuation
                    listener.stateUpdateHandler = { [weak self] event in
                        guard let self else { return }
                        switch event {
                        case .ready:
                            guard let port = listener.port else { stop(error: NWError.posix(.EINVAL)); return }
                            didStart(on: port.rawValue)
                        case .failed(let error), .waiting(let error): stop(error: error)
                        case .cancelled: stop()
                        default: break
                        }
                    }
                    listener.newConnectionHandler = { [weak self] connection in
                        guard let self else { connection.cancel(); return }
                        accept(connection)
                    }
                    listener.start(queue: queue)
                }
            }
        } onCancel: { stop() }
    }

    private func didStart(on port: UInt16) {
        state.withLock { state in
            state.startup?.resume(returning: port)
            state.startup = nil
        }
    }

    func stop() { stop(error: CancellationError()) }

    private func stop(error: Error) {
        let pending = state.withLock { state -> State? in
            guard !state.stopped else { return nil }
            defer { state = State(stopped: true) }
            return state
        }
        guard let pending else { return }
        pending.startup?.resume(throwing: error)
        listener.cancel()
        for client in pending.clients.values {
            client.task.cancel()
            client.connection.cancel()
        }
    }

    private func accept(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        state.withLock { state in
            guard !state.stopped, state.clients.count < 16 else { connection.cancel(); return }
            connection.start(queue: queue)
            let task = Task { [weak self, handler] in
                defer {
                    connection.cancel()
                    self?.state.withLock { $0.clients[id] = nil }
                }
                await Self.serve(connection, handler: handler)
            }
            state.clients[id] = (connection, task)
            queue.asyncAfter(deadline: .now() + 10) { [weak self, weak connection] in
                guard let connection else { return }
                self?.state.withLock { $0.clients[id]?.task }?.cancel()
                connection.cancel()
            }
        }
    }

    private static func serve(_ connection: NWConnection, handler: Handler) async {
        var decoder = RemoteHTTPRequest.Decoder()
        let response: RemoteHTTPResponse
        var headOnly = false
        do {
            while true {
                let chunk: Data = try await withCheckedThrowingContinuation { continuation in
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 8_192) { data, _, _, error in
                        if let data, !data.isEmpty, error == nil { continuation.resume(returning: data) }
                        else { continuation.resume(throwing: CancellationError()) }
                    }
                }
                guard let request = try decoder.append(chunk) else { continue }
                try Task.checkCancellation()
                headOnly = request.method == "HEAD"
                response = await handler(request)
                break
            }
        } catch let failure as RemoteHTTPRequest.Failure {
            response = RemoteHTTPResponse(status: failure.rawValue, headers: [:], body: Data())
        } catch { return }
        guard !Task.isCancelled else { return }
        await withCheckedContinuation { continuation in
            connection.send(content: response.data(headOnly: headOnly), completion: .contentProcessed { _ in
                continuation.resume()
            })
        }
    }
}
