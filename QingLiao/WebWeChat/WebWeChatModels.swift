import Foundation

/// 网页版登录后得到的会话凭据。
struct WebCredentials: Codable, Sendable {
    /// wx.qq.com / wx2.qq.com / wx8.qq.com 等，登录跳转决定
    var host: String
    var uin: String
    var sid: String
    var skey: String
    /// 原样保存（本身已是 URL 编码后的形式）
    var passTicket: String
    var deviceID: String
    var selfUserName: String = ""
    var selfNickName: String = ""
    var selfHeadImg: String = ""

    var baseRequest: [String: Any] {
        ["Uin": Int(uin) ?? 0, "Sid": sid, "Skey": skey, "DeviceID": deviceID]
    }

    static func newDeviceID() -> String {
        "e" + (0 ..< 15).map { _ in String(Int.random(in: 0 ... 9)) }.joined()
    }
}

struct WebBaseResponse: Decodable {
    var Ret: Int?
    var ErrMsg: String?
}

struct WebSyncKey: Codable, Sendable {
    struct Item: Codable, Sendable {
        var Key: Int
        var Val: Int
    }

    var Count: Int
    var List: [Item]

    var joined: String { List.map { "\($0.Key)_\($0.Val)" }.joined(separator: "|") }
    var json: [String: Any] { ["Count": Count, "List": List.map { ["Key": $0.Key, "Val": $0.Val] }] }
}

struct WebMember: Decodable, Sendable {
    var UserName: String
    var NickName: String?
    var DisplayName: String?
}

struct WebContact: Decodable, Sendable {
    var UserName: String
    var NickName: String?
    var RemarkName: String?
    var HeadImgUrl: String?
    var ContactFlag: Int?
    var VerifyFlag: Int?
    var MemberCount: Int?
    var MemberList: [WebMember]?
    var EncryChatRoomId: String?

    var isGroup: Bool { UserName.hasPrefix("@@") }
    /// 公众号、服务号
    var isOfficial: Bool { ((VerifyFlag ?? 0) & 8) != 0 }

    static let specialUsers: Set<String> = [
        "newsapp", "fmessage", "filehelper", "weibo", "qqmail", "tmessage", "qmessage", "qqsync",
        "floatbottle", "lbsapp", "shakeapp", "medianote", "qqfriend", "readerapp", "blogapp",
        "facebookapp", "masssendapp", "meishiapp", "feedsapp", "voip", "blogappweixin", "weixin",
        "brandsessionholder", "weixinreminder", "officialaccounts", "notification_messages",
        "wxitil", "userexperience_alarm",
    ]

    var isSpecial: Bool { WebContact.specialUsers.contains(UserName) }

    func toContact() -> ChatContact {
        var members: [String: String]?
        if isGroup, let list = MemberList, !list.isEmpty {
            members = Dictionary(list.map { m in
                (m.UserName, (m.DisplayName?.nonEmpty ?? m.NickName?.nonEmpty ?? "").webTextCleaned)
            }, uniquingKeysWith: { a, _ in a })
        }
        return ChatContact(
            id: UserName,
            nickName: (NickName ?? "").webTextCleaned,
            remark: RemarkName?.webTextCleaned.nonEmpty,
            avatar: HeadImgUrl?.nonEmpty.map { .webPath($0) },
            isGroup: isGroup,
            members: members
        )
    }
}

struct WebInitResponse: Decodable {
    var BaseResponse: WebBaseResponse
    var User: WebContact?
    var ContactList: [WebContact]?
    var SyncKey: WebSyncKey?
    var SKey: String?
    var ChatSet: String?
}

struct WebContactListResponse: Decodable {
    var BaseResponse: WebBaseResponse
    var MemberList: [WebContact]?
    var Seq: Int?
}

struct WebBatchContactResponse: Decodable {
    var BaseResponse: WebBaseResponse
    var ContactList: [WebContact]?
}

