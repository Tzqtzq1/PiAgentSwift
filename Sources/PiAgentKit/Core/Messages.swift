import Foundation

/// 对话中的一条消息。对应 pi 的 AgentMessage。
/// 我们保留 pi 的四种角色：system / user / assistant / toolResult。
public enum Role: String, Codable, Sendable {
    case system
    case user
    case assistant
    case toolResult
}

/// 助手消息里的一段内容。助手要么输出文本，要么发起一次工具调用。
/// 用户消息还可以带本地图片（发给视觉模型）。
public enum ContentPart: Sendable {
    case text(String)
    case toolCall(ToolCall)
    case image(ImageContent)
}

/// 用户消息里的一张本地图片。发给云端时再编码成 data URL，会话里只存路径。
public struct ImageContent: Sendable, Equatable {
    public let path: String
    public let mimeType: String

    public init(path: String, mimeType: String = "image/jpeg") {
        self.path = path
        self.mimeType = mimeType
    }

    public static func mimeType(forPath path: String) -> String {
        switch URL(fileURLWithPath: path).pathExtension.lowercased() {
        case "png": return "image/png"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "heic", "heif": return "image/heic"
        default: return "image/jpeg"
        }
    }
}

/// 模型发起的一次工具调用请求。对应 pi 的 AgentToolCall。
public struct ToolCall: Sendable, Identifiable {
    public let id: String
    public let name: String
    public let arguments: [String: JSONValue]

    public init(id: String, name: String, arguments: [String: JSONValue]) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }
}

/// 停止原因。对应 pi 的 stopReason。
public enum StopReason: String, Sendable {
    case endTurn      // 正常结束（没有再调工具）
    case toolCalls    // 因为要调工具而暂停
    case length       // 被 token 上限截断
    case error
    case aborted
}

/// 一条对话消息。为了简单，用一个结构体统一表达四种角色。
public struct Message: Sendable, Identifiable {
    public let id: String
    public var role: Role
    /// user/system/toolResult 用纯文本；assistant 用 content parts。
    public var text: String
    public var content: [ContentPart]
    public var stopReason: StopReason?

    // toolResult 专用字段
    public var toolCallId: String?
    public var toolName: String?
    public var isError: Bool

    public init(
        id: String = UUID().uuidString,
        role: Role,
        text: String = "",
        content: [ContentPart] = [],
        stopReason: StopReason? = nil,
        toolCallId: String? = nil,
        toolName: String? = nil,
        isError: Bool = false
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.content = content
        self.stopReason = stopReason
        self.toolCallId = toolCallId
        self.toolName = toolName
        self.isError = isError
    }

    // 便捷构造
    public static func system(_ text: String) -> Message { Message(role: .system, text: text) }
    public static func user(_ text: String, images: [ImageContent] = []) -> Message {
        var parts: [ContentPart] = []
        if !text.isEmpty { parts.append(.text(text)) }
        parts.append(contentsOf: images.map { .image($0) })
        return Message(role: .user, text: text, content: parts)
    }

    /// 用户消息里的本地图片。
    public var images: [ImageContent] {
        content.compactMap { if case .image(let img) = $0 { return img } else { return nil } }
    }

    /// 从助手 content parts 中取出所有 tool call。对应 pi 的
    /// `message.content.filter(c => c.type === "toolCall")`。
    public var toolCalls: [ToolCall] {
        content.compactMap { if case .toolCall(let tc) = $0 { return tc } else { return nil } }
    }

    /// 助手消息中拼接的纯文本部分。
    public var assistantText: String {
        content.compactMap { if case .text(let t) = $0 { return t } else { return nil } }.joined()
    }
}
