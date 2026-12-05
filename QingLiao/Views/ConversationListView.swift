import SwiftUI

struct ConversationListView: View {
    @Environment(ChatStore.self) private var store
    @State private var path: [String] = []
    @State private var search = ""
    @State private var showSettings = false
    @State private var showContacts = false

    private var items: [Conversation] {
        let all = store.sortedConversations
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return all }
        return all.filter { $0.title.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if !search.isEmpty {
                    ContactSearchResults(query: search) { id in path.append(id) }
                }
                ForEach(items) { conv in
                    NavigationLink(value: conv.id) {
                        ConversationRow(conversation: conv)
                    }
                    .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
                    .swipeActions(edge: .trailing) {
                        if conv.unread > 0 {
                            Button("已读", systemImage: "checkmark.message") { store.markRead(conv.id) }
                                .tint(.blue)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .overlay {
                if items.isEmpty, search.isEmpty {
                    ContentUnavailableView(
                        "暂无消息",
                        systemImage: "bubble.left.and.bubble.right",
                        description: Text(store.backendKind == .ilink
                            ? "别人发给 ClawBot 的消息会出现在这里"
                            : "新消息会出现在这里，也可以点右上角从通讯录发起聊天")
                    )
                }
            }
            .navigationTitle("轻聊")
            .searchable(text: $search, prompt: "搜索")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("设置", systemImage: "gearshape") { showSettings = true }
                }
                if store.backendKind == .web {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("通讯录", systemImage: "person.crop.circle.badge.plus") { showContacts = true }
                    }
                }
            }
            .navigationDestination(for: String.self) { id in
                ChatView(conversationID: id)
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(isPresented: $showContacts) {
                ContactPicker { id in
                    showContacts = false
                    path.append(id)
                }
            }
        }
    }
}

struct ConversationRow: View {
    @Environment(ChatStore.self) private var store
    let conversation: Conversation

    var body: some View {
        HStack(spacing: 12) {
            AvatarView(ref: conversation.avatar, name: conversation.title, size: 52, isGroup: conversation.isGroup)
                .overlay(alignment: .topTrailing) {
                    if conversation.unread > 0 {
                        Text(conversation.unread > 99 ? "99+" : "\(conversation.unread)")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .frame(minWidth: 20, minHeight: 20)
                            .background(.red, in: .capsule)
                            .offset(x: 6, y: -6)
                    }
                }
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(conversation.title)
                        .font(.body.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if conversation.lastDate != .distantPast {
                        Text(TimeText.list(conversation.lastDate))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Text(conversation.lastPreview.replacingOccurrences(of: "\n", with: " "))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

/// 搜索时额外显示匹配的通讯录联系人
struct ContactSearchResults: View {
    @Environment(ChatStore.self) private var store
    let query: String
    let open: (String) -> Void

    var body: some View {
        let matches = store.contacts.values
            .filter { store.conversations[$0.id]?.lastDate ?? .distantPast == .distantPast }
            .filter { $0.displayName.localizedCaseInsensitiveContains(query) || $0.nickName.localizedCaseInsensitiveContains(query) }
            .sorted { $0.displayName < $1.displayName }
            .prefix(20)
        if !matches.isEmpty {
            Section("联系人") {
                ForEach(Array(matches)) { c in
                    Button { open(c.id) } label: {
                        HStack(spacing: 12) {
                            AvatarView(ref: c.avatar, name: c.displayName, size: 40, isGroup: c.isGroup)
                            Text(c.displayName).foregroundStyle(.primary)
                        }
                    }
                }
            }
        }
    }
}

/// 从通讯录选人发起聊天
struct ContactPicker: View {
    @Environment(ChatStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    let onPick: (String) -> Void

    private var list: [ChatContact] {
        store.contacts.values
            .filter { query.isEmpty || $0.displayName.localizedCaseInsensitiveContains(query) }
            .sorted { a, b in
                if a.isGroup != b.isGroup { return !a.isGroup }
                return a.displayName.localizedStandardCompare(b.displayName) == .orderedAscending
            }
    }

    var body: some View {
        NavigationStack {
            List(list) { c in
                Button { onPick(c.id) } label: {
                    HStack(spacing: 12) {
                        AvatarView(ref: c.avatar, name: c.displayName, size: 40, isGroup: c.isGroup)
                        VStack(alignment: .leading) {
                            Text(c.displayName).foregroundStyle(.primary)
                            if let r = c.remark, !r.isEmpty, r != c.nickName {
                                Text(c.nickName).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
            .navigationTitle("通讯录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", systemImage: "xmark") { dismiss() }
                }
            }
        }
    }
}
