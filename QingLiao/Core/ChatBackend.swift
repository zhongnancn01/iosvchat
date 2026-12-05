import Foundation

/// 一个可以登录、收发消息的连接。两个实现：WebWeChatClient、ILinkClient。
protocol ChatBackend: AnyObject, Sendable {
    var kind: BackendKind { get }
    /// 事件流，只有 ChatStore 一个消费者。
    var events: AsyncStream<BackendEvent> { get }

    /// 开始登录：能用保存的会话就直接恢复，否则出二维码。登录后自动开始收消息。
    func start() async
    /// 停止收消息（不登出）。
    func stop() async
    /// 登出并清掉保存的会话。
    func logout() async

    func sendText(_ text: String, to conversationID: String) async throws
    func sendMedia(_ data: Data, fileName: String, isVideo: Bool, to conversationID: String) async throws
    func loadMedia(_ ref: MediaRef) async throws -> Data
}

enum MediaMime {
    static func of(fileName: String) -> String {
        switch (fileName as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg": "image/jpeg"
        case "png": "image/png"
        case "gif": "image/gif"
        case "heic": "image/heic"
        case "mp4": "video/mp4"
        case "mov": "video/quicktime"
        case "m4v": "video/x-m4v"
        default: "application/octet-stream"
        }
    }
}

enum ClientID {
    /// 网页版风格的消息 ID：毫秒时间戳 + 4 位随机数
    static func webStyle() -> String {
        let ms = Int64(Date().timeIntervalSince1970 * 1000)
        return "\(ms)\(String(format: "%04d", Int.random(in: 0 ..< 10000)))"
    }
}
