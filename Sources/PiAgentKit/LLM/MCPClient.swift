import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 远程 MCP（Model Context Protocol）客户端。对应 OpenCode 的 mcp/。
///
/// 为什么只做「远程 URL 型」：MCP 有两种 transport——
///   - stdio（启动本地子进程）：iOS 沙箱禁止，做不了。
///   - Streamable HTTP（连一个 URL 端点）：iOS 上 URLSession 就能做。← 我们做这个
///
/// 协议本质是 JSON-RPC 2.0 over HTTP：
///   1. initialize —— 握手
///   2. tools/list —— 拿到远端提供的工具清单
///   3. tools/call —— 调用某个工具
/// 我们把每个远端工具包装成本地的 `Tool`，Agent 就能像用本地工具一样用它们。
public actor MCPClient {
    private let endpoint: URL
    private let headers: [String: String]
    private var nextId = 1
    private var sessionId: String?      // MCP 服务端可能通过 header 返回会话 id
    private var initialized = false

    public init(endpoint: URL, headers: [String: String] = [:]) {
        self.endpoint = endpoint
        self.headers = headers
    }

    /// 连接并拉取工具清单，包装成本地 Tool 返回。
    public func loadTools() async throws -> [any Tool] {
        try await initializeIfNeeded()
        let result = try await rpc(method: "tools/list", params: [:])
        guard case .object(let obj) = result,
              case .array(let toolsArr)? = obj["tools"] else {
            return []
        }
        var tools: [any Tool] = []
        for item in toolsArr {
            guard case .object(let t) = item,
                  let name = t["name"]?.stringValue else { continue }
            let desc = t["description"]?.stringValue ?? ""
            let schema = t["inputSchema"] ?? .object(["type": .string("object")])
            tools.append(MCPTool(client: self, name: name, description: desc, schema: schema))
        }
        return tools
    }

    /// 调用远端工具（供 MCPTool 回调）。
    func callTool(name: String, arguments: [String: JSONValue]) async throws -> String {
        try await initializeIfNeeded()
        let result = try await rpc(method: "tools/call", params: [
            "name": .string(name),
            "arguments": .object(arguments),
        ])
        // MCP 结果形如 { content: [{ type: "text", text: "..." }], ... }
        if case .object(let obj) = result, case .array(let content)? = obj["content"] {
            let texts = content.compactMap { part -> String? in
                if case .object(let p) = part { return p["text"]?.stringValue }
                return nil
            }
            if !texts.isEmpty { return texts.joined(separator: "\n") }
        }
        // 回退：把整个结果序列化出来
        if let data = try? JSONEncoder().encode(result), let s = String(data: data, encoding: .utf8) {
            return s
        }
        return "（工具无文本输出）"
    }

    // MARK: - 私有：握手与 JSON-RPC

    private func initializeIfNeeded() async throws {
        guard !initialized else { return }
        _ = try await rpc(method: "initialize", params: [
            "protocolVersion": .string("2025-06-18"),
            "capabilities": .object([:]),
            "clientInfo": .object(["name": .string("PiAgentSwift"), "version": .string("0.1")]),
        ])
        // 通知服务端初始化完成（notification 无需响应）
        _ = try? await rpc(method: "notifications/initialized", params: [:], isNotification: true)
        initialized = true
    }

    private func rpc(method: String, params: [String: JSONValue], isNotification: Bool = false) async throws -> JSONValue {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // MCP Streamable HTTP 要求客户端声明能接受 json 和 sse 两种响应
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if let sessionId { request.setValue(sessionId, forHTTPHeaderField: "Mcp-Session-Id") }
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }

        var payload: [String: Any] = ["jsonrpc": "2.0", "method": method]
        if !params.isEmpty { payload["params"] = JSONValue.object(params).toFoundationObject() }
        if !isNotification {
            payload["id"] = nextId
            nextId += 1
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse {
            // 抓取服务端分配的会话 id
            if let sid = http.value(forHTTPHeaderField: "Mcp-Session-Id") { sessionId = sid }
            guard (200..<300).contains(http.statusCode) else {
                throw MCPError.httpError(http.statusCode)
            }
        }
        if isNotification { return .null }

        // 响应可能是纯 JSON，也可能是 SSE（text/event-stream）。统一提取出 JSON 体。
        let jsonData = Self.extractJSON(from: data)
        let decoded = try JSONDecoder().decode(RPCResponse.self, from: jsonData)
        if let err = decoded.error {
            throw MCPError.rpcError(err.message)
        }
        return decoded.result ?? .null
    }

    /// 若响应是 SSE（text/event-stream），抽出 `data:` 行里的 JSON；否则原样返回。
    /// 注意 SSE 用 CRLF 换行，必须按 \r\n 归一，否则残留的 \r 会破坏 JSON 解析。
    private static func extractJSON(from data: Data) -> Data {
        guard let text = String(data: data, encoding: .utf8),
              text.contains("data:") else { return data }
        // 归一换行，再按行找 data: 负载。取最后一个非空 data 行。
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var payload: String?
        for line in normalized.split(separator: "\n") where line.hasPrefix("data:") {
            let json = line.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
            if !json.isEmpty { payload = json }
        }
        if let payload, let d = payload.data(using: .utf8) { return d }
        return data
    }
}

private struct RPCResponse: Decodable {
    let result: JSONValue?
    let error: RPCError?
    struct RPCError: Decodable { let message: String }
}

public enum MCPError: Error, LocalizedError {
    case httpError(Int)
    case rpcError(String)
    public var errorDescription: String? {
        switch self {
        case .httpError(let c): return "MCP 请求失败，HTTP \(c)"
        case .rpcError(let m): return "MCP 错误：\(m)"
        }
    }
}

/// 把一个远端 MCP 工具包装成本地 Tool。
public struct MCPTool: Tool {
    private let client: MCPClient
    public let name: String
    public let description: String
    private let schema: JSONValue

    init(client: MCPClient, name: String, description: String, schema: JSONValue) {
        self.client = client
        self.name = name
        self.description = description
        self.schema = schema
    }

    public var parametersSchema: JSONValue { schema }
    // 远端 MCP 工具会访问外部服务，执行前询问用户。
    public var permission: ToolPermission { .ask }

    public func execute(arguments: [String: JSONValue]) async throws -> ToolResult {
        let text = try await client.callTool(name: name, arguments: arguments)
        return ToolResult(text: text)
    }
}
