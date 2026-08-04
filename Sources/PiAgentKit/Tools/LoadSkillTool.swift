import Foundation

/// 加载技能的工具。对应 OpenCode 的 SkillTool。
/// 模型调用 `load_skill(name)` → 返回该 skill 的操作手册内容 →
/// 内容作为 toolResult 回喂进上下文，模型随即按手册行事。
///
/// 这是 OpenCode 的关键设计：skill 不是一次性全塞进 system prompt（浪费 token），
/// 而是「按需加载」——system prompt 里只放技能清单，用到才拉全文。
public struct LoadSkillTool: Tool {
    private let registry: SkillRegistry

    public init(registry: SkillRegistry) {
        self.registry = registry
    }

    public let name = "load_skill"
    public var description: String {
        let names = registry.skills.map { $0.name }.joined(separator: ", ")
        return "加载一个技能的详细操作手册。可用技能：\(names.isEmpty ? "（无）" : names)。当任务匹配某技能时调用它。"
    }
    public var parametersSchema: JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object([
                "name": .object([
                    "type": .string("string"),
                    "description": .string("要加载的技能名，必须来自可用技能清单"),
                ]),
            ]),
            "required": .array([.string("name")]),
        ])
    }

    public func execute(arguments: [String: JSONValue]) async throws -> ToolResult {
        guard let skillName = arguments["name"]?.stringValue else {
            throw ToolError.missingArgument("name")
        }
        guard let skill = registry.get(skillName) else {
            let available = registry.skills.map { $0.name }.joined(separator: ", ")
            return ToolResult(text: "找不到技能「\(skillName)」。可用：\(available.isEmpty ? "无" : available)")
        }
        return ToolResult(text: skill.invocationBlock())
    }
}
