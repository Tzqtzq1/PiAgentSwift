import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 联网工具：抓取一个 URL 的文本内容。
/// iOS 沙箱允许网络访问（这是少数 iOS 上真正可用的 agent 工具之一），
/// 让 agent 从「只会算术」升级到能查真实信息。
///
/// 做了两件保护：
/// - 只允许 http/https，防止 file:// 之类的本地/协议越权。
/// - 截断超长响应，避免把几 MB 的 HTML 全塞进模型上下文。
public struct HTTPFetchTool: Tool {
    public let maxChars: Int

    public init(maxChars: Int = 4000) {
        self.maxChars = maxChars
    }

    public let name = "fetch_url"
    public let description = "抓取一个网页/接口 URL 的文本内容。当需要查询实时信息、读取网页或调用 HTTP 接口时使用。多个独立 URL 请在同一轮同时调用本工具，系统会并行抓取。"
    // 联网有隐私/安全影响，执行前询问用户。
    public var permission: ToolPermission { .ask }
    public var parametersSchema: JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object([
                "url": .object([
                    "type": .string("string"),
                    "description": .string("要抓取的完整 URL，必须以 http:// 或 https:// 开头"),
                ]),
            ]),
            "required": .array([.string("url")]),
        ])
    }

    public func execute(arguments: [String: JSONValue]) async throws -> ToolResult {
        guard let urlString = arguments["url"]?.stringValue else {
            throw ToolError.missingArgument("url")
        }
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw FetchError.invalidURL(urlString)
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("PiAgentSwift/0.1", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<400).contains(http.statusCode) {
            return ToolResult(text: "请求 \(urlString) 返回 HTTP \(http.statusCode)")
        }

        guard var text = String(data: data, encoding: .utf8) else {
            return ToolResult(text: "抓取成功，但内容不是可读文本（\(data.count) 字节）")
        }

        // 粗略去掉 HTML 标签，让喂给模型的内容更干净、更省 token。
        text = Self.stripHTML(text)
        if text.count > maxChars {
            text = String(text.prefix(maxChars)) + "\n…（内容已截断，共 \(text.count) 字）"
        }
        return ToolResult(text: text)
    }

    /// 极简 HTML 去标签：去掉 <script>/<style> 块和所有标签，压缩空白。
    static func stripHTML(_ html: String) -> String {
        var s = html
        for pattern in ["<script[^>]*>[\\s\\S]*?</script>", "<style[^>]*>[\\s\\S]*?</style>", "<[^>]+>"] {
            s = s.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        s = s.replacingOccurrences(of: "&nbsp;", with: " ")
             .replacingOccurrences(of: "&amp;", with: "&")
             .replacingOccurrences(of: "&lt;", with: "<")
             .replacingOccurrences(of: "&gt;", with: ">")
        // 压缩连续空白
        s = s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum FetchError: Error, LocalizedError {
    case invalidURL(String)
    public var errorDescription: String? {
        switch self {
        case .invalidURL(let u): return "无效或不被允许的 URL（仅支持 http/https）：\(u)"
        }
    }
}
