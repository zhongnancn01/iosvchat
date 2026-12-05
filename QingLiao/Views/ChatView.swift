import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct ChatView: View {
    @Environment(ChatStore.self) private var store
    let conversationID: String

    @State private var draft = ""
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var preparingMedia = false
    @State private var viewer: ViewerItem?
    @FocusState private var inputFocused: Bool

    private var list: [ChatMessage] { store.messages[conversationID] ?? [] }
    private var isGroup: Bool { store.conversations[conversationID]?.isGroup ?? conversationID.hasPrefix("@@") }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { idx, m in
                        if showTime(at: idx) {
                            Text(TimeText.chat(m.date))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .padding(.top, 12)
                                .padding(.bottom, 4)
                        }
                        MessageRow(message: m, isGroup: isGroup, showSender: showSender(at: idx)) { item in
                            viewer = item
                        }
                        .id(m.id)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            .onChange(of: list.last?.id) { _, _ in
                withAnimation(.smooth) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: inputFocused) { _, focused in
                if focused {
                    Task {
                        try? await Task.sleep(for: .milliseconds(250))
                        withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { composer }
        }
        .navigationTitle(store.title(for: conversationID))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            store.activeConversation = conversationID
            store.markRead(conversationID)
        }
        .onDisappear {
            if store.activeConversation == conversationID { store.activeConversation = nil }
            store.markRead(conversationID)
        }
        .onChange(of: list.count) { _, _ in store.markRead(conversationID) }
        .onChange(of: pickerItems) { _, items in
            guard !items.isEmpty else { return }
            pickerItems = []
            Task { await sendPicked(items) }
        }
        .fullScreenCover(item: $viewer) { item in
            MediaViewer(item: item)
        }
    }

    // MARK: 输入栏

    private var composer: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(alignment: .bottom, spacing: 10) {
                PhotosPicker(selection: $pickerItems, maxSelectionCount: 9,
                             matching: .any(of: [.images, .videos]), preferredItemEncoding: .compatible) {
                    Group {
                        if preparingMedia {
                            ProgressView()
                        } else {
                            Image(systemName: "photo.on.rectangle.angled")
                                .font(.system(size: 19, weight: .medium))
                        }
                    }
                    .frame(width: 44, height: 44)
                    .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .disabled(preparingMedia)
                .accessibilityLabel("发送图片或视频")

                TextField("消息", text: $draft, axis: .vertical)
                    .lineLimit(1 ... 6)
                    .focused($inputFocused)
                    .submitLabel(.send)
                    .onSubmit(send)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .frame(minHeight: 44)
                    .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22))

                if !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button(action: send) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 18, weight: .bold))
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white)
                    .glassEffect(.regular.tint(Color.accentColor).interactive(), in: .circle)
                    .transition(.scale.combined(with: .opacity))
                    .accessibilityLabel("发送")
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
            .padding(.bottom, 8)
            .animation(.bouncy(duration: 0.3), value: draft.isEmpty)
        }
    }

    private func send() {
        let text = draft
        draft = ""
        store.sendText(text, to: conversationID)
    }

    private func sendPicked(_ items: [PhotosPickerItem]) async {
        preparingMedia = true
        defer { preparingMedia = false }
        for item in items {
            do {
                if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                    guard let movie = try await item.loadTransferable(type: PickedMovie.self) else { continue }
                    let prepared = try await MediaPrep.prepareVideo(at: movie.url)
                    store.sendMedia(prepared.data, fileName: "video.mp4", isVideo: true,
                                    thumbnail: prepared.thumbnail, to: conversationID)
                } else {
                    guard let data = try await item.loadTransferable(type: Data.self) else { continue }
                    let (jpeg, name) = MediaPrep.prepareImage(data)
                    store.sendMedia(jpeg, fileName: name, isVideo: false, thumbnail: nil, to: conversationID)
                }
            } catch {
                store.toast = "读取媒体失败：\(error.localizedDescription)"
            }
        }
    }

    // MARK: 分组规则

    private func showTime(at idx: Int) -> Bool {
        guard idx > 0 else { return true }
        return list[idx].date.timeIntervalSince(list[idx - 1].date) > 300
    }

    private func showSender(at idx: Int) -> Bool {
        guard isGroup, !list[idx].isOutgoing else { return false }
        guard idx > 0 else { return true }
        let prev = list[idx - 1]
        return prev.senderID != list[idx].senderID || showTime(at: idx)
    }
}

// MARK: - 消息行

struct ViewerItem: Identifiable {
    enum Kind { case image, video }
    var id: String { ref.cacheKey }
    var kind: Kind
    var ref: MediaRef
}

struct MessageRow: View {
    @Environment(ChatStore.self) private var store
    let message: ChatMessage
    let isGroup: Bool
    let showSender: Bool
    let open: (ViewerItem) -> Void

