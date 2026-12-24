import Foundation
import Testing
@testable import AutoMAAKit

@Suite("Loopback HTTP transport")
struct RemoteHTTPTests {
    @Test("headers and UTF-8 bodies may span any number of reads")
    func fragments() throws {
        let body = Data(#"{"name":"平板"}"#.utf8)
        let text = "POST /pair HTTP/1.1\r\nHOST: example.invalid\r\nOrigin: https://example.invalid\r\n"
            + "Content-Length: \(body.count)\r\n\r\n"
        let data = Data(text.utf8) + body
        var decoder = RemoteHTTPRequest.Decoder()
        for byte in data.dropLast() {
            #expect(try decoder.append(Data([byte])) == nil)
        }
        let request = try #require(try decoder.append(data.suffix(1)))
        #expect(request.method == "POST" && request.path == "/pair")
        #expect(request.headers["host"] == "example.invalid")
        #expect(request.headers["origin"] == "https://example.invalid")
        #expect(request.body == body)
    }

    @Test("ambiguous framing and malformed request lines are refused", arguments: [
        "GET / HTTP/1.1",
        "GET / HTTP/1.1\r\nHost: test\r\nhost: test",
        "GET / HTTP/1.1\r\nHost: test\r\n Transfer-Encoding: chunked",
        "GET / HTTP/1.1\r\nHost: test\r\nX-Fold: value\nmore",
        "GET / HTTP/1.0\r\nHost: test",
        "GET //example.invalid/ HTTP/1.1\r\nHost: test",
        "GET / HTTP/1.1\r\nHost: test\r\nContent-Length: 2",
        "POST / HTTP/1.1\r\nHost: test",
        "POST / HTTP/1.1\r\nHost: test\r\nContent-Length: +2",
        "POST / HTTP/1.1\r\nHost: test\r\nContent-Length: 5\r\ncontent-length: 5",
        "POST / HTTP/1.1\r\nHost: test\r\nContent-Length: 1\r\nTransfer-Encoding: chunked",
        "POST / HTTP/1.1\r\nHost: test\r\nContent-Length: 0\r\n\r\nGET / HTTP/1.1\r\nHost: test"
    ])
    func rejects(_ text: String) {
        var decoder = RemoteHTTPRequest.Decoder()
        #expect(throws: RemoteHTTPRequest.Failure.invalid) { try decoder.append(Data((text + "\r\n\r\n").utf8)) }
    }

    @Test("the parser bounds incomplete heads and checks content sizes before buffering")
    func limits() {
        var decoder = RemoteHTTPRequest.Decoder()
        #expect(throws: RemoteHTTPRequest.Failure.headersTooLarge) {
            try decoder.append(Data(repeating: 65, count: 16_384))
        }
        for length in ["8193", String(repeating: "9", count: 200)] {
            var parser = RemoteHTTPRequest.Decoder()
            #expect(throws: RemoteHTTPRequest.Failure.payloadTooLarge) {
                try parser.append(Data("POST / HTTP/1.1\r\nHost: test\r\nContent-Length: \(length)\r\n\r\n".utf8))
            }
        }
    }

    @Test("responses use exact byte counts, suppress HEAD bodies and disallow header injection")
    func responseFraming() {
        let body = Data("安全停止".utf8)
        let response = RemoteHTTPResponse(status: 200, headers: ["Content-Type": "text/plain"], body: body)
        let head = response.data(headOnly: true)
        #expect(response.data(headOnly: false) == head + body)
        #expect(String(decoding: head, as: UTF8.self).contains("Content-Length: \(body.count)\r\n"))
        let invalid = RemoteHTTPResponse(status: 200, headers: ["Location": "/\r\nMore: text"], body: body)
        #expect(String(decoding: invalid.data(headOnly: false), as: UTF8.self).hasPrefix("HTTP/1.1 500 "))
    }

    @Test("a local ephemeral listener serves one request and rejects a second bind")
    func loopback() async throws {
        let echo: RemoteHTTPServer.Handler = { request in
            RemoteHTTPResponse(status: 200, headers: ["Content-Type": "application/json"], body: request.body)
        }
        let server = try RemoteHTTPServer(port: 0, handler: echo)
        defer { server.stop() }
        #expect(!server.isRunning)
        let port = try await server.start()
        #expect(server.isRunning)
        try #require(port > 1024)
        let listeners = try await CommandRunner().run(
            executable: "/usr/sbin/lsof",
            arguments: ["-nP", "-a", "-p", String(getpid()), "-iTCP:\(port)", "-sTCP:LISTEN", "-Fn"],
            timeout: 4
        )
        #expect(listeners.standardOutput.split(separator: "\n").filter { $0.hasPrefix("n") } == ["n127.0.0.1:\(port)"])
        let other = try RemoteHTTPServer(port: port, handler: echo)
        defer { other.stop() }
        await #expect(throws: (any Error).self) { try await other.start() }

        let url = try #require(URL(string: "http://127.0.0.1:\(port)/test"))
        var request = URLRequest(url: url, timeoutInterval: 3)
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(data == request.httpBody)
        server.stop()
        #expect(!server.isRunning)
        await #expect(throws: CancellationError.self) { try await server.start() }
    }

    @Test("direct TLS imports an ephemeral identity, verifies the password and serves a trusted local request")
    @available(macOS 15, *)
    func secureLoopback() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let key = root.appending(path: "test.key").path
        let cert = root.appending(path: "test.pem").path
        let bundle = root.appending(path: "test.p12")
        let runner = CommandRunner()
        let request = try await runner.run(executable: "/usr/bin/openssl", arguments: [
            "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1", "-sha256",
            "-subj", "/CN=localhost", "-addext", "subjectAltName=IP:127.0.0.1", "-keyout", key, "-out", cert
        ], timeout: 10)
        try #require(request.succeeded)
        let exported = try await runner.run(executable: "/usr/bin/openssl", arguments: [
            "pkcs12", "-export", "-inkey", key, "-in", cert, "-out", bundle.path, "-passout", "pass:fixture"
        ], timeout: 5)
        try #require(exported.succeeded)
        let data = try Data(contentsOf: bundle)
        #expect(throws: RemoteTLS.Failure.invalidIdentity) {
            try RemoteTLS.identity(pkcs12: data, passphrase: "incorrect")
        }
        #expect(throws: RemoteTLS.Failure.size) {
            try RemoteTLS.identity(pkcs12: Data(count: 128 * 1024 + 1), passphrase: "")
        }
        #expect(!RemoteCertificate.handle(input: Data(count: 256 * 1024 + 1)))
        let stub = root.appending(path: "runner")
        let script = #"""
        #!/bin/zsh
        [[ $# == 1 && "$1" == "--remote-tls" ]] || exit 1
        request="$(/bin/cat)"
        case "$request" in
            *'"create"'*'fixture'*) echo ok ;;
            *'"remove"'*) echo ok ;;
            *) exit 1 ;;
        esac
        """#
        try Data(script.utf8).write(to: stub)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stub.path)
        let certificate = RemoteCertificate(pkcs12: data, passphrase: "fixture")
        let id = UUID()
        try await certificate.save(id: id, runner: stub)
        try await RemoteCertificate.remove(id: id, runner: stub)
        let identity = try RemoteTLS.identity(pkcs12: data, passphrase: "fixture")
        let server = try RemoteHTTPServer(port: 0, identity: identity) { _ in
            RemoteHTTPResponse(status: 200, headers: [:], body: Data("ok".utf8))
        }
        defer { server.stop() }
        let port = try await server.start()
        let response = try await runner.run(executable: "/usr/bin/curl", arguments: [
            "-q", "-fsS", "--noproxy", "*", "--cacert", cert, "--max-time", "4", "https://127.0.0.1:\(port)/"
        ], timeout: 6)
        #expect(response.succeeded && response.standardOutput == "ok")
    }
}
