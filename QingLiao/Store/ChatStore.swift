import Foundation
import Observation
import SwiftUI

@MainActor
@Observable
final class ChatStore {
    enum Phase: Equatable {
        case idle
        case login(LoginState)
        case ready
    }

    struct LoginState: Equatable {
        var qrContent: String?
        var openableURL: URL?
        var scanned = false
        var scannedAvatar: Data?
        var waitingConfirm = false
        var message: String?
        var error: String?
    }

    // 设置
    var backendKind: BackendKind {
        didSet { UserDefaults.standard.set(backendKind.rawValue, forKey: "backend") }
    }
    var uosMode: Bool {
        didSet { UserDefaults.standard.set(uosMode, forKey: "web.uosMode") }
    }
    var extspam: String {
        didSet { UserDefaults.standard.set(extspam, forKey: "web.extspam") }
    }
    var clientVersion: String {
        didSet { UserDefaults.standard.set(clientVersion, forKey: "web.clientVersion") }
    }

    private(set) var phase: Phase = .idle
    private(set) var me: SelfProfile?
    private(set) var contacts: [String: ChatContact] = [:]
    private(set) var conversations: [String: Conversation] = [:]
    private(set) var messages: [String: [ChatMessage]] = [:]
    var toast: String?
    /// 当前正在看的会话，收到它的消息不加未读
    var activeConversation: String?

    private(set) var backend: ChatBackend?
    private var eventTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private static let maxPerConversation = 300

    var sortedConversations: [Conversation] {
        conversations.values
            .filter { $0.lastDate != .distantPast || $0.pinnedOrder != nil }
            .sorted { a, b in
                if a.lastDate != b.lastDate { return a.lastDate > b.lastDate }
                return (a.pinnedOrder ?? .max) < (b.pinnedOrder ?? .max)
            }
    }

    var totalUnread: Int { conversations.values.reduce(0) { $0 + $1.unread } }

    init() {
        let d = UserDefaults.standard
        backendKind = BackendKind(rawValue: d.string(forKey: "backend") ?? "") ?? .web
        uosMode = d.bool(forKey: "web.uosMode")
        extspam = d.string(forKey: "web.extspam") ?? ""
        clientVersion = d.string(forKey: "web.clientVersion") ?? "2.0.0"
    }

    // MARK: - 启动、登出

    func start() {
        guard backend == nil else { return }
        loadHistory()
        let b: ChatBackend = switch backendKind {
        case .web: WebWeChatClient(options: .init(uosMode: uosMode, extspam: extspam, clientVersion: clientVersion))
        case .ilink: ILinkClient()
        }
        backend = b
        phase = .login(LoginState(message: "正在连接…"))
        eventTask = Task { [weak self] in
            for await event in b.events {
                self?.handle(event)
            }
        }
        Task { await b.start() }
    }

    /// 登出：清掉会话凭据，回到登录页（本地聊天记录保留）
    func logout() async {
        await backend?.logout()
        teardown()
        start()
    }

    /// 切换后端
    func switchBackend(to kind: BackendKind) async {
        guard kind != backendKind else { return }
        await backend?.stop()
        saveNow()
        teardown()
        backendKind = kind
        start()
    }

    /// 修改了网页版设置后重新登录
    func restart() async {
        await backend?.stop()
        teardown()
        start()
    }

    private func teardown() {
        if !conversations.isEmpty { saveNow() }
        eventTask?.cancel()
        eventTask = nil
        backend = nil
        me = nil
        contacts = [:]
        conversations = [:]
        messages = [:]
        phase = .idle
    }

    func clearHistory() {
        messages = [:]
        for id in conversations.keys {
            conversations[id]?.lastPreview = ""
            conversations[id]?.unread = 0
        }
        saveNow()
    }

    // MARK: - 事件