    var body: some View {
        if case let .system(text) = message.body {
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .glassEffect(.regular, in: .capsule)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity)
        } else {
            HStack(alignment: .top, spacing: 8) {
                if message.isOutgoing { Spacer(minLength: 56) }
                if isGroup, !message.isOutgoing {
                    let name = store.senderName(message) ?? ""
                    AvatarView(ref: store.contacts[message.senderID]?.avatar, name: name, size: 34)
                        .opacity(showSender ? 1 : 0)
                }
                if message.isOutgoing { statusIndicator }
                VStack(alignment: message.isOutgoing ? .trailing : .leading, spacing: 3) {
                    if showSender, let name = store.senderName(message) {
                        Text(name).font(.caption).foregroundStyle(.secondary).padding(.leading, 4)
                    }
                    content
                }
                if !message.isOutgoing { Spacer(minLength: 56) }
            }
            .padding(.vertical, showSender ? 4 : 1)
        }
    }

    @ViewBuilder
    private var statusIndicator: some View {
        switch message.state {
        case .sending:
            ProgressView().controlSize(.mini).frame(maxHeight: .infinity, alignment: .center)
        case .failed:
            Button { store.retry(message) } label: {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
            }
            .buttonStyle(.plain)
            .frame(maxHeight: .infinity, alignment: .center)
            .accessibilityLabel("发送失败，点按重试")
        case .sent:
            EmptyView()
        }
    }

    @ViewBuilder
    private var content: some View {
        switch message.body {
        case let .text(text):
            TextBubble(text: text, outgoing: message.isOutgoing)
        case let .image(ref, thumb, w, h):
            ImageBubble(ref: thumb ?? ref, width: w, height: h)
                .onTapGesture { open(ViewerItem(kind: .image, ref: ref)) }
        case let .voice(ref, ms, transcript, playable):
            VoiceBubble(id: message.id, ref: ref, durationMs: ms, transcript: transcript,
                        playable: playable, outgoing: message.isOutgoing)
        case let .video(ref, thumb, ms):
            VideoBubble(thumb: thumb, durationMs: ms)
                .onTapGesture { open(ViewerItem(kind: .video, ref: ref)) }
        case let .unsupported(text):
            TextBubble(text: text, outgoing: message.isOutgoing, muted: true)
        case .system:
            EmptyView()
        }
    }
}

struct BubbleBackground: ViewModifier {
    let outgoing: Bool

    func body(content: Content) -> some View {
        content
            .background(
                outgoing ? AnyShapeStyle(Color.accentColor.gradient) : AnyShapeStyle(Color(.secondarySystemBackground)),
                in: .rect(cornerRadius: 20, style: .continuous)
            )
    }
}

struct TextBubble: View {
    let text: String
    let outgoing: Bool
    var muted = false

    private var textStyle: AnyShapeStyle {
        if outgoing { return AnyShapeStyle(Color.white) }
        return muted ? AnyShapeStyle(HierarchicalShapeStyle.secondary) : AnyShapeStyle(HierarchicalShapeStyle.primary)
    }

    var body: some View {
        Text(text)
            .font(.body)
            .foregroundStyle(textStyle)
            .textSelection(.enabled)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .modifier(BubbleBackground(outgoing: outgoing))
            .contextMenu {
                Button("复制", systemImage: "doc.on.doc") { UIPasteboard.general.string = text }
            }
    }
}

struct ImageBubble: View {
    let ref: MediaRef
    let width: Int?
    let height: Int?

    private var size: CGSize {
        guard let w = width, let h = height, w > 0, h > 0 else { return CGSize(width: 180, height: 180) }
        let maxSide: CGFloat = 220
        let ratio = CGFloat(w) / CGFloat(h)
        return ratio >= 1
            ? CGSize(width: maxSide, height: max(80, maxSide / ratio))
            : CGSize(width: max(80, maxSide * ratio), height: maxSide)
    }

    var body: some View {
        RemoteImage(ref: ref, contentMode: .fill) {
            Rectangle().fill(.quaternary).overlay { ProgressView() }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(.rect(cornerRadius: 18, style: .continuous))
        .contentShape(.rect)
    }
}

struct VideoBubble: View {
    let thumb: MediaRef?
    let durationMs: Int

    var body: some View {
        RemoteImage(ref: thumb, contentMode: .fill) {
            Rectangle().fill(.black.opacity(0.8))
        }
        .frame(width: 200, height: 150)
        .clipShape(.rect(cornerRadius: 18, style: .continuous))
        .overlay {
            Image(systemName: "play.fill")
                .font(.title2)
                .foregroundStyle(.white)
                .frame(width: 52, height: 52)
                .glassEffect(.clear, in: .circle)
        }
        .overlay(alignment: .bottomTrailing) {
            if durationMs > 0 {
                Text(TimeText.duration(ms: durationMs))
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.4), in: .capsule)
                    .padding(8)
            }
        }
        .contentShape(.rect)
    }
}

struct VoiceBubble: View {
    @Environment(ChatStore.self) private var store
    @State private var player = AudioPlayer.shared
    let id: String
    let ref: MediaRef?
    let durationMs: Int
    let transcript: String?
    let playable: Bool
    let outgoing: Bool

    private var isPlaying: Bool { player.playingID == id }
    private var loading: Bool { player.loadingID == id }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                guard playable, let ref else { return }
                player.toggle(id: id) { try await store.loadMedia(ref) }
            } label: {
                HStack(spacing: 10) {
                    ZStack {
                        if loading {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: isPlaying ? "stop.fill" : "play.fill")
                        }
                    }
                    .frame(width: 20)
                    Image(systemName: "waveform")
                        .symbolEffect(.variableColor.iterative, isActive: isPlaying)
                    Text("\(max(1, durationMs / 1000))\"")
                        .font(.subheadline.monospacedDigit())
                }
                .frame(minWidth: CGFloat(min(200, 90 + durationMs / 1000 * 4)), alignment: .leading)
            }
            .buttonStyle(.plain)
            .disabled(!playable || ref == nil)

            if let transcript {
                Text(transcript).font(.footnote).opacity(0.85)
            } else if !playable {
                Text("这种语音格式暂时不能播放").font(.caption2).opacity(0.7)
            }
        }
        .foregroundStyle(outgoing ? AnyShapeStyle(Color.white) : AnyShapeStyle(HierarchicalShapeStyle.primary))
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .modifier(BubbleBackground(outgoing: outgoing))
    }
}
