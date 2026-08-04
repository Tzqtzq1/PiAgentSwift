import Foundation

/// 记忆整合器。对应 Hermes 的 "curated memory"（策展式记忆）。
///
/// 解决两个真实问题：
///   1. facts 会无限增长 → 最终撑爆 prompt。
///   2. userProfile（用户画像）那一层需要有人往里写。
///
/// 做法：当 facts 攒到阈值，让模型把零散事实**归纳**进一份连贯的用户画像，
/// 去重、去过时、合并同类项；然后清掉已被归纳的 facts，只留最近少量。
/// 这样记忆保持「精炼且不膨胀」，而不是流水账越攒越长。
public struct MemoryConsolidator: Sendable {
    /// facts 超过这么多条就触发整合。
    public let triggerFactCount: Int
    /// 整合后保留最近多少条 facts 原文（更早的已归纳进画像）。
    public let keepRecentFacts: Int

    public init(triggerFactCount: Int = 15, keepRecentFacts: Int = 5) {
        self.triggerFactCount = triggerFactCount
        self.keepRecentFacts = keepRecentFacts
    }

    public func shouldConsolidate(_ store: MemoryStore) -> Bool {
        store.loadFacts().count > triggerFactCount
    }

    /// 执行整合。返回是否真的整合了。
    @discardableResult
    public func consolidate(_ store: MemoryStore, using llm: any LLMClient) async -> Bool {
        let facts = store.loadFacts()
        guard facts.count > triggerFactCount else { return false }

        // 要归纳的部分（较早的），保留最近 keepRecentFacts 条原文
        let splitIndex = max(0, facts.count - keepRecentFacts)
        let toMerge = Array(facts[..<splitIndex])
        let recent = Array(facts[splitIndex...])
        guard !toMerge.isEmpty else { return false }

        let existingProfile = store.loadUserProfile()
        let profileBlock = existingProfile.isEmpty
            ? ""
            : "\n已有的用户画像：\n\(existingProfile)\n"

        let prompt = """
        把下面这些零散记录的用户事实，归纳更新成一份连贯、精炼的「用户画像」。\(profileBlock)
        要求：
        - 合并同类信息，去掉重复和已过时的内容。
        - 保留稳定、跨会话仍有用的信息（身份、偏好、背景、长期目标）。
        - 输出一段结构清晰的画像文本（可分小节），不要用要点符号堆砌，不要解释你在做什么。

        零散事实：
        \(toMerge.joined(separator: "\n"))
        """

        do {
            let result = try await llm.stream(
                systemPrompt: "你是用户画像整合助手，把零散事实归纳成连贯精炼的用户画像。",
                messages: [Message.user(prompt)],
                tools: [],
                onTextDelta: { _ in }
            )
            let profile = result.assistantText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !profile.isEmpty else { return false }

            // 写回归纳后的画像；facts 只留最近少量原文
            store.saveUserProfile(profile)
            store.replaceFacts(recent)
            return true
        } catch {
            return false   // 整合失败不影响主流程
        }
    }
}
