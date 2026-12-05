import Foundation
import Observation

/// 轻量诊断日志：只记协议步骤的状态码和数量，便于远程排查登录/收发问题。
/// 不记录 skey、cookie、token、消息内容等敏感数据。
@MainActor
@Observable
final class DiagLog {
    static let shared = DiagLog()

    struct Line: Identifiable {
        let id = UUID()
        let date: Date
        let tag: String
        let text: String
    }

    private(set) var lines: [Line] = []
    private static let maxLines = 300

    func record(tag: String, text: String) {
        lines.append(Line(date: Date(), tag: tag, text: text))
        if lines.count > Self.maxLines { lines.removeFirst(lines.count - Self.maxLines) }
    }

    func clear() { lines.removeAll() }

    var plainText: String {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss.SSS"
        var out = "轻聊诊断日志 (\(lines.count) 行)\n"
        out += "设备 iOS \(ProcessInfo.processInfo.operatingSystemVersionString)\n\n"
        for l in lines {
            out += "\(fmt.string(from: l.date)) [\(l.tag)] \(l.text)\n"
        }
        return out
    }
}

/// 非隔离的全局便捷函数，供 actor 内部调用；内部跳到主线程写入。
func diag(_ tag: String, _ text: String) {
    Task { @MainActor in
        DiagLog.shared.record(tag: tag, text: text)
    }
}
