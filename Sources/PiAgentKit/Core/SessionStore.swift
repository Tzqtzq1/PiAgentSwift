import Foundation

/// 会话持久化。对应 pi 的 session/jsonl-repo —— 把对话历史存盘、下次恢复。
/// iOS 上存到 App 沙箱的 Documents 目录；每个会话一个 JSON 文件。
///
/// 为了不给核心的 Message 类型强加 Codable（它含 enum 关联值，编解码啰嗦），
/// 这里用一组 DTO 做转换，序列化的复杂度隔离在本文件内。
public struct SessionStore: Sendable {
    private let directory: URL

    /// - directory: 存放会话文件的目录。默认用沙箱 Documents/PiAgentSessions。
    public init(directory: URL? = nil) {
        if let directory {
            self.directory = directory
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            self.directory = docs.appendingPathComponent("PiAgentSessions", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    private func fileURL(_ sessionId: String) -> URL {
        directory.appendingPathComponent("\(sessionId).json")
    }

    /// 保存一个会话的完整消息历史。
    public func save(sessionId: String, messages: [Message]) throws {
        let dtos = messages.map(MessageDTO.init(from:))
        let data = try JSONEncoder().encode(dtos)
        try data.write(to: fileURL(sessionId), options: .atomic)
    }

    /// 加载一个会话的历史；不存在则返回空数组。
    public func load(sessionId: String) throws -> [Message] {
        let url = fileURL(sessionId)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let data = try Data(contentsOf: url)
        let dtos = try JSONDecoder().decode([MessageDTO].self, from: data)
        return dtos.map { $0.toMessage() }
    }

    /// 列出所有会话 id。
    public func listSessions() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.map { $0.deletingPathExtension().lastPathComponent }.sorted()
    }

    /// 一个会话的展示信息（供“过往会话”列表用）。
    public struct SessionInfo: Sendable, Identifiable, Equatable {
        public let id: String          // sessionId
        public let title: String       // 首条用户消息（截断），空会话给占位
        public let messageCount: Int
        public let updatedAt: Date
    }

    /// 列出属于某个用户（sessionId 以 prefix 开头）的会话，按最近更新倒序。
    /// title 取首条用户消息，updatedAt 取文件修改时间。
    public func sessionInfos(prefix: String) -> [SessionInfo] {
        let fm = FileManager.default
        let files = (try? fm.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        var infos: [SessionInfo] = []
        for url in files where url.pathExtension == "json" {
            let sid = url.deletingPathExtension().lastPathComponent
            guard sid == prefix || sid.hasPrefix("\(prefix)__") else { continue }
            let messages = (try? load(sessionId: sid)) ?? []
            guard !messages.isEmpty else { continue }
            let firstUser = messages.first(where: { $0.role == .user })?.text ?? ""
            let title = firstUser.isEmpty ? "（无标题会话）" : String(firstUser.prefix(40))
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            infos.append(SessionInfo(id: sid, title: title, messageCount: messages.count, updatedAt: date))
        }
        return infos.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// 删除一个会话。
    public func delete(sessionId: String) throws {
        let url = fileURL(sessionId)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }
}

// MARK: - 序列化 DTO（把 Message 拍平成好编码的形状）

private struct MessageDTO: Codable {
    let id: String
    let role: String
    let text: String
    let content: [ContentPartDTO]
    let stopReason: String?
    let toolCallId: String?
    let toolName: String?
    let isError: Bool

    init(from m: Message) {
        id = m.id
        role = m.role.rawValue
        text = m.text
        content = m.content.map(ContentPartDTO.init(from:))
        stopReason = m.stopReason?.rawValue
        toolCallId = m.toolCallId
        toolName = m.toolName
        isError = m.isError
    }

    func toMessage() -> Message {
        Message(
            id: id,
            role: Role(rawValue: role) ?? .user,
            text: text,
            content: content.map { $0.toContentPart() },
            stopReason: stopReason.flatMap { StopReason(rawValue: $0) },
            toolCallId: toolCallId,
            toolName: toolName,
            isError: isError
        )
    }
}

private struct ContentPartDTO: Codable {
    let kind: String              // "text" | "toolCall" | "image"
    let text: String?
    let toolCallId: String?
    let toolName: String?
    let arguments: [String: JSONValue]?
    let imagePath: String?
    let imageMime: String?

    init(from part: ContentPart) {
        switch part {
        case .text(let t):
            kind = "text"; text = t
            toolCallId = nil; toolName = nil; arguments = nil
            imagePath = nil; imageMime = nil
        case .toolCall(let tc):
            kind = "toolCall"; text = nil
            toolCallId = tc.id; toolName = tc.name; arguments = tc.arguments
            imagePath = nil; imageMime = nil
        case .image(let img):
            kind = "image"; text = nil
            toolCallId = nil; toolName = nil; arguments = nil
            imagePath = img.path; imageMime = img.mimeType
        }
    }

    func toContentPart() -> ContentPart {
        if kind == "toolCall" {
            return .toolCall(ToolCall(
                id: toolCallId ?? UUID().uuidString,
                name: toolName ?? "",
                arguments: arguments ?? [:]
            ))
        }
        if kind == "image" {
            return .image(ImageContent(path: imagePath ?? "", mimeType: imageMime ?? "image/jpeg"))
        }
        return .text(text ?? "")
    }
}
