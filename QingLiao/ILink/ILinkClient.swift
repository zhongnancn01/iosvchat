import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 腾讯官方 iLink Bot（微信 ClawBot）接口客户端。
///
/// 这是官方开放给个人号的 Bot 接口，账号风险最低。但它的身份是一个 Bot：
/// 只能收到「别人发给你的 ClawBot」的消息并回复，不能读写你和好友、群的原有聊天。
/// 协议参考 github.com/Tencent/openclaw-weixin 的 docs/protocol.md。
actor ILinkClient: ChatBackend {
    nonisolated let kind: BackendKind = .ilink
    nonisolated let events: AsyncStream<BackendEvent>
    private nonisolated let continuation: AsyncStream<BackendEvent>.Continuation

    static let defaultBase = "https://ilinkai.weixin.qq.com"
    static let cdnBase = "https://novac2c.cdn.weixin.qq.com/c2c"
    /// 跟官方插件对齐的版本号；服务端按 channel_version 判断客户端是否受支持
    static let channelVersion = "2.4.8"
    static var clientVersionHeader: String {
        let parts = channelVersion.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 3 else { return "1" }
        return String(parts[0] << 16 | parts[1] << 8 | parts[2])
    }

    private let http = HTTP(userAgent: "QingLiao/1.0")
    private var cred: ILinkCredentials?
    private var cursor: String
    /// 每个会话最近一次入站消息的 context_token；回复必须带上
    private var contextTokens: [String: String]
    private var runTask: Task<Void, Never>?
    private var seen: Set<String> = []

    private static let credKey = "ilink.credentials"
    private static let cursorKey = "ilink.cursor"
    private static let tokensFile = "ilink-context-tokens.json"

    init() {
        let (stream, cont) = AsyncStream.makeStream(of: BackendEvent.self, bufferingPolicy: .unbounded)
        events = stream
        continuation = cont
        cursor = UserDefaults.standard.string(forKey: Self.cursorKey) ?? ""
        contextTokens = FileStore.load([String: String].self, name: Self.tokensFile) ?? [:]
    }

    private func emit(_ e: BackendEvent) { continuation.yield(e) }

    // MARK: - 请求头

    private func headers(auth: Bool) -> [String: String] {
        var h: [String: String] = [
            "AuthorizationType": "ilink_bot_token",
            "X-WECHAT-UIN": Data(String(UInt32.random(in: .min ... .max)).utf8).base64EncodedString(),
            "iLink-App-Id": "bot",
            "iLink-App-ClientVersion": Self.clientVersionHeader,
        ]
        if auth, let t = cred?.botToken { h["Authorization"] = "Bearer \(t)" }
        return h
    }

    private var baseInfo: [String: Any] { ["channel_version": Self.channelVersion, "bot_agent": "OpenClaw"] }

    private var apiBase: String { cred?.baseURL.nonEmpty ?? Self.defaultBase }

    private func post<T: Decodable>(_ path: String, _ body: [String: Any], as: T.Type, timeout: TimeInterval = 20) async throws -> T {
        var body = body
        body["base_info"] = baseInfo
        let url = URL(string: apiBase + "/ilink/bot/" + path)!
        let r = try await http.postJSON(url, json: body, headers: headers(auth: true), timeout: timeout)
        guard (200 ..< 300).contains(r.status) else { throw BackendError("iLink 请求失败（HTTP \(r.status)）") }
        if r.data.isEmpty, let empty = try? JSONDecoder().decode(T.self, from: Data("{}".utf8)) { return empty }
        return try JSONDecoder().decode(T.self, from: r.data)
    }

    // MARK: - 生命周期

    func start() async {
        runTask?.cancel()
        runTask = Task { await self.run() }
    }

    func stop() async {
        runTask?.cancel()
        runTask = nil
    }

    func logout() async {
        runTask?.cancel()
        runTask = nil
        cred = nil
        cursor = ""
        contextTokens = [:]
        SecureStore.set(nil, for: Self.credKey)
        UserDefaults.standard.removeObject(forKey: Self.cursorKey)
        FileStore.remove(name: Self.tokensFile)
    }

    private func run() async {
        if let saved = SecureStore.getCodable(ILinkCredentials.self, Self.credKey) {
            cred = saved
        } else {
            var refreshes = 0
            while !Task.isCancelled, cred == nil {
                do {
                    if try await qrLogin() { break }
                    refreshes += 1
                    if refreshes > 3 {
                        emit(.loggedOut(reason: "二维码多次过期，请重试"))
                        return
                    }
                } catch {
                    if Task.isCancelled { return }
                    emit(.error(error.localizedDescription))
                    try? await Task.sleep(for: .seconds(3))
                }
            }
        }
        guard let c = cred, !Task.isCancelled else { return }
        emit(.loggedIn(SelfProfile(id: c.botID, name: "ClawBot", avatar: nil)))
        await pollLoop()
    }

    // MARK: - 扫码登录

    /// 返回 true = 登录成功；false = 二维码过期
    private func qrLogin() async throws -> Bool {
        let qrURL = URL(string: Self.defaultBase + "/ilink/bot/get_bot_qrcode?bot_type=3")!
        var qr: ILinkQRCodeResponse
        do {
            let r = try await http.postJSON(qrURL, json: ["local_token_list": [String]()], headers: headers(auth: false))
            qr = try JSONDecoder().decode(ILinkQRCodeResponse.self, from: r.data)
        } catch {
            // 早期版本是 GET
            let r = try await http.get(qrURL, headers: headers(auth: false))
            qr = try JSONDecoder().decode(ILinkQRCodeResponse.self, from: r.data)
        }
        guard let code = qr.qrcode, let content = qr.qrcode_img_content else {
            throw BackendError(qr.errmsg ?? "获取二维码失败")
        }
        emit(.loginQRCode(content: content, openableURL: URL(string: content)))

        var host = Self.defaultBase
        while !Task.isCancelled {
            let url = URL(string: host + "/ilink/bot/get_qrcode_status?qrcode=\(code.urlQueryEncoded)")!
            let appHeaders = ["iLink-App-Id": "bot", "iLink-App-ClientVersion": Self.clientVersionHeader]
            guard let r = try? await http.get(url, headers: appHeaders, timeout: 40),
                  let s = try? JSONDecoder().decode(ILinkQRStatusResponse.self, from: r.data) else {
                try? await Task.sleep(for: .seconds(1))
                continue
            }
            let status = s.status ?? "wait"
            switch status {
            case "wait":
                continue
            case "scaned":
                emit(.loginScanned(avatar: nil))
            case "scaned_but_redirect":
                if let h = s.redirect_host?.nonEmpty { host = "https://" + h }
            case "confirmed":
                guard let token = s.bot_token, let bot = s.ilink_bot_id else { throw BackendError("登录信息不完整") }
                let c = ILinkCredentials(botToken: token, botID: bot, baseURL: s.baseurl?.nonEmpty ?? Self.defaultBase,
                                         userID: s.ilink_user_id ?? "")
                cred = c
                SecureStore.setCodable(c, for: Self.credKey)
                return true
            case "expired":
                return false
            case "binded_redirect":
                throw BackendError("这个微信已经绑定过 ClawBot，请先在微信里解绑后再扫码")
            case "verify_code_blocked":
                throw BackendError("验证码错误次数过多，请稍后再试")
            default:
                if status.contains("need_verifycode") {
                    throw BackendError("需要在手机上输入验证码，暂不支持，请稍后重试")
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        return false
    }

    // MARK: - 收消息

    private func pollLoop() async {
        var failures = 0
        var timeout: TimeInterval = 40
        while !Task.isCancelled {
            do {
                let resp = try await post("getupdates", ["get_updates_buf": cursor], as: ILinkUpdatesResponse.self,
                                          timeout: timeout)
                if resp.ret == -14 || resp.errcode == -14 {
                    await logout()
                    emit(.loggedOut(reason: "iLink 会话已过期，请重新扫码"))
                    return
                }
                if let r = resp.ret, r != 0 { throw BackendError(resp.errmsg ?? "getupdates 失败（\(r)）") }
                failures = 0
                if let ms = resp.longpolling_timeout_ms { timeout = TimeInterval(ms) / 1000 + 10 }
                handle(resp.msgs ?? [])
                if let buf = resp.get_updates_buf, !buf.isEmpty, buf != cursor {
                    cursor = buf
                    UserDefaults.standard.set(buf, forKey: Self.cursorKey)
                }
            } catch {
                if Task.isCancelled { return }
                failures += 1
                try? await Task.sleep(for: .seconds(min(30.0, pow(2.0, Double(min(failures, 5))))))
            }
        }
    }

    private func handle(_ msgs: [ILinkMessage]) {
        guard let c = cred else { return }
        var out: [ChatMessage] = []
        var contacts: [ChatContact] = []
        var tokensChanged = false
        for m in msgs {
            // Bot 自己发出的消息也会出现在 getupdates 里，跳过（本地已经显示）
            if m.message_type == 2 || m.from_user_id == c.botID { continue }
            guard let from = m.from_user_id, !from.isEmpty else { continue }
            let conv = m.group_id?.nonEmpty ?? from
            if let token = m.context_token, !token.isEmpty, contextTokens[conv] != token {
                contextTokens[conv] = token
                tokensChanged = true
            }
            let baseID = m.message_id.map(String.init) ?? m.client_id ?? UUID().uuidString
            guard !seen.contains(baseID) else { continue }
            seen.insert(baseID)
            let date = m.create_time_ms.map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) } ?? Date()
            contacts.append(ChatContact(id: conv, nickName: Self.shortName(conv, group: m.group_id != nil),
                                        isGroup: m.group_id?.isEmpty == false))
            for (i, item) in (m.item_list ?? []).enumerated() {
                guard let body = convert(item) else { continue }
                out.append(ChatMessage(id: "\(baseID)-\(i)", conversationID: conv, senderID: from,
                                       senderName: m.group_id != nil ? Self.shortName(from, group: false) : nil,
                                       isOutgoing: false, date: date, body: body))
            }
        }
        if tokensChanged { FileStore.save(contextTokens, name: Self.tokensFile) }
        if !contacts.isEmpty { emit(.contacts(contacts)) }
        if !out.isEmpty { emit(.messages(out)) }
    }

    /// iLink 不给昵称，只有 xxx@im.wechat 这样的 ID
    static func shortName(_ id: String, group: Bool) -> String {
        let head = id.split(separator: "@").first.map(String.init) ?? id
        return (group ? "群聊 " : "微信用户 ") + String(head.suffix(6))
    }

    private func convert(_ item: ILinkMessageItem) -> MessageBody? {
        switch item.type {
        case 1:
            return item.text_item?.text.map { .text($0) }
        case 2:
            guard let img = item.image_item, let ref = img.media?.ref(preferKeyHex: img.aeskey) else { return nil }
            return .image(ref, thumb: img.thumb_media?.ref(preferKeyHex: img.aeskey), width: img.thumb_width, height: img.thumb_height)
        case 3:
            let v = item.voice_item
            let enc = v?.encode_type
            // 7 = mp3 能直接播；SILK(6) 等 iOS 无法直接解码，只显示转写
            let playable = enc == 7
            return .voice(v?.media?.ref(encodeType: enc), durationMs: v?.playtime ?? 0,
                          transcript: v?.text?.nonEmpty, playable: playable)
        case 4:
            return .unsupported("[文件] \(item.file_item?.file_name ?? "")")
        case 5:
            guard let v = item.video_item, let ref = v.media?.ref() else { return nil }
            return .video(ref, thumb: v.thumb_media?.ref(), durationMs: v.play_length ?? 0)
        default:
            return nil
        }
    }

    // MARK: - 发消息

    private func sendItems(_ items: [[String: Any]], to conv: String) async throws {
        guard let token = contextTokens[conv] else {
            throw BackendError("iLink 只能回复对方先发来的消息：请等对方先给 ClawBot 发一条消息")
        }
        let msg: [String: Any] = [
            "from_user_id": "", "to_user_id": conv, "client_id": UUID().uuidString.lowercased(),
            "message_type": 2, "message_state": 2, "context_token": token, "item_list": items,
        ]
        let r = try await post("sendmessage", ["msg": msg], as: ILinkRetResponse.self, timeout: 20)
        if let ret = r.ret, ret != 0 {
            if ret == -14 { throw BackendError("iLink 会话已过期，请重新登录") }
            throw BackendError(r.errmsg?.nonEmpty ?? "发送失败（\(ret)）")
        }
    }

    func sendText(_ text: String, to conversationID: String) async throws {
        // 长文本按 2000 字切分
        var rest = Substring(text)
        while !rest.isEmpty {
            let piece = rest.prefix(2000)
            rest = rest.dropFirst(piece.count)
            try await sendItems([["type": 1, "text_item": ["text": String(piece)]]], to: conversationID)
        }
    }

    func sendMedia(_ data: Data, fileName: String, isVideo: Bool, to conversationID: String) async throws {
        let key = Data.random(count: 16)
        let keyHex = key.hexString
        let fileKey = Data.random(count: 16).hexString
        let cipher = try Crypto.aesECB(data, key: key, encrypt: true)
        let up = try await post("getuploadurl", [
            "filekey": fileKey, "media_type": isVideo ? 2 : 1, "to_user_id": conversationID,
            "rawsize": data.count, "rawfilemd5": Crypto.md5Hex(data), "filesize": cipher.count,
            "no_need_thumb": true, "aeskey": keyHex,
        ], as: ILinkUploadURLResponse.self)
        let uploadURL: URL?
        if let full = up.upload_full_url?.nonEmpty {
            uploadURL = URL(string: full)
        } else if let param = up.upload_param?.nonEmpty {
            uploadURL = URL(string: "\(Self.cdnBase)/upload?encrypted_query_param=\(param.urlQueryEncoded)&filekey=\(fileKey)")
        } else {
            uploadURL = nil
        }
        guard let uploadURL else { throw BackendError(up.errmsg ?? "获取上传地址失败") }

        var encryptedParam: String?
        for attempt in 1 ... 3 {
            var req = URLRequest(url: uploadURL, timeoutInterval: 180)
            req.httpMethod = "POST"
            req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            req.httpBody = cipher
            do {
                let r = try await http.send(req)
                if (400 ..< 500).contains(r.status) { throw BackendError("上传被拒绝（HTTP \(r.status)）") }
                if r.status == 200, let p = r.header("x-encrypted-param"), !p.isEmpty {
                    encryptedParam = p
                    break
                }
            } catch let e as BackendError {
                throw e
            } catch {
                if attempt == 3 { throw error }
            }
        }
        guard let encryptedParam else { throw BackendError("上传失败") }

        // 官方插件把 hex 文本再 base64 一次
        let media: [String: Any] = [
            "encrypt_query_param": encryptedParam,
            "aes_key": Data(keyHex.utf8).base64EncodedString(),
            "encrypt_type": 1,
        ]
        let item: [String: Any] = isVideo
            ? ["type": 5, "video_item": ["media": media, "video_size": cipher.count]]
            : ["type": 2, "image_item": ["media": media, "mid_size": cipher.count]]
        try await sendItems([item], to: conversationID)
    }

    // MARK: - 下载

    func loadMedia(_ ref: MediaRef) async throws -> Data {
        guard case let .ilink(m) = ref else { throw BackendError("不支持的媒体") }
        let url = URL(string: m.fullURL ?? "\(Self.cdnBase)/download?encrypted_query_param=\(m.encryptQueryParam.urlQueryEncoded)")
        guard let url else { throw BackendError("媒体地址无效") }
        let r = try await http.get(url, timeout: 120)
        guard (200 ..< 300).contains(r.status), !r.data.isEmpty else { throw BackendError("下载失败（\(r.status)）") }
        guard let hex = m.aesKeyHex, let key = Data(hex: hex) else { return r.data }
        return try Crypto.aesECB(r.data, key: key, encrypt: false)
    }
}
