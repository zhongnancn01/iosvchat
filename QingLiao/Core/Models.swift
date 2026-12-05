import Foundation

/// 两种连接方式。
enum BackendKind: String, Codable, CaseIterable, Identifiable, Sendable {
    /// 微信网页版协议（wx.qq.com / UOS 桌面模式）：能收发好友和群聊
    case web
    /// 官方 iLink Bot（ClawBot）接口：风险低，但只能收发「发给 ClawBot 的消息」
    case ilink

    var id: String { rawValue }

    var title: String {
        switch self {
        case .web: "网页版协议"
        case .ilink: "iLink Bot"
        }
    }

    var subtitle: String {
        switch self {
        case .web: "可以和好友、群聊收发消息"
        case .ilink: "腾讯官方 Bot 接口，只能收发发给 ClawBot 的消息"
        }
    }
}

enum WebMediaKind: String, Codable, Sendable {
    case image, thumb, voice, video
}

/// iLink CDN 上一份加密文件的引用。
struct ILinkMediaRef: Hashable, Codable, Sendable {
    var encryptQueryParam: String
    /// 16 字节 AES key，32 位十六进制；为空表示 CDN 返回的就是明文
    var aesKeyHex: String?
    var fullURL: String?
    /// 语音编码，6 = SILK
    var encodeType: Int?
}

/// 一份媒体（图片、语音、视频、头像）的来源。
enum MediaRef: Hashable, Codable, Sendable {
    case webMessage(msgID: String, kind: WebMediaKind)
    /// 网页版的相对路径，例如头像 /cgi-bin/mmwebwx-bin/webwxgeticon?...
    case webPath(String)
    case ilink(ILinkMediaRef)
    /// 本地发送的媒体，已经存进缓存，按 key 读取
    case local(key: String)

    var cacheKey: String {
        switch self {
        case let .webMessage(id, kind): "web-\(kind.rawValue)-\(id)"
        case let .webPath(path): "webpath-\(path.removingQueryItem("skey").stableHash)"
        case let .ilink(ref): "ilink-\(ref.encryptQueryParam.stableHash)"
        case let .local(key): key
        }
    }

    /// 头像带 skey，skey 会变；换了 skey 也应命中缓存。
    var isAvatar: Bool {
        if case let .webPath(p) = self { return p.contains("webwxgeticon") || p.contains("webwxgetheadimg") }
        return false
    }
}

enum MessageBody: Hashable, Codable, Sendable {
    case text(String)
    case image(MediaRef, thumb: MediaRef?, width: Int?, height: Int?)
    case voice(MediaRef?, durationMs: Int, transcript: String?, playable: Bool)
    case video(MediaRef, thumb: MediaRef?, durationMs: Int)
    case system(String)
    case unsupported(String)

    var preview: String {
        switch self {
        case let .text(t): t
        case .image: "[图片]"
        case let .voice(_, ms, _, _): "[语音] \(max(1, ms / 1000))\""
        case .video: "[视频]"
        case let .system(t): t
        case let .unsupported(t): t
        }
    }
}

enum SendState: String, Codable, Sendable {
    case sent, sending, failed
}

struct ChatMessage: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var conversationID: String
    var senderID: String
    var senderName: String?
    var isOutgoing: Bool
    var date: Date
    var body: MessageBody
    var state: SendState = .sent
}

struct ChatContact: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var nickName: String
    var remark: String?
    var avatar: MediaRef?
    var isGroup: Bool
    /// 群成员：userName -> 显示名
    var members: [String: String]? = nil

    var displayName: String {
        if let remark, !remark.isEmpty { return remark }
        if !nickName.isEmpty { return nickName }
        return isGroup ? "群聊" : "微信用户"
    }
}

struct Conversation: Identifiable, Hashable, Codable, Sendable {
    var id: String
    var title: String
    var isGroup: Bool
    var avatar: MediaRef?
    var lastPreview: String = ""
    var lastDate: Date = .distantPast
    var unread: Int = 0
    var pinnedOrder: Int? = nil
}

struct SelfProfile: Codable, Hashable, Sendable {
    var id: String
    var name: String
    var avatar: MediaRef?
}

/// 后端推给界面的事件。
enum BackendEvent: Sendable {
    /// 需要扫码；content 是二维码要编码的文字（通常是 URL）
    case loginQRCode(content: String, openableURL: URL?)
    /// 已扫码，等待手机确认
    case loginScanned(avatar: Data?)
    /// 正在等待手机上确认（免扫码登录）
    case loginWaitingConfirm
    case loginProgress(String)
    case loggedIn(SelfProfile)
    case contacts([ChatContact])
    /// 网页版初始化时的最近会话顺序
    case recentChats([String])
    case messages([ChatMessage])
    case loggedOut(reason: String)
    case error(String)
}

struct BackendError: LocalizedError, Sendable {
    var message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

extension String {
    /// 跨启动稳定的哈希（FNV-1a 64），用作缓存文件名。
    var stableHash: String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100_0000_01b3
        }
        return String(hash, radix: 16)
    }

    var nonEmpty: String? { isEmpty ? nil : self }

    /// 去掉 URL 查询串里的某一项（不做解码，原样处理）。
    func removingQueryItem(_ name: String) -> String {
        guard let q = firstIndex(of: "?") else { return self }
        let head = self[..<q]
        let items = self[index(after: q)...]
            .split(separator: "&", omittingEmptySubsequences: true)
            .filter { !$0.hasPrefix("\(name)=") }
        return items.isEmpty ? String(head) : head + "?" + items.joined(separator: "&")
    }
}
