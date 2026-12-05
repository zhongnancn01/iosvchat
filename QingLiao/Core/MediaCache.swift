import Foundation

/// 媒体磁盘缓存（Caches 目录，系统空间不足时可被清理）+ 内存缓存。
final class MediaCache: @unchecked Sendable {
    static let shared = MediaCache()

    private let memory = NSCache<NSString, NSData>()
    private let directory: URL

    init() {
        directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("media", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        memory.totalCostLimit = 64 * 1024 * 1024
    }

    func fileURL(for key: String, ext: String? = nil) -> URL {
        let name = key.stableHash + "-" + String(key.count)
        return directory.appendingPathComponent(ext.map { "\(name).\($0)" } ?? name)
    }

    func data(for key: String) -> Data? {
        if let d = memory.object(forKey: key as NSString) { return d as Data }
        guard let d = try? Data(contentsOf: fileURL(for: key)) else { return nil }
        memory.setObject(d as NSData, forKey: key as NSString, cost: d.count)
        return d
    }

    func store(_ data: Data, for key: String) {
        memory.setObject(data as NSData, forKey: key as NSString, cost: data.count)
        try? data.write(to: fileURL(for: key), options: .atomic)
    }

    /// AVPlayer 需要带扩展名的文件
    func playableFile(for key: String, ext: String) -> URL? {
        let url = fileURL(for: key, ext: ext)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        guard let d = data(for: key) else { return nil }
        try? d.write(to: url, options: .atomic)
        return url
    }

    func clear() {
        memory.removeAllObjects()
        try? FileManager.default.removeItem(at: directory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    var sizeInBytes: Int {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
}
