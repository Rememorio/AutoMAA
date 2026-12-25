import CryptoKit
import Foundation

extension PushProvider {
    public static let feishu = Self(
        id: "feishu", name: "飞书机器人", destination: "飞书群",
        instructions: "在飞书群设置中添加自定义机器人，复制 Webhook 地址。",
        guide: URL(string: "https://open.feishu.cn/document/client-docs/bot-v3/add-custom-bot?lang=zh-CN")!,
        fields: [
            Field(id: "address", title: "Webhook", prompt: "粘贴飞书机器人的 Webhook 地址"),
            Field(id: "secret", title: "签名密钥", prompt: "可选，已启用签名校验时填写")
        ]
    ) { values in
        FeishuChannel(credentials: try FeishuCredentials(values))
    }
}

struct FeishuCredentials: Sendable {
    let endpoint: URL
    let secret: String

    init(_ values: PushCredentials) throws {
        let address = (values["address"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        secret = (values["secret"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "https://open.feishu.cn/open-apis/bot/v2/hook/"
        let token = address.dropFirst(prefix.count)
        guard address.hasPrefix(prefix), (16...128).contains(token.utf8.count),
              token.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                  (97...122).contains($0) || $0 == 45 || $0 == 95 }),
              let url = URL(string: prefix + token) else { throw PushError.address }
        guard secret.utf8.count <= 256, secret.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw PushError.secret
        }
        endpoint = url
    }
}

struct FeishuChannel: NotificationChannel {
    let credentials: FeishuCredentials
    var configuration: @Sendable () -> URLSessionConfiguration = { .ephemeral }

    func request(for message: PushMessage, at date: Date) throws -> URLRequest {
        var request = URLRequest(url: credentials.endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        let template = switch message.tone {
        case .success: "green"
        case .info: "blue"
        case .warning: "orange"
        case .failure: "red"
        }
        var elements = Self.elements(for: message.body)
        elements.append(["tag": "hr"])
        elements.append(["tag": "note", "elements": [["tag": "plain_text", "content": message.footer]]])
        let card: [String: Any] = [
            "header": ["template": template, "title": ["tag": "plain_text", "content": "AutoMAA · " + message.title]],
            "elements": elements
        ]
        var payload: [String: Any] = ["msg_type": "interactive", "card": card]
        if !credentials.secret.isEmpty {
            let timestamp = String(Int(date.timeIntervalSince1970))
            let key = SymmetricKey(data: Data("\(timestamp)\n\(credentials.secret)".utf8))
            payload["timestamp"] = timestamp
            payload["sign"] = Data(HMAC<SHA256>.authenticationCode(for: Data(), using: key)).base64EncodedString()
        }
        let data = try JSONSerialization.data(withJSONObject: payload)
        guard data.count <= 20_000 else { throw PushError.rejected }
        request.httpBody = data
        return request
    }

    private static func elements(for body: PushMessage.Body) -> [[String: Any]] {
        switch body {
        case let .text(text):
            return [["tag": "div", "text": ["tag": "plain_text", "content": text]]]
        case let .report(report):
            var elements: [[String: Any]] = []
            var summary = report.details.map(literal)
            if !report.overview.isEmpty { summary.insert("**\(literal(report.overview))**", at: 0) }
            if !summary.isEmpty {
                elements.append(["tag": "markdown", "content": summary.joined(separator: "\n")])
            }
            for (index, account) in report.accounts.enumerated() {
                if !elements.isEmpty && (index == 0 || report.accounts.count <= 10) {
                    elements.append(["tag": "hr"])
                }
                elements.append(["tag": "markdown", "content": markdown(account, at: report.finishedAt)])
            }
            if report.omitted > 0 {
                elements.append(["tag": "markdown", "content": "另有 \(report.omitted) 个账号，详见运行记录。"])
            }
            return elements
        }
    }

    private static func markdown(_ account: RunReport.Account, at date: Date) -> String {
        var lines = ["**\(literal(account.server))**"]
        let battles = account.battles.map(literal).joined(separator: " · ")
        if !account.alerts.isEmpty {
            lines[0] += "　\(account.resolved)/\(account.total) 已处理"
            lines.append("<font color='red'>\(account.alerts.map(literal).joined(separator: " · "))</font>")
            if !battles.isEmpty { lines.append(battles) }
        } else if !battles.isEmpty {
            lines[0] += "　" + battles
        }
        if !account.drops.isEmpty {
            lines.append(account.drops.map { literal($0.summary) }.joined(separator: "　"))
        }
        if let sanity = account.sanity {
            let calendar = Calendar.current
            let day = calendar.isDate(sanity.fullAt, inSameDayAs: date) ? "" : "明天 "
            let time = PlanScheduleFormatter.time(hour: calendar.component(.hour, from: sanity.fullAt),
                                                  minute: calendar.component(.minute, from: sanity.fullAt))
            let full = sanity.fullAt <= date ? "已满" : "\(day)\(time) 回满"
            lines.append("⚡ **\(sanity.current) / \(sanity.maximum)**　\(full)")
        }
        if !account.tasks.isEmpty { lines.append("已完成 · " + account.tasks.map(literal).joined(separator: "、")) }
        if lines.count == 1 && account.battles.isEmpty { lines[0] += " · 完成" }
        return lines.joined(separator: "\n")
    }

    private static func literal(_ text: String) -> String {
        text.replacing("<", with: "＜").replacing(">", with: "＞")
            .replacing(/[\\\x60*_~\[\]]/) { "\\" + $0.0 }
    }

    func send(_ message: PushMessage) async throws {
        let request = try request(for: message, at: Date())
        let config = configuration()
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 9
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw PushError.response }
            try Self.validate(status: http.statusCode, body: data)
        } catch let error as PushError {
            throw error
        } catch let error as URLError where error.code == .timedOut {
            throw PushError.networkTimeout
        } catch {
            throw PushError.offline
        }
    }

    static func validate(status: Int, body: Data) throws {
        struct Reply: Decodable { let code: Int }
        guard status != 429 else { throw PushError.limited }
        guard (200...299).contains(status) else { throw PushError.rejected }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: body) else { throw PushError.response }
        switch reply.code {
        case 0: return
        case 19021: throw PushError.signature
        case 19022: throw PushError.ip
        case 19024: throw PushError.keyword
        case 11232: throw PushError.limited
        default: throw PushError.rejected
        }
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
