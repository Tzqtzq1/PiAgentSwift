import Foundation

/// 记忆复盘器。对应 Hermes 的 background_review + _MEMORY_REVIEW_PROMPT。
///
/// Hermes 的关键设计：不机械存全部对话，而是每轮结束后 fork 一个副 agent，
/// 问它「这轮对话有什么值得存进长期记忆的？」——由模型**主动提炼**。
/// 这正是「grows with you」的机制：记忆是被有意识地筛选、积累的。
///
/// 我们在 iOS 上的简化实现：一次轻量 LLM 调用，产出结构化的记忆更新，写进 MemoryStore。
public struct MemoryReviewer: Sendable {

    public init() {}

    /// 复盘最近一轮对话，把值得记住的内容写入 memory。
    /// - recentMessages: 本轮新产生的消息（用户+助手）。
    /// - 返回：本次新增/更新了哪些记忆（供 UI 提示，可忽略）。
    @discardableResult
    public func review(
        recentMessages: [Message],
        using llm: any LLMClient,
        into store: MemoryStore
    ) async -> [String] {
        // 拼出本轮对话文本
        let convo = recentMessages.compactMap { m -> String? in
            switch m.role {
            case .user: return "用户: \(m.text)"
            case .assistant:
                let t = m.assistantText
                return t.isEmpty ? nil : "助手: \(t)"
            default: return nil
            }
        }.joined(separator: "\n")
        guard !convo.isEmpty else { return [] }

        let existingProfile = store.loadUserProfile()
        let existingBlock = existingProfile.isEmpty ? "" : "\n已有的用户画像：\n\(existingProfile)\n"

        // 对应 Hermes 的 _MEMORY_REVIEW_PROMPT：只记「关于用户是谁」的稳定事实。
        let prompt = """
        回顾下面这轮对话，判断有没有值得长期记住的、关于**用户本人**的稳定信息\
        （身份、偏好、习惯、正在做的事、重要约定）。\(existingBlock)
        规则：
        - 只记跨会话仍然有用的稳定事实，不记一次性的闲聊。
        - 如果没有值得记的，第一行只回 NONE。
        - 有的话，每条一行，以 "- " 开头，简洁陈述。不要解释。

        本轮对话：
        \(convo)
        """

        do {
            let result = try await llm.stream(
                systemPrompt: "你是记忆复盘助手，只输出要记住的事实要点或 NONE。",
                messages: [Message.user(prompt)],
                tools: [],
                onTextDelta: { _ in }
            )
            let text = result.assistantText.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty || text.uppercased().hasPrefix("NONE") { return [] }

            var added: [String] = []
            for line in text.split(separator: "\n") {
                let fact = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard fact.hasPrefix("-") else { continue }
                store.appendFact(fact)
                added.append(fact)
            }
            return added
        } catch {
            return []   // 复盘失败不影响主流程
        }
    }
}
