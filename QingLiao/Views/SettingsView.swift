import SwiftUI

struct SettingsView: View {
    @Environment(ChatStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var cacheSize = 0
    @State private var confirmLogout = false
    @State private var confirmClear = false
    @State private var showLog = false

    var body: some View {
        NavigationStack {
            Form {
                if let me = store.me {
                    Section {
                        HStack(spacing: 14) {
                            AvatarView(ref: me.avatar, name: me.name, size: 60)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(me.name.isEmpty ? "已登录" : me.name).font(.title3.weight(.semibold))
                                Text(store.backendKind.title).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }

                Section {
                    Picker("连接方式", selection: Binding(
                        get: { store.backendKind },
                        set: { kind in
                            dismiss()
                            Task { await store.switchBackend(to: kind) }
                        }
                    )) {
                        ForEach(BackendKind.allCases) { k in
                            VStack(alignment: .leading) {
                                Text(k.title)
                                Text(k.subtitle).font(.caption).foregroundStyle(.secondary)
                            }
                            .tag(k)
                        }
                    }
                    .pickerStyle(.inline)
                } header: {
                    Text("连接方式")
                } footer: {
                    Text("切换后需要重新扫码。两种方式的聊天记录分开保存。")
                }

                Section("存储") {
                    LabeledContent("媒体缓存", value: ByteCountFormatter.string(fromByteCount: Int64(cacheSize), countStyle: .file))
                    Button("清除媒体缓存") {
                        MediaCache.shared.clear()
                        cacheSize = 0
                    }
                    Button("清除聊天记录", role: .destructive) { confirmClear = true }
                }

                Section {
                    Button("诊断日志", systemImage: "doc.text.magnifyingglass") { showLog = true }
                }

                Section {
                    Button("退出登录", role: .destructive) { confirmLogout = true }
                } footer: {
                    Text("App 在后台时系统会暂停收消息，回到前台后会自动补收。")
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", systemImage: "checkmark") { dismiss() }
                }
            }
            .task { cacheSize = MediaCache.shared.sizeInBytes }
            .sheet(isPresented: $showLog) { DiagLogView() }
            .confirmationDialog("确定退出登录？", isPresented: $confirmLogout, titleVisibility: .visible) {
                Button("退出登录", role: .destructive) {
                    dismiss()
                    Task { await store.logout() }
                }
            }
            .confirmationDialog("清除所有本地聊天记录？", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("清除", role: .destructive) { store.clearHistory() }
            }
        }
    }
}