struct WebMessage: Decodable, Sendable {
    var MsgId: String
    var FromUserName: String
    var ToUserName: String
    var MsgType: Int
    var Content: String?
    var CreateTime: Int?
    var VoiceLength: Int?
    var PlayLength: Int?
    var ImgWidth: Int?
    var ImgHeight: Int?
    var FileName: String?
    var AppMsgType: Int?
    var StatusNotifyCode: Int?
    var StatusNotifyUserName: String?
}

struct WebSyncResponse: Decodable {
    var BaseResponse: WebBaseResponse
    var AddMsgList: [WebMessage]?
    var ModContactList: [WebContact]?
    var DelContactList: [WebContact]?
    var SyncKey: WebSyncKey?
    var SyncCheckKey: WebSyncKey?
    var SKey: String?
}

struct WebSendResponse: Decodable {
    var BaseResponse: WebBaseResponse
    var MsgID: String?
    var LocalID: String?
}

struct WebUploadResponse: Decodable {
    var BaseResponse: WebBaseResponse
    var MediaId: String?
}

struct WebPushLoginResponse: Decodable {
    var ret: String?
    var msg: String?
    var uuid: String?
}

// MARK: - 文本清洗

extension String {
    /// 网页版的昵称和消息里有 HTML 实体、<span class="emoji emoji1f604"></span>、<br/>。
    var webTextCleaned: String {
        var s = self
        if s.contains("<span class=\"emoji") {
            s = s.replacingEmojiSpans()
        }
        s = s.replacingOccurrences(of: "<br/>", with: "\n")
            .replacingOccurrences(of: "<br>", with: "\n")
        return s.htmlUnescaped
    }

    var htmlUnescaped: String {
        guard contains("&") else { return self }
        var s = self
        let table = ["&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&nbsp;": " "]
        for (k, v) in table { s = s.replacingOccurrences(of: k, with: v) }
        // 数字实体 &#1234; / &#x1F604;
        if s.contains("&#"), let re = try? NSRegularExpression(pattern: "&#(x?)([0-9a-fA-F]+);") {
            let ns = s as NSString
            var result = ""
            var last = 0
            for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                let isHex = m.range(at: 1).length > 0
                let num = ns.substring(with: m.range(at: 2))
                if let v = UInt32(num, radix: isHex ? 16 : 10), let scalar = Unicode.Scalar(v) {
                    result.unicodeScalars.append(scalar)
                } else {
                    result += ns.substring(with: m.range)
                }
                last = m.range.location + m.range.length
            }
            result += ns.substring(from: last)
            s = result
        }
        return s.replacingOccurrences(of: "&amp;", with: "&")
    }

    private func replacingEmojiSpans() -> String {
        guard let re = try? NSRegularExpression(pattern: "<span class=\"emoji emoji([0-9a-fA-F]+)\"></span>") else { return self }
        let ns = self as NSString
        var result = ""
        var last = 0
        for m in re.matches(in: self, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let code = ns.substring(with: m.range(at: 1))
            // 有的码是两个码点拼在一起，例如 1f1e81f1f3（国旗）
            var scalars: [Unicode.Scalar] = []
            if code.count > 5, code.count % 5 == 0 || code.count == 10 {
                var idx = code.startIndex
                while idx < code.endIndex {
                    let end = code.index(idx, offsetBy: 5, limitedBy: code.endIndex) ?? code.endIndex
                    if let v = UInt32(code[idx ..< end], radix: 16), let sc = Unicode.Scalar(v) { scalars.append(sc) }
                    idx = end
                }
            } else if let v = UInt32(code, radix: 16), let sc = Unicode.Scalar(v) {
                scalars.append(sc)
            }
            var piece = ""
            piece.unicodeScalars.append(contentsOf: scalars)
            result += piece
            last = m.range.location + m.range.length
        }
        result += ns.substring(from: last)
        return result
    }
}
