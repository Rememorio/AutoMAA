import Foundation

public typealias PushCredentials = [String: String]

public struct PushProvider: Identifiable, Sendable {
    public static let all: [Self] = [.feishu]

    public struct Field: Identifiable, Sendable {
        public let id: String
        public let title: String
        public let prompt: String
    }

    public let id: String
    public let name: String
    public let destination: String
    public let instructions: String
    public let guide: URL
    public let fields: [Field]
    let makeChannel: @Sendable (PushCredentials) throws -> any NotificationChannel
}

protocol NotificationChannel: Sendable {
    func send(_ message: PushMessage) async throws
}

public struct PushSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var events: Set<PushEvent>
    public let credentialID: UUID

    public init(enabled: Bool = true, events: Set<PushEvent> = PushEvent.defaults,
                credentialID: UUID = UUID()) {
        self.enabled = enabled
        self.events = events
        self.credentialID = credentialID
    }
}

public enum PushError: String, Error, Codable, Sendable {
    case address, secret, keychain, authorization, keychainTimeout, unavailable, offline, timeout, networkTimeout
    case signature, keyword, ip, limited, rejected, response

    public var message: String {
        switch self {
        case .address: "请粘贴机器人的完整 Webhook 地址。"
        case .secret: "签名密钥格式有误，请重新复制。"
        case .keychain: "无法访问钥匙串，请解锁后重试或重新填写机器人凭据。"
        case .authorization: "后台无法读取凭据。请解锁 Mac，重新测试并为 AutoMAARunner 选择“始终允许”。"
        case .keychainTimeout: "访问钥匙串超时，请解锁 Mac，检查钥匙串授权后重试。"
        case .unavailable: "后台推送工具不可用，请检查应用是否完整。"
        case .offline: "无法连接推送服务，请检查网络。"
        case .timeout: "推送处理超时，未能确认对方是否收到消息。"
        case .networkTimeout: "网络请求超时，请先在群聊中确认消息是否送达。"
        case .signature: "签名校验失败，请检查密钥和 Mac 系统时间。"
        case .keyword: "关键词不匹配，请在机器人安全设置中添加 AutoMAA。"
        case .ip: "推送服务拒绝了当前 IP，请检查机器人白名单。"
        case .limited: "发送过于频繁，请稍后重试。"
        case .rejected: "推送服务拒绝了消息，请检查机器人地址和安全设置。"
        case .response: "未能确认对方是否收到消息，请在群聊中核对。"
        }
    }
}
