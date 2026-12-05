import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 很薄的一层 URLSession 封装，带 Cookie 存取和「不跟随重定向」。
final class HTTP: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let cookies: HTTPCookieStorage
    private(set) var session: URLSession!
    let userAgent: String

    init(userAgent: String, cookieStorage: HTTPCookieStorage = .shared) {
        self.userAgent = userAgent
        self.cookies = cookieStorage
        super.init()
        let config = URLSessionConfiguration.default
        config.httpCookieStorage = cookieStorage
        config.httpCookieAcceptPolicy = .always
        config.httpShouldSetCookies = true
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 600
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    struct Response: Sendable {
        var data: Data
        var status: Int
        var headers: [String: String]
        var text: String { String(decoding: data, as: UTF8.self) }

        func header(_ name: String) -> String? {
            headers.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
    }

    /// 标记为不跟随重定向的请求
    static let noRedirectHeader = "X-QL-No-Redirect"

    func send(_ request: URLRequest) async throws -> Response {
        var request = request
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw BackendError("无效的网络响应") }
        var headers: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            headers["\(k)"] = "\(v)"
        }
        return Response(data: data, status: http.statusCode, headers: headers)
    }

    func get(_ url: URL, headers: [String: String] = [:], timeout: TimeInterval = 60) async throws -> Response {
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "GET"
        headers.forEach { req.setValue($0.value, forHTTPHeaderField: $0.key) }
        return try await send(req)
    }

    func postJSON(_ url: URL, json: Any, headers: [String: String] = [:], timeout: TimeInterval = 60) async throws -> Response {
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "POST"
        let body = try JSONSerialization.data(withJSONObject: json, options: [])
        req.httpBody = body
        req.setValue("application/json;charset=UTF-8", forHTTPHeaderField: "Content-Type")
        headers.forEach { req.setValue($0.value, forHTTPHeaderField: $0.key) }
        return try await send(req)
    }

    // MARK: URLSessionTaskDelegate

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        if task.originalRequest?.value(forHTTPHeaderField: HTTP.noRedirectHeader) != nil {
            completionHandler(nil)
        } else {
            completionHandler(request)
        }
    }

    // MARK: Cookie 持久化

    func exportCookies() -> Data? {
        let list = (cookies.cookies ?? []).filter { $0.domain.hasSuffix("qq.com") }.compactMap { cookie -> [String: Any]? in
            guard let props = cookie.properties else { return nil }
            var out: [String: Any] = [:]
            for (k, v) in props {
                if let d = v as? Date { out[k.rawValue] = d.timeIntervalSince1970; out["__date_" + k.rawValue] = true }
                else { out[k.rawValue] = v }
            }
            return out
        }
        return try? JSONSerialization.data(withJSONObject: list.map { $0.mapValues { "\($0)" } })
    }

    func importCookies(_ data: Data) {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: String]] else { return }
        for raw in list {
            var props: [HTTPCookiePropertyKey: Any] = [:]
            for (k, v) in raw where !k.hasPrefix("__date_") {
                if raw["__date_" + k] != nil, let t = Double(v) {
                    props[HTTPCookiePropertyKey(k)] = Date(timeIntervalSince1970: t)
                } else {
                    props[HTTPCookiePropertyKey(k)] = v
                }
            }
            if let c = HTTPCookie(properties: props) { cookies.setCookie(c) }
        }
    }

    func cookieValue(_ name: String) -> String? {
        cookies.cookies?.first { $0.name == name }?.value
    }

    /// 只清 qq.com 下的 cookie（两个后端共用系统的 cookie 存储）
    func clearCookies() {
        cookies.cookies?.filter { $0.domain.hasSuffix("qq.com") }.forEach { cookies.deleteCookie($0) }
    }
}

// MARK: - 简单的 multipart/form-data

struct MultipartForm {
    let boundary = "----QingLiaoFormBoundary\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
    private(set) var body = Data()

    mutating func add(_ name: String, _ value: String) {
        body.append("--\(boundary)\r\n")
        body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
        body.append(value)
        body.append("\r\n")
    }

    mutating func addFile(_ name: String, fileName: String, mime: String, data: Data) {
        body.append("--\(boundary)\r\n")
        body.append("Content-Disposition: form-data; name=\"\(name)\"; filename=\"\(fileName)\"\r\n")
        body.append("Content-Type: \(mime)\r\n\r\n")
        body.append(data)
        body.append("\r\n")
    }

    func finished() -> Data {
        var d = body
        d.append("--\(boundary)--\r\n")
        return d
    }

    var contentType: String { "multipart/form-data; boundary=\(boundary)" }
}

extension Data {
    mutating func append(_ string: String) { append(Data(string.utf8)) }

    var hexString: String { map { String(format: "%02x", $0) }.joined() }

    init?(hex: String) {
        let chars = Array(hex.utf8)
        guard chars.count % 2 == 0 else { return nil }
        var out = Data(capacity: chars.count / 2)
        func nibble(_ c: UInt8) -> UInt8? {
            switch c {
            case 48 ... 57: c - 48
            case 65 ... 70: c - 55
            case 97 ... 102: c - 87
            default: nil
            }
        }
        var i = 0
        while i < chars.count {
            guard let hi = nibble(chars[i]), let lo = nibble(chars[i + 1]) else { return nil }
            out.append(hi << 4 | lo)
            i += 2
        }
        self = out
    }

    static func random(count: Int) -> Data {
        Data((0 ..< count).map { _ in UInt8.random(in: 0 ... 255) })
    }
}

extension String {
    /// 用于 URL 查询参数值的百分号编码（比 urlQueryAllowed 更严格，会编码 + & = 等）
    var urlQueryEncoded: String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return addingPercentEncoding(withAllowedCharacters: allowed) ?? self
    }

    func firstMatch(_ pattern: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return nil }
        let ns = self as NSString
        guard let m = re.firstMatch(in: self, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges > 1,
              m.range(at: 1).location != NSNotFound else { return nil }
        return ns.substring(with: m.range(at: 1))
    }
}

extension Date {
    var msTimestamp: Int64 { Int64(timeIntervalSince1970 * 1000) }
}
