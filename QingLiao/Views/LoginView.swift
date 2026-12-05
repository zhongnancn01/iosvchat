import Photos
import SwiftUI

struct LoginView: View {
    @Environment(ChatStore.self) private var store
    @Environment(\.openURL) private var openURL
    @State private var showSettings = false
    @State private var showLog = false
    @State private var savedHint: String?

    private var state: ChatStore.LoginState {
        if case let .login(s) = store.phase { return s }
        return .init(message: "正在连接…")
    }

    var body: some View {
        NavigationStack {
            ZStack {
                background
                ScrollView {
                    VStack(spacing: 28) {
                        header
                        backendPicker
                        qrCard
                        actions
                        footnote
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 32)
                    .frame(maxWidth: 520)
                    .frame(maxWidth: .infinity)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("登录设置", systemImage: "slider.horizontal.3") { showSettings = true }
                }
            }
            .sheet(isPresented: $showSettings) { LoginSettingsSheet() }
            .sheet(isPresented: $showLog) { DiagLogView() }
        }
    }

    private var background: some View {
        LinearGradient(
            colors: [Color.accentColor.opacity(0.35), Color.cyan.opacity(0.18), Color(.systemBackground)],
            startPoint: .topLeading, endPoint: .bottom
        )
        .ignoresSafeArea()
    }

    private var header: some View {
        VStack(spacing: 10) {
            Image(systemName: "bubble.left.and.text.bubble.right.fill")
                .font(.system(size: 44, weight: .medium))
                .foregroundStyle(.tint)
                .frame(width: 88, height: 88)
                .glassEffect(.regular.tint(Color.accentColor.opacity(0.15)), in: .rect(cornerRadius: 26))
            Text("轻聊").font(.largeTitle.bold())
            Text("只做文字、图片、视频和语音").font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private var backendPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("连接方式", selection: Binding(
                get: { store.backendKind },
                set: { kind in Task { await store.switchBackend(to: kind) } }
            )) {
                ForEach(BackendKind.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Text(store.backendKind.subtitle)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
        }
    }

    private var qrCard: some View {
        VStack(spacing: 16) {
            ZStack {
                if state.waitingConfirm {
                    Image(systemName: "iphone.gen3.radiowaves.left.and.right")
                        .font(.system(size: 64))
                        .foregroundStyle(.tint)
                        .symbolEffect(.pulse)
                } else if let content = state.qrContent, let img = QRCode.image(for: content) {
                    Image(uiImage: img)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .padding(14)
                        .background(.white, in: .rect(cornerRadius: 18))
                        .blur(radius: state.scanned ? 6 : 0)
                        .overlay {
                            if state.scanned {
                                VStack(spacing: 10) {
                                    if let d = state.scannedAvatar, let ui = UIImage(data: d) {
                                        Image(uiImage: ui).resizable().frame(width: 64, height: 64)
                                            .clipShape(.rect(cornerRadius: 16))
                                    } else {
                                        Image(systemName: "checkmark.circle.fill").font(.system(size: 52))
                                            .foregroundStyle(.green)
                                    }
                                    Text("已扫码").font(.headline)
                                }
                                .padding(20)
                                .glassEffect(.regular, in: .rect(cornerRadius: 22))
                            }
                        }
                } else {
                    ProgressView().controlSize(.large)
                }
            }
            .frame(width: 240, height: 240)
            .animation(.smooth, value: state.scanned)

            if let msg = state.message {
                Text(msg).font(.callout.weight(.medium))
            }
            if let err = state.error {
                Text(err)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .glassEffect(.regular, in: .rect(cornerRadius: 32))
    }

    @ViewBuilder
    private var actions: some View {
        GlassEffectContainer(spacing: 12) {
            VStack(spacing: 12) {
                if let content = state.qrContent, !state.scanned, let img = QRCode.image(for: content) {
                    HStack(spacing: 12) {
                        Button {
                            saveToPhotos(img)
                        } label: {
                            Label("存到相册", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glass)

                        ShareLink(item: Image(uiImage: img), preview: SharePreview("登录二维码", image: Image(uiImage: img))) {
                            Label("分享", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glass)
                    }
                    .controlSize(.large)

                    if let url = state.openableURL {
                        Button {
                            openURL(url)
                        } label: {
                            Label("在微信中打开", systemImage: "arrow.up.forward.app").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glassProminent)
                        .controlSize(.large)
                    }
                }
                if state.error != nil || (state.qrContent == nil && !state.waitingConfirm && state.message == nil) {
                    Button {
                        Task { await store.restart() }
                    } label: {
                        Label("重试", systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                }
                if state.error != nil {
                    Button {
                        showLog = true
                    } label: {
                        Label("查看诊断日志", systemImage: "doc.text.magnifyingglass").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                }
            }
        }
        if let savedHint {
            Text(savedHint).font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var footnote: some View {
        Text(store.backendKind == .web
             ? "微信和本 App 在同一台手机上时：先把二维码存到相册，再用微信「扫一扫」→ 右上角相册识别；或用另一台设备显示二维码。登录过一次后，下次可以直接在手机上点确认。"
             : "扫码后，微信里会多出一个 ClawBot 联系人。别人（或你自己的小号）发给 ClawBot 的消息会出现在这里，你可以在这里回复。")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
    }

    private func saveToPhotos(_ image: UIImage) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                Task { @MainActor in savedHint = "没有相册写入权限" }
                return
            }
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            } completionHandler: { ok, _ in
                Task { @MainActor in savedHint = ok ? "已保存，打开微信扫一扫 → 相册选择它" : "保存失败" }
            }
        }
    }
}

/// 网页版的高级登录选项
struct LoginSettingsSheet: View {
    @Environment(ChatStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            Form {
                Section {
                    Toggle("UOS 桌面模式", isOn: $store.uosMode)
                    if store.uosMode {
                        LabeledContent("客户端版本号") {
                            TextField("2.0.0", text: $store.clientVersion)
                                .multilineTextAlignment(.trailing)
                                .font(.footnote.monospaced())
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text("extspam").font(.footnote).foregroundStyle(.secondary)
                            TextField("粘贴 extspam", text: $store.extspam, axis: .vertical)
                                .font(.footnote.monospaced())
                                .lineLimit(3 ... 8)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                    }
                } header: {
                    Text("网页版")
                } footer: {
                    Text("账号被提示「不允许登录网页微信」时打开此开关，登录会模拟 UOS/Linux 桌面版微信。\n\n如果登录时提示「当前微信版本过低」，说明 extspam 生效了、但版本号太旧——请把「客户端版本号」改成和你这份 extspam 配套的值（和 extspam 来自同一个开源项目的同一处，常见如 2.0.0、3.1.3 等）。extspam 和版本号必须成对使用。")
                }
                Section {
                    LabeledContent("连接方式", value: store.backendKind.title)
                } footer: {
                    Text("网页版协议：可以和所有好友、群聊收发消息，但属于非官方客户端，有被限制的可能。\niLink Bot：腾讯官方 Bot 接口，风险最低，但只能收发「发给 ClawBot」的消息，看不到你原有的聊天。")
                }
            }
            .navigationTitle("登录设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", systemImage: "checkmark") {
                        dismiss()
                        if store.backendKind == .web { Task { await store.restart() } }
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