    private func handle(_ event: BackendEvent) {
        switch event {
        case let .loginQRCode(content, url):
            phase = .login(LoginState(qrContent: content, openableURL: url,
                                      message: backendKind == .web ? "请用微信扫码登录" : "请用微信扫码绑定 ClawBot"))
        case let .loginScanned(avatar):
            var s = loginState
            s.scanned = true
            s.scannedAvatar = avatar
            s.message = "已扫码，请在手机上确认登录"
            phase = .login(s)
        case .loginWaitingConfirm:
            phase = .login(LoginState(waitingConfirm: true, message: "请在手机微信上点「登录」"))
        case let .loginProgress(text):
            var s = loginState
            s.message = text
            s.error = nil
            phase = .login(s)
        case let .loggedIn(profile):
            me = profile
            phase = .ready
        case let .contacts(list):
            for c in list {
                contacts[c.id] = c
                migrateStaleConversation(to: c)
                if var conv = conversations[c.id] {
                    conv.title = c.displayName
                    conv.avatar = c.avatar ?? conv.avatar
                    conv.isGroup = c.isGroup
                    conversations[c.id] = conv
                }
            }
        case let .recentChats(ids):
            for (i, id) in ids.enumerated() {
                if conversations[id] == nil {
                    let c = contacts[id]
                    conversations[id] = Conversation(id: id, title: c?.displayName ?? (id.hasPrefix("@@") ? "群聊" : "聊天"),
                                                     isGroup: id.hasPrefix("@@"), avatar: c?.avatar)
                }
                conversations[id]?.pinnedOrder = i
            }
        case let .messages(list):
            for m in list { insert(m) }
            scheduleSave()
        case let .loggedOut(reason):
            me = nil
            phase = .login(LoginState(error: reason))
            backend = nil
            eventTask?.cancel()
            eventTask = nil
        case let .error(text):
            if case .login = phase {
                var s = loginState
                s.error = text
                phase = .login(s)
            } else {
                toast = text
            }
        }
    }

    /// 网页版每次重新登录，好友和群的 UserName 都会变。按名字把旧会话的记录挪到新 ID 上。
    private func migrateStaleConversation(to c: ChatContact) {
        guard backendKind == .web, conversations[c.id] == nil else { return }
        let candidates = conversations.values.filter {
            $0.title == c.displayName && $0.isGroup == c.isGroup && contacts[$0.id] == nil
        }
        guard candidates.count == 1, let old = candidates.first else { return }
        var conv = old
        conv.id = c.id
        conversations[old.id] = nil
        conversations[c.id] = conv
        if let list = messages.removeValue(forKey: old.id) {
            messages[c.id] = list.map { m in
                var m = m
                m.conversationID = c.id
                if m.isOutgoing { m.senderID = me?.id ?? m.senderID }
                return m
            }
        }
    }

    private var loginState: LoginState {
        if case let .login(s) = phase { return s }
        return LoginState()
    }

    private func insert(_ m: ChatMessage) {
        var list = messages[m.conversationID] ?? []
        if list.contains(where: { $0.id == m.id }) { return }
        // 自己从手机发出的消息会同步回来：替换掉本地「发送中」的那条
        if m.isOutgoing, let idx = list.lastIndex(where: { $0.isOutgoing && $0.state != .failed && $0.id.hasPrefix("local-") && sameContent($0.body, m.body) }) {
            list[idx] = m
        } else {
            let pos = list.lastIndex(where: { $0.date <= m.date }).map { $0 + 1 } ?? 0
            list.insert(m, at: pos)
        }
        if list.count > Self.maxPerConversation { list.removeFirst(list.count - Self.maxPerConversation) }
        messages[m.conversationID] = list
        touch(m.conversationID, with: m, countUnread: !m.isOutgoing)
    }

    private func sameContent(_ a: MessageBody, _ b: MessageBody) -> Bool {
        switch (a, b) {
        case let (.text(x), .text(y)): x == y
        default: false
        }
    }

    private func touch(_ id: String, with m: ChatMessage, countUnread: Bool) {
        let c = contacts[id]
        var conv = conversations[id] ?? Conversation(
            id: id, title: c?.displayName ?? (id.hasPrefix("@@") ? "群聊" : "聊天"),
            isGroup: c?.isGroup ?? id.hasPrefix("@@"), avatar: c?.avatar
        )
        if m.date >= conv.lastDate {
            conv.lastDate = m.date
            var preview = m.body.preview
            if conv.isGroup, !m.isOutgoing, let name = m.senderName ?? senderName(m) {
                if case .system = m.body {} else { preview = "\(name): \(preview)" }
            }
            conv.lastPreview = preview
        }
        if countUnread, activeConversation != id {
            if case .system = m.body {} else { conv.unread += 1 }
        }
        conversations[id] = conv
    }

    func senderName(_ m: ChatMessage) -> String? {
        if let n = m.senderName?.nonEmpty { return n }
        if let g = contacts[m.conversationID], let n = g.members?[m.senderID]?.nonEmpty { return n }
        return contacts[m.senderID]?.displayName
    }

