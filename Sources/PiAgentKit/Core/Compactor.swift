import Foundation

/// 上下文压缩（compaction）。对应 OpenCode 的 session/compaction.ts。
///
/// 问题：对话越来越长 → 每次都把全部历史发给模型 → token 爆掉、变贵、超上限。
/// 方案（OpenCode 的策略）：
///   - 保留最近 N 条消息「原文」（recent，用户刚聊的还需要精确上下文）
///   - 把更早的历史用一个「摘要模型」压成一段 summary
///   - 新的一轮里，上下文 = [摘要] + [最近 N 条原文]，长度就被摁住了
///
/// 触发条件：消息数超过阈值时才压（避免频繁调用摘要模型）。
public struct Compactor: Sendable {
    /// 超过这么多条消息就触发压缩。
    public let triggerMessageCount: Int
    /// 压缩时保留最近多少条原文。
    public let preserveRecentCount: Int

    public init(triggerMessageCount: Int = 40, preserveRecentCount: Int = 12) {
        self.triggerMessageCount = triggerMessageCount
        self.preserveRecentCount = preserveRecentCount
    }

    /// 是否该压缩了。
    public func shouldCompact(_ messages: [Message]) -> Bool {
        messages.count > triggerMessageCount
    }

    /// 执行压缩：用 llm 把「较早的历史」总结成一段，返回压缩后的新历史。
    /// 若无需压缩，原样返回。
    /// - previousSummary: 若上次已压缩过，把旧摘要传进来做增量合并（对应 OpenCode 的 <previous-summary>）。
    public func compact(
        _ messages: [Message],
        using llm: any LLMClient,
        previousSummary: String? = nil
    ) async -> (messages: [Message], summary: String?) {
        guard shouldCompact(messages) else { return (messages, previousSummary) }

        var splitIndex = max(0, messages.count - preserveRecentCount)
        // 确保不会在 assistant(tool_calls) + toolResult 组之间切开
        while splitIndex > 0 && splitIndex < messages.count && messages[splitIndex].role == .toolResult {
            splitIndex -= 1
        }
        let older = Array(messages[..<splitIndex])
        let recent = Array(messages[splitIndex...])
        guard !older.isEmpty else { return (messages, previousSummary) }

        // 把要压缩的历史拍平成文本
        let historyText = older.map { m -> String in
            switch m.role {
            case .user: return "用户: \(m.text)"
            case .assistant:
                let t = m.assistantText
                let calls = m.toolCalls.map { "[调用工具 \($0.name)]" }.joined(separator: " ")
                return "助手: \(t) \(calls)".trimmingCharacters(in: .whitespaces)
            case .toolResult: return "工具结果(\(m.toolName ?? "")): \(m.text.prefix(200))"
            case .system: return ""
            }
        }.filter { !$0.isEmpty }.joined(separator: "\n")

        let prevBlock = previousSummary.map { "<previous-summary>\n\($0)\n</previous-summary>\n\n" } ?? ""
        let summaryPrompt = """
        \(prevBlock)请把下面这段对话历史压缩成简洁的要点摘要，保留仍然有用的事实、决定、用户偏好、未完成的任务；\
        丢掉寒暄和已过时的细节。用要点列表，不要解释你在做摘要。

        对话历史：
        \(historyText)
        """

        // 用一个临时的「摘要请求」调模型（system 指令来自 OpenCode 的 compaction.txt 精神）
        let summarySystem = "你是对话历史压缩助手。只输出摘要要点，保留关键事实与标识符，用对话所用的语言。"
        do {
            let result = try await llm.stream(
                systemPrompt: summarySystem,
                messages: [Message.user(summaryPrompt)],
                tools: [],
                onTextDelta: { _ in }
            )
            let summary = result.assistantText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !summary.isEmpty else { return (messages, previousSummary) }

            // 压缩后的历史 = 一条承载摘要的 system 消息 + 最近原文
            let summaryMessage = Message(
                role: .system,
                text: "【早期对话摘要】\n\(summary)"
            )
            return ([summaryMessage] + recent, summary)
        } catch {
            // 压缩失败就原样返回，不影响主流程
            return (messages, previousSummary)
        }
    }
}
