import Foundation

/// agent 运行过程中向外发出的事件。对应 pi 的 AgentEvent。
/// UI 层订阅这些事件来实时更新界面（流式文本、工具执行状态等）。
public enum AgentEvent: Sendable {
    case agentStart
    case turnStart
    case messageStart(Message)
    /// 助手流式输出：新增的文本增量。
    case textDelta(String)
    case messageEnd(Message)
    case toolExecutionStart(toolCallId: String, toolName: String, args: [String: JSONValue])
    case toolExecutionEnd(toolCallId: String, toolName: String, result: String, isError: Bool)
    case agentEnd(messages: [Message])
    case error(String)
}

/// LLM 客户端协议。对应 pi 的 StreamFn —— agent loop 只依赖这个抽象，
/// 换模型/换 provider 只要换实现，loop 本身不动。
public protocol LLMClient: Sendable {
    /// 给定系统提示、历史消息、可用工具，流式返回一条 assistant 消息。
    /// - onTextDelta: 每收到一段文本增量就回调一次，供 UI 实时显示。
    func stream(
        systemPrompt: String,
        messages: [Message],
        tools: [any Tool],
        onTextDelta: @Sendable (String) -> Void
    ) async throws -> Message
}