    func markRead(_ id: String) {
        guard conversations[id]?.unread ?? 0 > 0 else { return }
        conversations[id]?.unread = 0
        scheduleSave()
    }

    func title(for id: String) -> String {
        conversations[id]?.title ?? contacts[id]?.displayName ?? "聊天"
    }

    // MARK: - 发送

    func sendText(_ text: String, to id: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let backend else { return }
        let local = ChatMessage(id: "local-\(UUID().uuidString)", conversationID: id, senderID: me?.id ?? "",
                                isOutgoing: true, date: Date(), body: .text(text), state: .sending)
        insert(local)
        Task {
            do {
                try await backend.sendText(text, to: id)
                update(local.id, in: id) { $0.state = .sent }
            } catch {
                update(local.id, in: id) { $0.state = .failed }
                toast = error.localizedDescription
            }
            scheduleSave()
        }
    }

    func sendMedia(_ data: Data, fileName: String, isVideo: Bool, thumbnail: Data?, to id: String) {
        guard let backend else { return }
        let key = "local-media-\(UUID().uuidString)"
        MediaCache.shared.store(data, for: key)
        var thumbRef: MediaRef?
        if let thumbnail {
            MediaCache.shared.store(thumbnail, for: key + "-thumb")
            thumbRef = .local(key: key + "-thumb")
        }
        let body: MessageBody = isVideo
            ? .video(.local(key: key), thumb: thumbRef, durationMs: 0)
            : .image(.local(key: key), thumb: nil, width: nil, height: nil)
        let local = ChatMessage(id: "local-\(UUID().uuidString)", conversationID: id, senderID: me?.id ?? "",
                                isOutgoing: true, date: Date(), body: body, state: .sending)
        insert(local)
        Task {
            do {
                try await backend.sendMedia(data, fileName: fileName, isVideo: isVideo, to: id)
                update(local.id, in: id) { $0.state = .sent }
            } catch {
                update(local.id, in: id) { $0.state = .failed }
                toast = error.localizedDescription
            }
            scheduleSave()
        }
    }

    func retry(_ m: ChatMessage) {
        guard m.state == .failed else { return }
        messages[m.conversationID]?.removeAll { $0.id == m.id }
        switch m.body {
        case let .text(t):
            sendText(t, to: m.conversationID)
        case let .image(.local(key), _, _, _):
            if let d = MediaCache.shared.data(for: key) {
                sendMedia(d, fileName: "image.jpg", isVideo: false, thumbnail: nil, to: m.conversationID)
            }
        case let .video(.local(key), thumb, _):
            if let d = MediaCache.shared.data(for: key) {
                var t: Data?
                if case let .local(tk)? = thumb { t = MediaCache.shared.data(for: tk) }
                sendMedia(d, fileName: "video.mp4", isVideo: true, thumbnail: t, to: m.conversationID)
            }
        default: break
        }
    }

    private func update(_ msgID: String, in conv: String, _ change: (inout ChatMessage) -> Void) {
        guard let idx = messages[conv]?.firstIndex(where: { $0.id == msgID }) else { return }
        change(&messages[conv]![idx])
    }

    // MARK: - 媒体

    func loadMedia(_ ref: MediaRef) async throws -> Data {
        if let d = MediaCache.shared.data(for: ref.cacheKey) { return d }
        guard let backend else { throw BackendError("未连接") }
        let data = try await backend.loadMedia(ref)
        MediaCache.shared.store(data, for: ref.cacheKey)
        return data
    }

    // MARK: - 本地记录

    private struct Snapshot: Codable {
        var conversations: [String: Conversation]
        var messages: [String: [ChatMessage]]
        var contacts: [String: ChatContact]
    }

    private var historyFile: String { "history-\(backendKind.rawValue).json" }

    private func loadHistory() {
        guard let s = FileStore.load(Snapshot.self, name: historyFile) else { return }
        conversations = s.conversations
        // 上次没发完的消息标记为失败
        messages = s.messages.mapValues { list in
            list.map { var m = $0; if m.state == .sending { m.state = .failed }; return m }
        }
        contacts = s.contacts
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            saveNow()
        }
    }

    func saveNow() {
        // 网页版的 UserName 每次登录都会变，跨登录只有 ilink 的 ID 是稳定的；
        // 网页版仍然保存，至少同一次登录内重启 App（会话恢复成功时）记录还在。
        FileStore.save(Snapshot(conversations: conversations, messages: messages, contacts: contacts), name: historyFile)
    }
}
