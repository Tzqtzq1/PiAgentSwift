import Foundation

/// 一个 Skill = 一份带 frontmatter 的「操作手册」。对应 OpenCode 的 SKILL.md。
///
/// 格式（Markdown + YAML frontmatter，和 OpenCode / Claude 生态一致）：
/// ```
/// ---
/// name: code-reviewer
/// description: 当用户要审查代码质量时使用
/// ---
/// # 正文：告诉 agent 该怎么做这件事……
/// ```
public struct Skill: Sendable, Identifiable {
    public var id: String { name }
    public let name: String
    public let description: String
    public let content: String       // frontmatter 之后的正文（操作手册）
    public let location: String?      // 来源文件路径（可选）

    public init(name: String, description: String, content: String, location: String? = nil) {
        self.name = name
        self.description = description
        self.content = content
        self.location = location
    }

    /// 注入到对话时的格式。对应 OpenCode 的 <skill_content> 块。
    public func invocationBlock() -> String {
        """
        <skill name="\(name)">
        # Skill: \(name)

        \(content.trimmingCharacters(in: .whitespacesAndNewlines))
        </skill>
        """
    }
}

/// Skill 仓库：发现、解析、按名取用。对应 OpenCode 的 Skill service。
public struct SkillRegistry: Sendable {
    public private(set) var skills: [Skill]

    public init(skills: [Skill] = []) {
        self.skills = skills
    }

    /// 从一段 Markdown 文本解析出 Skill（解析 YAML frontmatter 的 name/description）。
    /// 只支持最常见的简单 frontmatter（key: value），够覆盖 SKILL.md 的实际用法。
    public static func parse(markdown: String, location: String? = nil) -> Skill? {
        let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("---") else { return nil }

        // 切出 frontmatter 和正文
        let afterFirst = trimmed.dropFirst(3)   // 去掉开头 ---
        guard let endRange = afterFirst.range(of: "\n---") else { return nil }
        let frontmatter = String(afterFirst[..<endRange.lowerBound])
        let body = String(afterFirst[endRange.upperBound...])

        var name: String?
        var description = ""
        for rawLine in frontmatter.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            // 去掉可能的引号
            if value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2 {
                value = String(value.dropFirst().dropLast())
            }
            switch key {
            case "name": name = value
            case "description": description = value
            default: break
            }
        }
        guard let name, !name.isEmpty else { return nil }
        return Skill(name: name, description: description,
                     content: body.trimmingCharacters(in: .whitespacesAndNewlines),
                     location: location)
    }

    /// 扫描一个目录下所有 `*.md` / `SKILL.md`，解析成 skill。iOS 上可传 bundle 目录。
    public static func discover(in directory: URL) -> SkillRegistry {
        let fm = FileManager.default
        var found: [Skill] = []
        if let enumerator = fm.enumerator(at: directory, includingPropertiesForKeys: nil) {
            for case let url as URL in enumerator where url.pathExtension.lowercased() == "md" {
                if let text = try? String(contentsOf: url, encoding: .utf8),
                   let skill = parse(markdown: text, location: url.path) {
                    found.append(skill)
                }
            }
        }
        return SkillRegistry(skills: found)
    }

    public func get(_ name: String) -> Skill? {
        skills.first { $0.name == name }
    }

    /// 给模型看的「可用技能清单」，放进 system prompt，模型据此决定何时调 skill 工具。
    public func availableListForPrompt() -> String {
        guard !skills.isEmpty else { return "" }
        let lines = skills.map { "- \($0.name): \($0.description)" }.joined(separator: "\n")
        return """

        你有以下可加载的技能（skills）。当任务匹配某个技能时，先调用 `load_skill` 工具加载它，再按其指引行动：
        \(lines)
        """
    }
}
