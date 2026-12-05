import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 微信网页版协议客户端（wx.qq.com）。
///
/// 流程：jslogin 拿 uuid → 扫码 → login 轮询拿 redirect_uri → webwxnewloginpage 拿 skey/sid/uin/pass_ticket
/// → webwxinit → webwxstatusnotify → webwxgetcontact → synccheck/webwxsync 长轮询。
///
/// 只发和普通网页版一样的请求，不做任何额外的高频操作，以降低风控概率。
actor WebWeChatClient: ChatBackend {
    nonisolated let kind: BackendKind = .web
    nonisolated let events: AsyncStream<BackendEvent>
    private nonisolated let continuation: AsyncStream<BackendEvent>.Continuation

    static let appID = "wx782c26e4c19acffb"
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    private let http = HTTP(userAgent: WebWeChatClient.userAgent)
    private var cred: WebCredentials?
    private var syncKey: WebSyncKey?
    private var syncCheckKey: WebSyncKey?
    private var runTask: Task<Void, Never>?
    private var contacts: [String: WebContact] = [:]
    /// 最近处理过的消息 ID，防止重复
    private var seenMsgIDs: [String] = []
    private var seenSet: Set<String> = []

    // 设置项
    struct Options: Sendable {
        /// UOS 桌面模式：给登录请求带上 extspam / client-version，让「不允许登录网页版」的号也能登录
        var uosMode: Bool
        var extspam: String
        /// 客户端版本号，和 extspam 必须配套（同一个 UOS/Linux 版）。服务器嫌旧会报「版本过低」。
        var clientVersion: String
    }

    private var options: Options

    private static let credKey = "web.credentials"
    private static let cookieKey = "web.cookies"

    init(options: Options) {
        self.options = options
        let (stream, cont) = AsyncStream.makeStream(of: BackendEvent.self, bufferingPolicy: .unbounded)
        events = stream
        continuation = cont
    }

    private func emit(_ e: BackendEvent) { continuation.yield(e) }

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
        if let c = cred, let url = URL(string: "https://\(c.host)/cgi-bin/mmwebwx-bin/webwxlogout?redirect=1&type=1&skey=\(c.skey.urlQueryEncoded)") {
            var req = URLRequest(url: url, timeoutInterval: 10)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.httpBody = Data("sid=\(c.sid.urlQueryEncoded)&uin=\(c.uin)".utf8)
            _ = try? await http.send(req)
        }
        cred = nil
        syncKey = nil
        syncCheckKey = nil
        contacts = [:]
        SecureStore.set(nil, for: Self.credKey)
        SecureStore.set(nil, for: Self.cookieKey)
        http.clearCookies()
    }

    private func run() async {
        // 1. 尝试用保存的会话直接恢复
        if let saved = SecureStore.getCodable(WebCredentials.self, Self.credKey) {
            if let cookies = SecureStore.get(Self.cookieKey) { http.importCookies(cookies) }
            cred = saved
            emit(.loginProgress("正在恢复会话…"))
            if (try? await initSession()) != nil {
                await afterLogin()
                return
            }
            // 2. 会话过期：尝试免扫码（手机上点确认）
            if Task.isCancelled { return }
            emit(.loginProgress("会话已过期，正在请求手机确认…"))
            if let uuid = try? await pushLogin(uin: saved.uin, host: saved.host) {
                emit(.loginWaitingConfirm)
                if (try? await waitForLogin(uuid: uuid)) == true {
                    await afterLogin()
                    return
                }
            }
        }
        // 3. 扫码登录
        var attempts = 0
        while !Task.isCancelled, attempts < 5 {
            attempts += 1
            do {
                let uuid = try await fetchUUID()
                emit(.loginQRCode(content: "https://login.weixin.qq.com/l/\(uuid)", openableURL: nil))
                if try await waitForLogin(uuid: uuid) {
                    await afterLogin()
                    return
                }
                // 过期，换新二维码
            } catch {
                if Task.isCancelled { return }
                emit(.error(error.localizedDescription))
                try? await Task.sleep(for: .seconds(3))
            }
        }
        if !Task.isCancelled { emit(.loggedOut(reason: "二维码多次过期，请重试")) }
    }

    private func afterLogin() async {
        guard let c = cred else { return }
        persist()
        emit(.loggedIn(SelfProfile(id: c.selfUserName, name: c.selfNickName.webTextCleaned,
                                   avatar: c.selfHeadImg.nonEmpty.map { .webPath($0) })))
        try? await statusNotify()
        await loadContacts()
        await syncLoop()
    }

    private func persist() {
        SecureStore.setCodable(cred, for: Self.credKey)
        SecureStore.set(http.exportCookies(), for: Self.cookieKey)
    }

    // MARK: - 登录

    private var loginRedirectBase: String {
        "https://wx.qq.com/cgi-bin/mmwebwx-bin/webwxnewloginpage" + (options.uosMode ? "?mod=desktop" : "")
    }

    private func fetchUUID() async throws -> String {
        let ts = Date().msTimestamp
        let url = URL(string: "https://login.wx.qq.com/jslogin?appid=\(Self.appID)&redirect_uri=\(loginRedirectBase.urlQueryEncoded)&fun=new&lang=zh_CN&_=\(ts)")!
        let r = try await http.get(url, headers: ["Referer": "https://wx.qq.com/"])
        let code = r.text.firstMatch(#"window\.QRLogin\.code\s*=\s*(\d+)"#) ?? "?"
        guard code == "200", let uuid = r.text.firstMatch(#"window\.QRLogin\.uuid\s*=\s*"([^"]+)""#) else {
            diag("web", "jslogin 失败 code=\(code) (HTTP \(r.status))")
            throw BackendError("获取登录二维码失败")
        }
        diag("web", "jslogin 成功，UOS=\(options.uosMode ? "开" : "关")")
        return uuid
    }

    private func pushLogin(uin: String, host: String) async throws -> String {
        let url = URL(string: "https://\(host)/cgi-bin/mmwebwx-bin/webwxpushloginurl?uin=\(uin)")!
        let r = try await http.get(url, headers: ["Referer": "https://\(host)/"])
        let resp = try JSONDecoder().decode(WebPushLoginResponse.self, from: r.data)
        guard resp.ret == "0", let uuid = resp.uuid, !uuid.isEmpty else { throw BackendError(resp.msg ?? "免扫码登录不可用") }
        return uuid
    }

    /// 轮询扫码状态。返回 true 表示登录成功，false 表示二维码过期。
    private func waitForLogin(uuid: String) async throws -> Bool {
        var tip = 1
        let started = Date()
        while !Task.isCancelled {
            let ts = Date().msTimestamp
            let url = URL(string: "https://login.wx.qq.com/cgi-bin/mmwebwx-bin/login?loginicon=true&uuid=\(uuid)&tip=\(tip)&r=\(~Int32(truncatingIfNeeded: ts))&_=\(ts)")!
            let r: HTTP.Response
            do {
                r = try await http.get(url, headers: ["Referer": "https://wx.qq.com/"], timeout: 40)
            } catch {
                if Task.isCancelled { return false }
                try await Task.sleep(for: .seconds(1))
                continue
            }
            let code = r.text.firstMatch(#"window\.code\s*=\s*(\d+)"#) ?? ""
            switch code {
            case "200":
                diag("web", "已确认登录，开始换取凭据")
                guard let redirect = r.text.firstMatch(#"window\.redirect_uri\s*=\s*"([^"]+)""#) else {
                    throw BackendError("登录跳转地址缺失")
                }
                try await completeLogin(redirect: redirect)
                return true
            case "201":
                tip = 0
                var avatar: Data?
                if let b64 = r.text.firstMatch(#"window\.userAvatar\s*=\s*'data:img/jpg;base64,([^']*)'"#) {
                    avatar = Data(base64Encoded: b64)
                }
                emit(.loginScanned(avatar: avatar))
            case "408":
                break // 继续等
            case "400", "500":
                diag("web", "二维码已过期 (code=\(code))")
                return false // 过期
            default:
                if Date().timeIntervalSince(started) > 300 { return false }
                try await Task.sleep(for: .seconds(1))
            }
        }
        return false
    }

    private func completeLogin(redirect: String) async throws {
        emit(.loginProgress("正在登录…"))
        var urlString = redirect + "&fun=new&version=v2"
        if options.uosMode, !urlString.contains("mod=desktop") { urlString += "&mod=desktop" }
        guard let url = URL(string: urlString), let host = url.host else { throw BackendError("登录地址无效") }
        var headers = [HTTP.noRedirectHeader: "1", "Referer": "https://wx.qq.com/?&lang=zh_CN&target=t"]
        if options.uosMode {
            let cv = options.clientVersion.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? "2.0.0"
            headers["client-version"] = cv
            headers["extspam"] = options.extspam.trimmingCharacters(in: .whitespacesAndNewlines)
            diag("web", "UOS 头已带上 client-version=\(cv) extspam长度=\(options.extspam.trimmingCharacters(in: .whitespacesAndNewlines).count)")
        }
        let r = try await http.get(url, headers: headers)
        let xml = r.text
        let ret = xml.firstMatch("<ret>(.*?)</ret>") ?? ""
        diag("web", "newloginpage ret=\(ret.isEmpty ? "空" : ret) (HTTP \(r.status))")
        guard ret == "0",
              let skey = xml.firstMatch("<skey>(.*?)</skey>"),
              let sid = xml.firstMatch("<wxsid>(.*?)</wxsid>"),
              let uin = xml.firstMatch("<wxuin>(.*?)</wxuin>"),
              let pass = xml.firstMatch("<pass_ticket>(.*?)</pass_ticket>") else {
            let msg = xml.firstMatch("<message>(.*?)</message>")?.nonEmpty
            diag("web", "登录被拒 ret=\(ret) msg=\(msg ?? "")")
            if ret == "1203" || (msg?.contains("网页") ?? false) {
                throw BackendError((msg ?? "此账号不能登录网页版") + "\n请在「登录设置」里打开 UOS 桌面模式并填入 extspam 后重试。")
            }
            throw BackendError(msg ?? "登录失败（\(ret)）")
        }
        diag("web", "取得凭据成功 host=\(host)")
        cred = WebCredentials(host: host, uin: uin, sid: sid, skey: skey, passTicket: pass,
                              deviceID: WebCredentials.newDeviceID())
        try await initSession()
    }

    // MARK: - 初始化

    private func base(_ path: String) throws -> String {
        guard let c = cred else { throw BackendError("未登录") }
        return "https://\(c.host)/cgi-bin/mmwebwx-bin/\(path)"
    }

    private var commonHeaders: [String: String] {
        ["Referer": "https://\(cred?.host ?? "wx.qq.com")/", "Accept": "application/json, text/plain, */*"]
    }

    @discardableResult
    private func initSession() async throws -> WebInitResponse {
        guard var c = cred else { throw BackendError("未登录") }
        let ts = Date().msTimestamp
        let url = URL(string: try base("webwxinit?r=\(~Int32(truncatingIfNeeded: ts))&lang=zh_CN&pass_ticket=\(c.passTicket)"))!
        let r = try await http.postJSON(url, json: ["BaseRequest": c.baseRequest], headers: commonHeaders)
        let resp = try JSONDecoder().decode(WebInitResponse.self, from: r.data)
        diag("web", "webwxinit ret=\(resp.BaseResponse.Ret ?? -1) 联系人=\((resp.ContactList ?? []).count)")
        guard resp.BaseResponse.Ret == 0, let user = resp.User else {
            throw BackendError("初始化失败（\(resp.BaseResponse.Ret ?? -1)）")
        }
        c.selfUserName = user.UserName
        c.selfNickName = user.NickName ?? ""
        c.selfHeadImg = user.HeadImgUrl ?? ""
        if let sk = resp.SKey, !sk.isEmpty { c.skey = sk }
        cred = c
        syncKey = resp.SyncKey
        syncCheckKey = resp.SyncKey

        let list = resp.ContactList ?? []
        for contact in list { contacts[contact.UserName] = contact }
        emit(.contacts(list.filter { !$0.isSpecial || $0.UserName == "filehelper" }.map { $0.toContact() }))
        // 最近会话顺序：ChatSet 是逗号分隔的 UserName
        let recent = (resp.ChatSet ?? "").split(separator: ",").map(String.init)
            .filter { !$0.isEmpty && (!WebContact.specialUsers.contains($0) || $0 == "filehelper") }
        if !recent.isEmpty { emit(.recentChats(recent)) }
        return resp
    }

    private func statusNotify() async throws {
        guard let c = cred else { return }
        let url = URL(string: try base("webwxstatusnotify?lang=zh_CN&pass_ticket=\(c.passTicket)"))!
        let id = ClientID.webStyle()
        _ = try await http.postJSON(url, json: [
            "BaseRequest": c.baseRequest, "Code": 3, "FromUserName": c.selfUserName,
            "ToUserName": c.selfUserName, "ClientMsgId": Int64(id) ?? 0,
        ], headers: commonHeaders)
    }

    private func loadContacts() async {
        guard let c = cred else { return }
        var seq = 0
        var all: [WebContact] = []
        repeat {
            let ts = Date().msTimestamp
            guard let url = URL(string: (try? base("webwxgetcontact?lang=zh_CN&pass_ticket=\(c.passTicket)&r=\(ts)&seq=\(seq)&skey=\(c.skey.urlQueryEncoded)")) ?? ""),
                  let r = try? await http.get(url, headers: commonHeaders),
                  let resp = try? JSONDecoder().decode(WebContactListResponse.self, from: r.data) else { break }
            all += resp.MemberList ?? []
            seq = resp.Seq ?? 0
        } while seq != 0 && !Task.isCancelled

        for contact in all { contacts[contact.UserName] = contact }
        diag("web", "通讯录载入 \(all.count) 个")
        emit(.contacts(all.filter { !$0.isSpecial && !$0.isOfficial }.map { $0.toContact() }))

        // 通讯录里的群没有成员表；最近会话里的群也要补全名字和成员
        let groups = contacts.values.filter { $0.isGroup && ($0.MemberList?.isEmpty ?? true) }.map(\.UserName)
        await fetchGroups(groups)
    }

    /// webwxbatchgetcontact，每次最多 50 个
    private func fetchGroups(_ ids: [String]) async {
        guard let c = cred, !ids.isEmpty else { return }
        var index = 0
        while index < ids.count, !Task.isCancelled {
            let chunk = Array(ids[index ..< min(index + 50, ids.count)])
            index += 50
            let ts = Date().msTimestamp
            guard let url = URL(string: (try? base("webwxbatchgetcontact?type=ex&r=\(ts)&lang=zh_CN&pass_ticket=\(c.passTicket)")) ?? "") else { return }
            let body: [String: Any] = [
                "BaseRequest": c.baseRequest, "Count": chunk.count,
                "List": chunk.map { ["UserName": $0, "EncryChatRoomId": ""] },
            ]
            guard let r = try? await http.postJSON(url, json: body, headers: commonHeaders),
                  let resp = try? JSONDecoder().decode(WebBatchContactResponse.self, from: r.data) else { continue }
            let list = resp.ContactList ?? []
            for contact in list { contacts[contact.UserName] = contact }
            emit(.contacts(list.map { $0.toContact() }))
        }
    }

    // MARK: - 收消息

    private func syncLoop() async {
        diag("web", "开始接收消息")
        var failures = 0
        while !Task.isCancelled {
            do {
                let (retcode, selector) = try await syncCheck()
                failures = 0
                switch retcode {
                case 0:
                    if selector != 0 { try await sync() }
                case 1100, 1101, 1102:
                    diag("web", "synccheck 掉线 retcode=\(retcode)")
                    SecureStore.set(nil, for: Self.credKey)
                    emit(.loggedOut(reason: retcode == 1101 ? "已在其他设备登录网页版或手机上退出了登录" : "登录已失效，请重新登录"))
                    return
                default:
                    // 未知 retcode，稍等再试
                    try await Task.sleep(for: .seconds(3))
                }
            } catch {
                if Task.isCancelled { return }
                failures += 1
                // App 从后台回来时第一次请求通常会失败，退避重试即可
                let delay = min(30.0, pow(2.0, Double(min(failures, 5))))
                try? await Task.sleep(for: .seconds(delay))
            }
        }
    }

    private func syncCheck() async throws -> (Int, Int) {
        guard let c = cred, let key = syncCheckKey ?? syncKey else { throw BackendError("未登录") }
        let ts = Date().msTimestamp
        let q = "r=\(ts)&skey=\(c.skey.urlQueryEncoded)&sid=\(c.sid.urlQueryEncoded)&uin=\(c.uin)&deviceid=\(c.deviceID)&synckey=\(key.joined.urlQueryEncoded)&_=\(ts)"
        let url = URL(string: "https://webpush.\(c.host)/cgi-bin/mmwebwx-bin/synccheck?\(q)")!
        let r = try await http.get(url, headers: commonHeaders, timeout: 45)
        let retcode = Int(r.text.firstMatch(#"retcode\s*:\s*"(\d+)""#) ?? "") ?? -1
        let selector = Int(r.text.firstMatch(#"selector\s*:\s*"(\d+)""#) ?? "") ?? 0
        return (retcode, selector)
    }

    private func sync() async throws {
        guard let c = cred, let key = syncKey else { return }
        let ts = Date().msTimestamp
        let url = URL(string: try base("webwxsync?sid=\(c.sid.urlQueryEncoded)&skey=\(c.skey.urlQueryEncoded)&lang=zh_CN&pass_ticket=\(c.passTicket)"))!
        let r = try await http.postJSON(url, json: [
            "BaseRequest": c.baseRequest, "SyncKey": key.json, "rr": ~Int32(truncatingIfNeeded: ts),
        ], headers: commonHeaders)
        let resp = try JSONDecoder().decode(WebSyncResponse.self, from: r.data)
        guard resp.BaseResponse.Ret == 0 else { throw BackendError("同步失败（\(resp.BaseResponse.Ret ?? -1)）") }
        if let k = resp.SyncKey, k.Count > 0 { syncKey = k }
        if let k = resp.SyncCheckKey, k.Count > 0 { syncCheckKey = k }
        if let sk = resp.SKey, !sk.isEmpty, sk != cred?.skey { cred?.skey = sk; persist() }

        if let mod = resp.ModContactList, !mod.isEmpty {
            for contact in mod { contacts[contact.UserName] = contact }
            emit(.contacts(mod.filter { !$0.isSpecial }.map { $0.toContact() }))
        }

        var unknownGroups: Set<String> = []
        var out: [ChatMessage] = []
        for m in resp.AddMsgList ?? [] {
            guard !seenSet.contains(m.MsgId) else { continue }
            remember(m.MsgId)
            guard let msg = convert(m) else { continue }
            if msg.conversationID.hasPrefix("@@"), contacts[msg.conversationID] == nil {
                unknownGroups.insert(msg.conversationID)
            }
            out.append(msg)
        }
        if !out.isEmpty { diag("web", "收到 \(out.count) 条新消息") }
        if !unknownGroups.isEmpty { await fetchGroups(Array(unknownGroups)) }
        // 群消息的发送者昵称需要成员表，补完群信息后再填
        out = out.map { msg in
            var msg = msg
            if msg.senderName == nil, msg.conversationID.hasPrefix("@@"), !msg.isOutgoing {
                msg.senderName = groupMemberName(group: msg.conversationID, user: msg.senderID)
            }
            return msg
        }
        if !out.isEmpty { emit(.messages(out)) }
    }

    private func remember(_ id: String) {
        seenSet.insert(id)
        seenMsgIDs.append(id)
        if seenMsgIDs.count > 2000 {
            let drop = seenMsgIDs.prefix(1000)
            seenMsgIDs.removeFirst(1000)
            drop.forEach { seenSet.remove($0) }
        }
    }

    private func groupMemberName(group: String, user: String) -> String? {
        if let m = contacts[group]?.MemberList?.first(where: { $0.UserName == user }) {
            return (m.DisplayName?.nonEmpty ?? m.NickName)?.webTextCleaned
        }
        if let c = contacts[user] {
            return (c.RemarkName?.nonEmpty ?? c.NickName)?.webTextCleaned
        }
        return nil
    }

    private func convert(_ m: WebMessage) -> ChatMessage? {
        guard let c = cred else { return nil }
        // 51 = 状态同步（手机打开某个聊天），不是消息
        if m.MsgType == 51 || m.MsgType == 37 || m.MsgType == 9999 { return nil }
        let outgoing = m.FromUserName == c.selfUserName
        let conv = outgoing ? m.ToUserName : m.FromUserName
        // 屏蔽公众号与系统账号（文件传输助手除外）
        if conv != "filehelper", WebContact.specialUsers.contains(conv) || (contacts[conv]?.isOfficial ?? false) { return nil }

        var sender = m.FromUserName
        var content = m.Content ?? ""
        // 群消息：Content 形如 "@abcdef:<br/>正文"
        if conv.hasPrefix("@@"), !outgoing, let range = content.range(of: ":<br/>"),
           content[content.startIndex ..< range.lowerBound].hasPrefix("@") {
            sender = String(content[content.startIndex ..< range.lowerBound])
            content = String(content[range.upperBound...])
        }

        let body: MessageBody
        switch m.MsgType {
        case 1:
            body = .text(content.webTextCleaned)
        case 3:
            body = .image(.webMessage(msgID: m.MsgId, kind: .image),
                          thumb: .webMessage(msgID: m.MsgId, kind: .thumb),
                          width: m.ImgWidth, height: m.ImgHeight)
        case 34:
            body = .voice(.webMessage(msgID: m.MsgId, kind: .voice), durationMs: m.VoiceLength ?? 0,
                          transcript: nil, playable: true)
        case 43, 62:
            body = .video(.webMessage(msgID: m.MsgId, kind: .video),
                          thumb: .webMessage(msgID: m.MsgId, kind: .thumb),
                          durationMs: (m.PlayLength ?? 0) * 1000)
        case 47:
            body = .unsupported("[表情]")
        case 42:
            body = .unsupported("[名片]")
        case 48:
            body = .unsupported("[位置]")
        case 49:
            let title = m.FileName?.webTextCleaned.nonEmpty
            switch m.AppMsgType {
            case 6: body = .unsupported("[文件] \(title ?? "")")
            case 2000: body = .unsupported("[转账]")
            case 2001: body = .unsupported("[红包]")
            default: body = .unsupported("[链接] \(title ?? "")")
            }
        case 10000:
            body = .system(content.webTextCleaned)
        case 10002:
            body = .system("对方撤回了一条消息")
        default:
            body = .unsupported("[暂不支持的消息]")
        }

        let date = m.CreateTime.map { Date(timeIntervalSince1970: TimeInterval($0)) } ?? Date()
        return ChatMessage(id: m.MsgId, conversationID: conv, senderID: sender, senderName: nil,
                           isOutgoing: outgoing, date: date, body: body)
    }

    // MARK: - 发消息

    func sendText(_ text: String, to conversationID: String) async throws {
        guard let c = cred else { throw BackendError("未登录") }
        let id = ClientID.webStyle()
        let url = URL(string: try base("webwxsendmsg?lang=zh_CN&pass_ticket=\(c.passTicket)"))!
        let r = try await http.postJSON(url, json: [
            "BaseRequest": c.baseRequest,
            "Msg": ["Type": 1, "Content": text, "FromUserName": c.selfUserName, "ToUserName": conversationID,
                    "LocalID": id, "ClientMsgId": id],
            "Scene": 0,
        ], headers: commonHeaders)
        let resp = try JSONDecoder().decode(WebSendResponse.self, from: r.data)
        diag("web", "发送文字 ret=\(resp.BaseResponse.Ret ?? -1)")
        guard resp.BaseResponse.Ret == 0 else { throw BackendError(sendError(resp.BaseResponse)) }
        if let mid = resp.MsgID { remember(mid) }
    }

    func sendMedia(_ data: Data, fileName: String, isVideo: Bool, to conversationID: String) async throws {
        guard let c = cred else { throw BackendError("未登录") }
        let mediaID = try await upload(data, fileName: fileName, isVideo: isVideo, to: conversationID)
        let id = ClientID.webStyle()
        let path = isVideo ? "webwxsendvideomsg?fun=async&f=json&pass_ticket=\(c.passTicket)"
                           : "webwxsendmsgimg?fun=async&f=json&lang=zh_CN&pass_ticket=\(c.passTicket)"
        let url = URL(string: try base(path))!
        let r = try await http.postJSON(url, json: [
            "BaseRequest": c.baseRequest,
            "Msg": ["Type": isVideo ? 43 : 3, "MediaId": mediaID, "Content": "", "FromUserName": c.selfUserName,
                    "ToUserName": conversationID, "LocalID": id, "ClientMsgId": id],
            "Scene": 0,
        ], headers: commonHeaders)
        let resp = try JSONDecoder().decode(WebSendResponse.self, from: r.data)
        diag("web", "发送\(isVideo ? "视频" : "图片") ret=\(resp.BaseResponse.Ret ?? -1)")
        guard resp.BaseResponse.Ret == 0 else { throw BackendError(sendError(resp.BaseResponse)) }
        if let mid = resp.MsgID { remember(mid) }
    }

    private func sendError(_ r: WebBaseResponse) -> String {
        switch r.Ret {
        case 1101, 1102: "登录已失效"
        case 1205: "发送太频繁，请稍后再试"
        default: r.ErrMsg?.nonEmpty ?? "发送失败（\(r.Ret ?? -1)）"
        }
    }

    /// webwxuploadmedia，分片 512KB
    private func upload(_ data: Data, fileName: String, isVideo: Bool, to: String) async throws -> String {
        guard let c = cred else { throw BackendError("未登录") }
        let url = URL(string: "https://file.\(c.host)/cgi-bin/mmwebwx-bin/webwxuploadmedia?f=json")!
        let chunkSize = 512 * 1024
        let chunks = max(1, Int(ceil(Double(data.count) / Double(chunkSize))))
        let md5 = Crypto.md5Hex(data)
        let clientMediaID = Date().msTimestamp
        let mime = MediaMime.of(fileName: fileName)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE MMM dd yyyy HH:mm:ss 'GMT'Z"
        let modified = formatter.string(from: Date()) + " (中国标准时间)"

        let requestJSON = try JSONSerialization.data(withJSONObject: [
            "UploadType": 2, "BaseRequest": c.baseRequest, "ClientMediaId": clientMediaID,
            "TotalLen": data.count, "StartPos": 0, "DataLen": data.count, "MediaType": 4,
            "FromUserName": c.selfUserName, "ToUserName": to, "FileMd5": md5,
        ] as [String: Any])
        let requestString = String(decoding: requestJSON, as: UTF8.self)

        var mediaID: String?
        for i in 0 ..< chunks {
            let start = i * chunkSize
            let piece = data.subdata(in: start ..< min(start + chunkSize, data.count))
            var form = MultipartForm()
            form.add("id", "WU_FILE_0")
            form.add("name", fileName)
            form.add("type", mime)
            form.add("lastModifiedDate", modified)
            form.add("size", "\(data.count)")
            if chunks > 1 {
                form.add("chunks", "\(chunks)")
                form.add("chunk", "\(i)")
            }
            form.add("mediatype", isVideo ? "video" : "pic")
            form.add("uploadmediarequest", requestString)
            form.add("webwx_data_ticket", http.cookieValue("webwx_data_ticket") ?? "")
            form.add("pass_ticket", c.passTicket)
            form.addFile("filename", fileName: fileName, mime: mime, data: piece)

            var req = URLRequest(url: url, timeoutInterval: 120)
            req.httpMethod = "POST"
            req.setValue(form.contentType, forHTTPHeaderField: "Content-Type")
            req.setValue("https://\(c.host)/", forHTTPHeaderField: "Referer")
            req.setValue("https://\(c.host)", forHTTPHeaderField: "Origin")
            req.httpBody = form.finished()
            let r = try await http.send(req)
            let resp = try JSONDecoder().decode(WebUploadResponse.self, from: r.data)
            guard resp.BaseResponse.Ret == 0 else { throw BackendError("上传失败（\(resp.BaseResponse.Ret ?? -1)）") }
            if let id = resp.MediaId, !id.isEmpty { mediaID = id }
        }
        guard let mediaID else { diag("web", "上传无 MediaId"); throw BackendError("上传失败：没有返回 MediaId") }
        return mediaID
    }

    // MARK: - 媒体下载

    func loadMedia(_ ref: MediaRef) async throws -> Data {
        guard let c = cred else { throw BackendError("未登录") }
        let skey = c.skey.urlQueryEncoded
        var headers = commonHeaders
        headers["Accept"] = "*/*"
        let urlString: String
        switch ref {
        case let .webMessage(id, kind):
            switch kind {
            case .image: urlString = try base("webwxgetmsgimg?MsgID=\(id)&skey=\(skey)")
            case .thumb: urlString = try base("webwxgetmsgimg?MsgID=\(id)&skey=\(skey)&type=slave")
            case .voice: urlString = try base("webwxgetvoice?msgid=\(id)&skey=\(skey)")
            case .video:
                urlString = try base("webwxgetvideo?msgid=\(id)&skey=\(skey)")
                headers["Range"] = "bytes=0-"
            }
        case let .webPath(path):
            // 头像路径里自带的 skey 可能过期，换成当前的
            let fixed = path.removingQueryItem("skey")
            urlString = "https://\(c.host)\(fixed)\(fixed.contains("?") ? "&" : "?")skey=\(skey)"
        default:
            throw BackendError("不支持的媒体")
        }
        guard let url = URL(string: urlString) else { throw BackendError("媒体地址无效") }
        let r = try await http.get(url, headers: headers, timeout: 120)
        guard (200 ..< 300).contains(r.status), !r.data.isEmpty else { throw BackendError("下载失败（\(r.status)）") }
        return r.data
    }
}
