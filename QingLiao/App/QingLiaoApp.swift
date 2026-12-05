import SwiftUI

@main
struct QingLiaoApp: App {
    @State private var store = ChatStore()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .task { store.start() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background { store.saveNow() }
                }
        }
    }
}

struct RootView: View {
    @Environment(ChatStore.self) private var store

    var body: some View {
        Group {
            switch store.phase {
            case .ready:
                ConversationListView()
                    .transition(.opacity)
            case .idle, .login:
                LoginView()
                    .transition(.opacity)
            }
        }
        .animation(.smooth, value: store.phase == .ready)
        .overlay(alignment: .top) { ToastView() }
    }
}

struct ToastView: View {
    @Environment(ChatStore.self) private var store

    var body: some View {
        if let text = store.toast {
            Text(text)
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .glassEffect(.regular, in: .capsule)
                .padding(.top, 8)
                .padding(.horizontal, 24)
                .transition(.move(edge: .top).combined(with: .opacity))
                .task(id: text) {
                    try? await Task.sleep(for: .seconds(3))
                    withAnimation { store.toast = nil }
                }
                .onTapGesture { withAnimation { store.toast = nil } }
        }
    }
}
