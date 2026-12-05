import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

// MARK: - 二维码

enum QRCode {
    static func image(for text: String, scale: CGFloat = 12) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: scale, y: scale)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }
}

// MARK: - 图片加载

@MainActor
final class ImageMemoryCache {
    static let shared = ImageMemoryCache()
    private let cache = NSCache<NSString, UIImage>()
    func get(_ key: String) -> UIImage? { cache.object(forKey: key as NSString) }
    func set(_ img: UIImage, _ key: String) { cache.setObject(img, forKey: key as NSString) }
}

/// 根据 MediaRef 异步加载并显示图片。
struct RemoteImage<Placeholder: View>: View {
    @Environment(ChatStore.self) private var store
    let ref: MediaRef?
    var contentMode: ContentMode = .fill
    @ViewBuilder var placeholder: () -> Placeholder
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
            } else {
                placeholder()
            }
        }
        .task(id: ref) { await load() }
    }

    private func load() async {
        guard let ref else { image = nil; return }
        if let img = ImageMemoryCache.shared.get(ref.cacheKey) { image = img; return }
        guard let data = try? await store.loadMedia(ref) else { return }
        let decoded = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let img = UIImage(data: data) else { return nil }
            return img.preparingForDisplay() ?? img
        }.value
        if let decoded {
            ImageMemoryCache.shared.set(decoded, ref.cacheKey)
            image = decoded
        }
    }
}

// MARK: - 头像

struct AvatarView: View {
    let ref: MediaRef?
    let name: String
    var size: CGFloat = 48
    var isGroup = false

    var body: some View {
        RemoteImage(ref: ref) {
            ZStack {
                LinearGradient(colors: gradient, startPoint: .topLeading, endPoint: .bottomTrailing)
                if isGroup {
                    Image(systemName: "person.2.fill")
                        .font(.system(size: size * 0.38))
                        .foregroundStyle(.white)
                } else {
                    Text(String(name.trimmingCharacters(in: .whitespaces).prefix(1)))
                        .font(.system(size: size * 0.42, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: size * 0.28, style: .continuous))
    }

    private var gradient: [Color] {
        let palettes: [[Color]] = [
            [.mint, .teal], [.blue, .indigo], [.orange, .pink], [.purple, .indigo],
            [.green, .mint], [.cyan, .blue], [.pink, .red], [.yellow, .orange],
        ]
        let idx = Int((UInt64(name.stableHash, radix: 16) ?? 0) % UInt64(palettes.count))
        return palettes[idx]
    }
}

// MARK: - 时间格式

enum TimeText {
    static func list(_ date: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return date.formatted(.dateTime.hour().minute()) }
        if cal.isDateInYesterday(date) { return "昨天" }
        if let days = cal.dateComponents([.day], from: date, to: Date()).day, days < 7 {
            return date.formatted(.dateTime.weekday(.wide))
        }
        return date.formatted(.dateTime.year(.twoDigits).month(.twoDigits).day(.twoDigits))
    }

    static func chat(_ date: Date) -> String {
        let cal = Calendar.current
        let time = date.formatted(.dateTime.hour().minute())
        if cal.isDateInToday(date) { return time }
        if cal.isDateInYesterday(date) { return "昨天 \(time)" }
        return date.formatted(.dateTime.month().day()) + " " + time
    }

    static func duration(ms: Int) -> String {
        let s = max(0, ms / 1000)
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
