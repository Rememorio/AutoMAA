import Foundation
import Testing
@testable import AutoMAAKit

@Suite("Feishu notifications")
struct FeishuTests {
    private let address = "https://open.feishu.cn/open-apis/bot/v2/hook/00000000-0000-0000-0000-000000000000"

    @Test("only canonical Feishu bot addresses are accepted")
    func credentials() throws {
        for invalid in ["", "http" + address.dropFirst(5), address + "?leak", address + "#other", address + "/more",
                        address.replacingOccurrences(of: ".cn/", with: ".cn.invalid/"),
                        address.replacingOccurrences(of: ".cn/", with: ".cn@invalid/"), address + "%0a"] {
            #expect(throws: PushError.address) { try FeishuCredentials(["address": invalid]) }
        }
        #expect(throws: PushError.secret) {
            try FeishuCredentials(["address": address, "secret": "bad key"])
        }
    }

    @Test("signed and unsigned interactive cards use a bounded payload, no credentials in body")
    func signing() throws {
        let date = Date(timeIntervalSince1970: 1_599_360_473)
        for secret in ["", "fixture-secret"] {
            let credentials = try FeishuCredentials(["address": "  \(address)\n", "secret": secret])
            let channel = FeishuChannel(credentials: credentials)
            let request = try channel.request(for: .test, at: date)
            #expect(request.url?.absoluteString == address)
            #expect(request.httpMethod == "POST")
            let data = try #require(request.httpBody)
            let raw = String(decoding: data, as: UTF8.self)
            #expect(!raw.contains("fixture-secret"))
            #expect(!raw.contains("00000000-"))
            let payload = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(payload["msg_type"] as? String == "interactive")
            let card = try #require(payload["card"] as? [String: Any])
            #expect((card["elements"] as? [Any])?.count == 3)
            if secret.isEmpty {
                #expect(payload["timestamp"] == nil)
                #expect(payload["sign"] == nil)
            } else {
                #expect(payload["timestamp"] as? String == "1599360473")
                #expect(payload["sign"] as? String == "HIcEaU1WCovPqjRiRKRolPDXnB9tveoDAg/OMhGINHc=")
            }
            let large = PushMessage(tone: .success, title: "", body: .text(String(repeating: "测", count: 9_000)), footer: "")
            #expect(throws: PushError.rejected) { try channel.request(for: large, at: date) }
        }
    }

    @Test("HTTP success alone does not count as a Feishu receipt")
    func receipt() throws {
        for (code, failure) in [(19021, PushError.signature), (19024, .keyword), (19022, .ip), (11232, .limited), (999, .rejected)] {
            #expect(throws: failure) {
                try FeishuChannel.validate(status: 200, body: Data("{\"code\":\(code)}".utf8))
            }
        }
        #expect(throws: PushError.response) { try FeishuChannel.validate(status: 200, body: Data("{}".utf8)) }
        #expect(throws: PushError.rejected) { try FeishuChannel.validate(status: 307, body: Data()) }
        #expect(throws: PushError.limited) { try FeishuChannel.validate(status: 429, body: Data()) }
        try FeishuChannel.validate(status: 200, body: Data(#"{"code":0}"#.utf8))
    }

    @Test("only an unfinished Keychain operation identifies a Runner timeout as a Keychain timeout")
    func runnerTimeout() throws {
        for (diagnostics, failure) in [
            ("", PushError.timeout),
            ("push:keychain:begin\nsystem diagnostic", .keychainTimeout),
            ("push:keychain:begin\npush:keychain:end", .timeout),
            ("other push:keychain:begin", .timeout)
        ] {
            let result = CommandResult(exitCode: 15, standardOutput: "", standardError: diagnostics, timedOut: true)
            #expect(throws: failure) { try PushService.validate(result) }
        }
        let denied = CommandResult(exitCode: 1, standardOutput: "keychain",
                                   standardError: "push:keychain:begin\npush:keychain:end", timedOut: false)
        #expect(throws: PushError.keychain) { try PushService.validate(denied) }
    }

    @Test("a URL session timeout is reported separately from a Runner timeout")
    func networkTimeout() async throws {
        let channel = FeishuChannel(credentials: try FeishuCredentials(["address": address])) {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [TimeoutStub.self]
            return config
        }
        await #expect(throws: PushError.networkTimeout) { try await channel.send(.test) }
    }

    @Test("authorization and delivery each read the same saved key, and only delivery uses the network")
    func draftTest() async throws {
        let provider = PushProvider(id: "mock", name: "", destination: "", instructions: "",
                                    guide: PushProvider.feishu.guide, fields: []) { values in
            FeishuChannel(credentials: try FeishuCredentials(values), configuration: {
                let config = URLSessionConfiguration.ephemeral
                config.protocolClasses = [FeishuStub.self]
                return config
            })
        }
        let id = UUID()
        let authorize = PushCommand.authorize(id)
        let send = PushCommand.send(id, .test)
        #expect(authorize.timeout >= 120)
        #expect(send.timeout == 12)
        for (command, interactive, secret, expected) in [(authorize, true, "", nil as PushError?),
                                                        (send, false, "fixture", nil), (send, false, "", .signature)] {
            let request = PushRequest(provider: provider.id, command: command)
            let input = try JSONEncoder().encode(request)
            var reads = 0
            let result = await PushService.handle(input: input, providers: [provider]) { channel, key, canPrompt in
                reads += 1
                #expect(canPrompt == interactive)
                #expect(channel.id == provider.id && key == id)
                return ["address": address, "secret": secret]
            }
            #expect(reads == 1)
            #expect(result == expected)
            #expect(await PushService.handle(input: input) == .unavailable)
        }
        let input = try JSONEncoder().encode(PushRequest(provider: provider.id, command: send))
        let denied = await PushService.handle(input: input, providers: [provider]) { _, _, _ in throw PushError.authorization }
        #expect(denied == .authorization)
        #expect(await PushService.handle(input: Data()) == .unavailable)
        #expect(await PushService.handle(input: Data(count: 16_385)) == .unavailable)
    }
}

private final class TimeoutStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.timedOut)) }
    override func stopLoading() {}
}

private final class FeishuStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream, body.isEmpty {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                body.append(buffer, count: count)
            }
        }
        let text = String(decoding: body, as: UTF8.self)
        let code = text.contains("\"sign\"") && text.contains("推送测试") ? 0 : 19021
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{\"code\":\(code)}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
