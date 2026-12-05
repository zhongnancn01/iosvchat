import AVFoundation
import AVKit
import CoreTransferable
import Photos
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 选中的视频

struct PickedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let dest = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension)
            try FileManager.default.copyItem(at: received.file, to: dest)
            return PickedMovie(url: dest)
        }
    }
}

// MARK: - 发送前处理

enum MediaPrep {
    /// 统一转成 JPEG（HEIC 在网页版收不了），长边不超过 2560。GIF 原样发送。
    static func prepareImage(_ data: Data) -> (Data, String) {
        if data.starts(with: [0x47, 0x49, 0x46]) { return (data, "image.gif") }
        guard let image = UIImage(data: data) else { return (data, "image.jpg") }
        let maxSide: CGFloat = 2560
        let size = image.size
        var output = image
        if max(size.width, size.height) > maxSide {
            let scale = maxSide / max(size.width, size.height)
            let newSize = CGSize(width: size.width * scale, height: size.height * scale)
            let format = UIGraphicsImageRendererFormat.default()
            format.scale = 1
            output = UIGraphicsImageRenderer(size: newSize, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: newSize))
            }
        }
        return (output.jpegData(compressionQuality: 0.85) ?? data, "image.jpg")
    }

    struct PreparedVideo {
        var data: Data
        var thumbnail: Data?
    }

    /// 转成 H.264 MP4（中等画质），并截一帧做缩略图。
    static func prepareVideo(at url: URL) async throws -> PreparedVideo {
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)

        var thumbData: Data?
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 480)
        if let result = try? await generator.image(at: .zero) {
            thumbData = UIImage(cgImage: result.image).jpegData(compressionQuality: 0.7)
        }

        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: out) }
        if let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPreset1280x720) {
            session.shouldOptimizeForNetworkUse = true
            try await session.export(to: out, as: .mp4)
            return PreparedVideo(data: try Data(contentsOf: out), thumbnail: thumbData)
        }
        return PreparedVideo(data: try Data(contentsOf: url), thumbnail: thumbData)
    }
}

// MARK: - 语音播放

@MainActor
@Observable
final class AudioPlayer: NSObject, AVAudioPlayerDelegate {
    static let shared = AudioPlayer()

    private(set) var playingID: String?
    private(set) var loadingID: String?
    private var player: AVAudioPlayer?

    func toggle(id: String, load: @escaping () async throws -> Data) {
        if playingID == id {
            stop()
            return
        }
        stop()
        loadingID = id
        Task {
            defer { if loadingID == id { loadingID = nil } }
            do {
                let data = try await load()
                guard loadingID == id else { return }
                try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
                try AVAudioSession.sharedInstance().setActive(true)
                let p = try AVAudioPlayer(data: data)
                p.delegate = self
                p.play()
                player = p
                playingID = id
            } catch {
                playingID = nil
            }
        }
    }

    func stop() {
        player?.stop()
        player = nil
        playingID = nil
        loadingID = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.playingID = nil
            self.player = nil
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}

// MARK: - 全屏查看图片、视频

struct MediaViewer: View {
    @Environment(ChatStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let item: ViewerItem

    @State private var image: UIImage?
    @State private var player: AVPlayer?
    @State private var error: String?
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var saved = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .offset(offset)
                    .gesture(
                        MagnifyGesture()
                            .onChanged { scale = max(1, lastScale * $0.magnification) }
                            .onEnded { _ in lastScale = scale; if scale == 1 { offset = .zero } }
                            .simultaneously(with: DragGesture()
                                .onChanged { v in
                                    if scale > 1 { offset = v.translation } else { offset = CGSize(width: 0, height: max(0, v.translation.height)) }
                                }
                                .onEnded { v in
                                    if scale == 1, v.translation.height > 120 { dismiss() } else if scale == 1 { withAnimation { offset = .zero } }
                                })
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.smooth) {
                            scale = scale > 1 ? 1 : 2.5
                            lastScale = scale
                            offset = .zero
                        }
                    }
                    .ignoresSafeArea()
            } else if let player {
                VideoPlayer(player: player)
                    .ignoresSafeArea()
                    .onAppear { player.play() }
            } else if let error {
                ContentUnavailableView("加载失败", systemImage: "exclamationmark.triangle", description: Text(error))
                    .foregroundStyle(.white)
            } else {
                ProgressView().tint(.white).controlSize(.large)
            }
        }
        .overlay(alignment: .top) {
            GlassEffectContainer {
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.headline).frame(width: 44, height: 44)
                    }
                    .glassEffect(.regular.interactive(), in: .circle)
                    Spacer()
                    if image != nil || player != nil {
                        Button { save() } label: {
                            Image(systemName: saved ? "checkmark" : "square.and.arrow.down")
                                .font(.headline).frame(width: 44, height: 44)
                        }
                        .glassEffect(.regular.interactive(), in: .circle)
                        .disabled(saved)
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .padding(.horizontal, 20)
            }
        }
        .statusBarHidden()
        .task { await load() }
        .onDisappear { player?.pause() }
    }

    private func load() async {
        do {
            let data = try await store.loadMedia(item.ref)
            switch item.kind {
            case .image:
                guard let img = UIImage(data: data) else { throw BackendError("图片无法解码") }
                image = img
            case .video:
                guard let url = MediaCache.shared.playableFile(for: item.ref.cacheKey, ext: "mp4") else {
                    throw BackendError("视频无法读取")
                }
                try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
                player = AVPlayer(url: url)
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func save() {
        let ref = item.ref
        let kind = item.kind
        let img = image
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else { return }
            PHPhotoLibrary.shared().performChanges {
                if kind == .image, let img {
                    PHAssetChangeRequest.creationRequestForAsset(from: img)
                } else if let url = MediaCache.shared.playableFile(for: ref.cacheKey, ext: "mp4") {
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                }
            } completionHandler: { ok, _ in
                Task { @MainActor in saved = ok }
            }
        }
    }
}
