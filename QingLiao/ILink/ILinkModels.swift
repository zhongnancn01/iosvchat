import Foundation

struct ILinkCredentials: Codable, Sendable {
    var botToken: String
    var botID: String
    var baseURL: String
    var userID: String
}

struct ILinkQRCodeResponse: Decodable {
    var qrcode: String?
    var qrcode_img_content: String?
    var ret: Int?
    var errmsg: String?
}

struct ILinkQRStatusResponse: Decodable {
    var status: String?
    var bot_token: String?
    var ilink_bot_id: String?
    var baseurl: String?
    var ilink_user_id: String?
    var redirect_host: String?
}

struct ILinkCDNMedia: Codable, Sendable {
    var encrypt_query_param: String?
    var aes_key: String?
    var encrypt_type: Int?
    var full_url: String?
}

struct ILinkTextItem: Codable, Sendable { var text: String? }

struct ILinkImageItem: Codable, Sendable {
    var media: ILinkCDNMedia?
    var thumb_media: ILinkCDNMedia?
    var aeskey: String?
    var mid_size: Int?
    var thumb_width: Int?
    var thumb_height: Int?
}

struct ILinkVoiceItem: Codable, Sendable {
    var media: ILinkCDNMedia?
    var encode_type: Int?
    var sample_rate: Int?
    var playtime: Int?
    var text: String?
}

struct ILinkVideoItem: Codable, Sendable {
    var media: ILinkCDNMedia?
    var thumb_media: ILinkCDNMedia?
    var video_size: Int?
    var play_length: Int?
}

struct ILinkFileItem: Codable, Sendable {
    var media: ILinkCDNMedia?
    var file_name: String?
    var len: String?
}

struct ILinkMessageItem: Codable, Sendable {
    var type: Int?
    var msg_id: String?
    var text_item: ILinkTextItem?
    var image_item: ILinkImageItem?
    var voice_item: ILinkVoiceItem?
    var file_item: ILinkFileItem?
    var video_item: ILinkVideoItem?
}

struct ILinkMessage: Decodable, Sendable {
    var seq: Int?
    var message_id: Int64?
    var from_user_id: String?
    var to_user_id: String?
    var client_id: String?
    var create_time_ms: Int64?
    var session_id: String?
    var group_id: String?
    var message_type: Int?
    var message_state: Int?
    var item_list: [ILinkMessageItem]?
    var context_token: String?
}

struct ILinkUpdatesResponse: Decodable {
    var ret: Int?
    var errcode: Int?
    var errmsg: String?
    var msgs: [ILinkMessage]?
    var get_updates_buf: String?
    var longpolling_timeout_ms: Int?
}

struct ILinkRetResponse: Decodable {
    var ret: Int?
    var errcode: Int?
    var errmsg: String?
}

struct ILinkUploadURLResponse: Decodable {
    var ret: Int?
    var errmsg: String?
    var upload_param: String?
    var upload_full_url: String?
}

extension ILinkCDNMedia {
    /// 解析 aes_key：base64(16 字节) 或 base64(32 位 hex 文本) 两种都见过。
    var keyHex: String? {
        guard let s = aes_key, let raw = Data(base64Encoded: s) else { return nil }
        if raw.count == 16 { return raw.hexString }
        if raw.count == 32, let text = String(data: raw, encoding: .ascii), Data(hex: text)?.count == 16 {
            return text.lowercased()
        }
        return nil
    }

    func ref(preferKeyHex: String? = nil, encodeType: Int? = nil) -> MediaRef? {
        guard let q = encrypt_query_param, !q.isEmpty else { return nil }
        let key = preferKeyHex.flatMap { Data(hex: $0)?.count == 16 ? $0 : nil } ?? keyHex
        return .ilink(ILinkMediaRef(encryptQueryParam: q, aesKeyHex: key, fullURL: full_url?.nonEmpty, encodeType: encodeType))
    }
}
