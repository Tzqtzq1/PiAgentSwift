import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// OpenAI 兼容的 LLM 客户端。对应 pi 的 packages/ai 里对 provider 的封装，
/// 但我们只做一件事：调 `/v1/chat/completions`（流式），解析出 assistant 消息。
///
/// 之所以选「OpenAI 兼容」而不是绑定某一家：因为 OpenAI 的 chat/completions
/// 已是事实标准 —— DeepSeek、Qwen、Kimi、本地 Ollama/LM Studio、以及你之前看的
/// Osaurus/InsForge 网关，全都暴露这个格式。换后端只要改 baseURL + model + apiKey。
public struct OpenAIClient: LLMClient {
    public let baseURL: URL
    public let apiKey: String
    public let model: String

    public init(baseURL: URL, apiKey: String, model: String) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
    }

    public func stream(
        systemPrompt: String,
        messages: [Message],
        tools: [any Tool],
        onTextDelta: @Sendable (String) -> Void
    ) async throws -> Message {
        var request = URLRequest(url: baseURL.appendingPathComponent("chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        let body = buildRequestBody(systemPrompt: systemPrompt, messages: messages, tools: tools)
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            var detail = ""
            if code == 400 {
                var bodyChunks: [String] = []
                for try await line in bytes.lines { bodyChunks.append(line) }
                let raw = bodyChunks.joined(separator: "\n")
                if let data = raw.data(using: .utf8),
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let err = json["error"] as? [String: Any],
                   let msg = err["message"] as? String {
                    detail = msg
                } else {
                    detail = String(raw.prefix(500))
                }
            }
            throw AgentError.httpError(code, detail: detail)
        }

        // 解析 SSE 流：每行 `data: {json}`，累积 text 和 tool_calls。
        var accumulatedText = ""
        var toolCallsByIndex: [Int: PartialToolCall] = [:]
        var finishReason: String?

        for try await line in bytes.lines {
            guard line.hasPrefix("data: ") else { continue }
            let payload = String(line.dropFirst(6))
            if payload == "[DONE]" { break }
            guard let data = payload.data(using: .utf8),
                  let chunk = try? JSONDecoder().decode(StreamChunk.self, from: data),
                  let choice = chunk.choices.first else { continue }

            if let content = choice.delta.content, !content.isEmpty {
                accumulatedText += content
                onTextDelta(content)
            }
            if let deltaCalls = choice.delta.tool_calls {
                for dc in deltaCalls {
                    let idx = dc.index
                    var partial = toolCallsByIndex[idx] ?? PartialToolCall()
                    if let id = dc.id { partial.id = id }
                    if let name = dc.function?.name { partial.name += name }
                    if let args = dc.function?.arguments { partial.arguments += args }
                    toolCallsByIndex[idx] = partial
                }
            }
            if let fr = choice.finish_reason { finishReason = fr }
        }

        // 组装最终 assistant 消息
        var content: [ContentPart] = []
        if !accumulatedText.isEmpty { content.append(.text(accumulatedText)) }

        for idx in toolCallsByIndex.keys.sorted() {
            let p = toolCallsByIndex[idx]!
            let argsDict = Self.parseArguments(p.arguments)
            content.append(.toolCall(ToolCall(
                id: p.id.isEmpty ? UUID().uuidString : p.id,
                name: p.name,
                arguments: argsDict
            )))
        }

        let stop: StopReason
        switch finishReason {
        case "tool_calls": stop = .toolCalls
        case "length": stop = .length
        default: stop = .endTurn
        }

        return Message(role: .assistant, content: content, stopReason: stop)
    }

    // MARK: - 请求体构造

    private func buildRequestBody(systemPrompt: String, messages: [Message], tools: [any Tool]) -> [String: Any] {
        var apiMessages: [[String: Any]] = [["role": "system", "content": systemPrompt]]

        // 按 tool_call_id 索引所有 toolResult，方便 assistant 消息后立刻附上
        var toolResultsByCallId: [String: Message] = [:]
        for m in messages where m.role == .toolResult {
            if let callId = m.toolCallId, !callId.isEmpty {
                toolResultsByCallId[callId] = m
            }
        }

        for m in messages {
            switch m.role {
            case .system:
                apiMessages.append(["role": "system", "content": m.text])
            case .user:
                apiMessages.append(Self.encodeUserMessage(m))
            case .assistant:
                var msg: [String: Any] = ["role": "assistant"]
                let textPart = m.assistantText
                let calls = m.toolCalls
                if !calls.isEmpty {
                    msg["tool_calls"] = calls.map { tc in
                        [
                            "id": tc.id,
                            "type": "function",
                            "function": [
                                "name": tc.name,
                                "arguments": Self.encodeArguments(tc.arguments),
                            ],
                        ] as [String: Any]
                    }
                    if !textPart.isEmpty { msg["content"] = textPart }
                } else {
                    msg["content"] = textPart.isEmpty ? "" : textPart
                }
                apiMessages.append(msg)
                // 紧跟 assistant 后面输出它对应的 tool results
                for tc in calls {
                    if let result = toolResultsByCallId[tc.id] {
                        apiMessages.append([
                            "role": "tool",
                            "tool_call_id": tc.id,
                            "content": result.text,
                        ])
                    }
                }
            case .toolResult:
                // 已在 assistant 分支里处理，跳过
                continue
            }
        }

        var body: [String: Any] = [
            "model": model,
            "messages": apiMessages,
            "stream": true,
        ]
        if !tools.isEmpty {
            body["tools"] = tools.map { $0.toOpenAISchema().toFoundationObject() }
        }
        return body
    }

    /// 纯文本仍发 string；带图则发 OpenAI/DeepSeek 视觉格式的 content 数组。
    private static func encodeUserMessage(_ m: Message) -> [String: Any] {
        let images = m.images
        if images.isEmpty {
            return ["role": "user", "content": m.text]
        }
        var parts: [[String: Any]] = []
        if !m.text.isEmpty {
            parts.append(["type": "text", "text": m.text])
        }
        for img in images {
            guard let url = ImagePayload.dataURL(fromPath: img.path) else { continue }
            parts.append([
                "type": "image_url",
                "image_url": ["url": url],
            ])
        }
        if parts.isEmpty {
            return ["role": "user", "content": m.text]
        }
        return ["role": "user", "content": parts]
    }

    // MARK: - 参数解析

    private static func parseArguments(_ raw: String) -> [String: JSONValue] {
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONDecoder().decode([String: JSONValue].self, from: data) else {
            return [:]
        }
        return obj
    }

    private static func encodeArguments(_ args: [String: JSONValue]) -> String {
        guard let data = try? JSONEncoder().encode(args),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }
}

