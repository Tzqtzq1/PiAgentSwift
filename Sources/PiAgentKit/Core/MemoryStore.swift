import Foundation

/// Hermes 式的分层记忆存储。对应 Hermes 的 SOUL.md / USER.md / MEMORY.md。
///
/// 与"存全部对话历史"（SessionStore）的本质区别：
/// 这里存的是 agent **主动提炼**出来的、跨会话长期有效的知识，让 agent「越用越懂你」。
///
/// 三层（对应 Hermes 的注释：memory 记"用户是谁"，skill 记"怎么做事"）：
///   - persona（人设）：agent 自己是谁 —— 通常来自登录设定，较少变动
///   - userProfile（用户画像）：关于「用户是谁」的稳定事实（偏好、背景、习惯）
///   - facts（长期记忆）：值得跨会话记住的具体事实、决定、约定
///
/// 存储：iOS 沙箱 Documents，每个用户一份，纯文本（易读、可导出、可手改）。
public struct MemoryStore: Sendable {
    private let directory: URL
    private let userId: String

    public init(userId: String, directory: URL? = nil) {
        self.userId = userId.isEmpty ? "guest" : userId.replacingOccurrences(of: "/", with: "_")
        if let directory {
            self.directory = directory
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            self.directory = docs.appendingPathComponent("PiAgentMemory", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    private func url(_ kind: String) -> URL {
        directory.appendingPathComponent("\(userId).\(kind).md")
    }

    // MARK: 读写各层

    public func loadUserProfile() -> String { read("user") }
    public func loadFacts() -> [String] {
        read("facts").split(separator: "\n").map(String.init).filter { !$0.isEmpty }
    }

    public func saveUserProfile(_ text: String) { write(text, to: "user") }

    /// 追加一条长期事实（去重）。
    public func appendFact(_ fact: String) {
        let clean = fact.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        var facts = loadFacts()
        let normalized = clean.hasPrefix("- ") ? clean : "- \(clean)"
        guard !facts.contains(normalized) else { return }
        facts.append(normalized)
        write(facts.joined(separator: "\n"), to: "facts")
    }

    /// 用给定列表整体替换 facts（整合后调用）。
    public func replaceFacts(_ facts: [String]) {
        let normalized = facts.map { $0.hasPrefix("- ") ? $0 : "- \($0)" }
        write(normalized.joined(separator: "\n"), to: "facts")
    }

    /// 删除一条事实（供用户在记忆界面手动删除）。按内容精确匹配。
    public func removeFact(_ fact: String) {
        let remaining = loadFacts().filter { $0 != fact }
        write(remaining.joined(separator: "\n"), to: "facts")
    }

    public func clear() {
        for kind in ["user", "facts"] {
            try? FileManager.default.removeItem(at: url(kind))
        }
    }

    // MARK: 注入 prompt —— 对应 Hermes 的 build_system_prompt

    /// 把记忆拼成一段可注入 system prompt 的文本。空则返回空串。
    public func buildMemoryBlock() -> String {
        let profile = loadUserProfile().trimmingCharacters(in: .whitespacesAndNewlines)
        let facts = loadFacts()
        guard !profile.isEmpty || !facts.isEmpty else { return "" }

        var parts: [String] = ["\n\n<memory>\n你对用户已有的长期了解（跨会话积累，请自然运用，不要生硬复述）："]
        if !profile.isEmpty {
            parts.append("\n【用户画像】\n\(profile)")
        }
        if !facts.isEmpty {
            parts.append("\n【记住的事实】\n\(facts.joined(separator: "\n"))")
        }
        parts.append("</memory>")
        return parts.joined(separator: "\n")
    }

    // MARK: 私有 IO

    private func read(_ kind: String) -> String {
        (try? String(contentsOf: url(kind), encoding: .utf8)) ?? ""
    }
    private func write(_ text: String, to kind: String) {
        try? text.write(to: url(kind), atomically: true, encoding: .utf8)
    }
}
