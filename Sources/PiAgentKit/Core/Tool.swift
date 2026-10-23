import Foundation

/// 工具执行返回的结果。对应 pi 的 AgentToolResult。
public struct ToolResult: Sendable {
    public let text: String
    /// 是否让 agent loop 在本轮工具执行后终止（对应 pi 的 result.terminate）。
    public let terminate: Bool

    public init(text: String, terminate: Bool = false) {
        self.text = text
        self.terminate = terminate
    }
}

/// 工具的权限级别。对应 OpenCode 的 per-tool allow/ask/deny。
public enum ToolPermission: String, Sendable {
    case allow   // 直接执行
    case ask     // 执行前询问用户
    case deny    // 禁止执行
}

/// 工具协议。对应 pi 的 AgentTool。
/// 一个工具 = 名字 + 描述 + 参数 schema + execute 实现。
public protocol Tool: Sendable {
    /// 工具名，模型通过它来调用。
    var name: String { get }
    /// 给模型看的描述，说明这个工具干什么、何时用。
    var description: String { get }
    /// 参数的 JSON Schema（OpenAI function calling 格式的 parameters 部分）。
    var parametersSchema: JSONValue { get }
    /// 权限级别。默认 allow；有副作用/隐私风险的工具应设为 ask。
    var permission: ToolPermission { get }
    /// 独占工具（共享 WebView / 可变 UI）。Agent 不会把它和别的工具并行。
    var exclusive: Bool { get }
    /// 真正执行。抛错会被 agent loop 捕获并作为错误结果回喂给模型。
    func execute(arguments: [String: JSONValue]) async throws -> ToolResult
}

/// 默认权限：allow（现有无副作用工具不必改）。
public extension Tool {
    var permission: ToolPermission { .allow }
    var exclusive: Bool { false }
}

/// 转成 OpenAI `tools` 数组里的一个元素。
extension Tool {
    func toOpenAISchema() -> JSONValue {
        .object([
            "type": .string("function"),
            "function": .object([
                "name": .string(name),
                "description": .string(description),
                "parameters": parametersSchema,
            ]),
        ])
    }
}