// MARK: - SSE 流解析用的临时类型

private struct PartialToolCall {
    var id: String = ""
    var name: String = ""
    var arguments: String = ""
}

private struct StreamChunk: Decodable {
    let choices: [Choice]
    struct Choice: Decodable {
        let delta: Delta
        let finish_reason: String?
    }
    struct Delta: Decodable {
        let content: String?
        let tool_calls: [ToolCallDelta]?
    }
    struct ToolCallDelta: Decodable {
        let index: Int
        let id: String?
        let function: FunctionDelta?
    }
    struct FunctionDelta: Decodable {
        let name: String?
        let arguments: String?
    }
}

public enum AgentError: Error, LocalizedError {
    case httpError(Int, detail: String = "")
    public var errorDescription: String? {
        switch self {
        case .httpError(let code, let detail):
            let base: String
            switch code {
            case 400: base = "请求格式错误（400）"
            case 401: base = "模型认证失败（401）：API Key 可能错误或过期，请在设置里检查。"
            case 403: base = "无权限（403）：该 Key 可能没有此模型的访问权限。"
            case 404: base = "找不到接口（404）：Base URL 或模型名可能填错了。"
            case 429: base = "请求过于频繁或额度不足（429）：稍后再试或检查账户余额。"
            case 500...599: base = "模型服务端错误（\(code)）：对方服务暂时不可用，请稍后重试。"
            default: base = "LLM 请求失败，HTTP \(code)。"
            }
            return detail.isEmpty ? base : "\(base)\n\(detail)"
        }
    }
}
