import XCTest
@testable import PiAgentKit

final class SkillAndMemoryTests: XCTestCase {

    // MARK: Skill 解析

    func testSkillParse() {
        let md = """
        ---
        name: code-reviewer
        description: 审查代码质量时使用
        ---
        # 操作手册
        请逐条检查：命名、错误处理、边界条件。
        """
        let skill = SkillRegistry.parse(markdown: md)
        XCTAssertNotNil(skill)
        XCTAssertEqual(skill?.name, "code-reviewer")
        XCTAssertEqual(skill?.description, "审查代码质量时使用")
        XCTAssertTrue(skill?.content.contains("逐条检查") ?? false)
        // 正文里不应残留 frontmatter
        XCTAssertFalse(skill?.content.contains("name:") ?? true)
    }

    func testSkillParseRejectsNoFrontmatter() {
        XCTAssertNil(SkillRegistry.parse(markdown: "# 只是普通 markdown，没有 frontmatter"))
    }

    func testLoadSkillTool() async throws {
        let registry = SkillRegistry(skills: [
            Skill(name: "greeter", description: "打招呼", content: "热情地问候用户。")
        ])
        let tool = LoadSkillTool(registry: registry)

        // 加载存在的技能
        let ok = try await tool.execute(arguments: ["name": .string("greeter")])
        XCTAssertTrue(ok.text.contains("热情地问候"))
        XCTAssertTrue(ok.text.contains("<skill name=\"greeter\">"))

        // 加载不存在的技能：不崩溃，返回提示
        let miss = try await tool.execute(arguments: ["name": .string("nope")])
        XCTAssertTrue(miss.text.contains("找不到技能"))
    }

    func testAvailableListForPrompt() {
        let registry = SkillRegistry(skills: [
            Skill(name: "a", description: "技能A", content: "x"),
            Skill(name: "b", description: "技能B", content: "y"),
        ])
        let list = registry.availableListForPrompt()
        XCTAssertTrue(list.contains("a: 技能A"))
        XCTAssertTrue(list.contains("b: 技能B"))
    }

    // MARK: Compaction

    func testCompactionSkippedWhenShort() async {
        let compactor = Compactor(triggerMessageCount: 40, preserveRecentCount: 12)
        let msgs = (0..<10).map { Message.user("消息\($0)") }
        XCTAssertFalse(compactor.shouldCompact(msgs))
        let (out, summary) = await compactor.compact(msgs, using: EchoLLM())
        XCTAssertEqual(out.count, 10, "未超阈值不应压缩")
        XCTAssertNil(summary)
    }

    func testCompactionCompressesWhenLong() async {
        // 用一个把历史压成固定摘要的假模型
        final class SummarizerLLM: LLMClient {
            func stream(systemPrompt: String, messages: [Message], tools: [any Tool],
                        onTextDelta: @Sendable (String) -> Void) async throws -> Message {
                Message(role: .assistant, content: [.text("- 摘要要点1\n- 摘要要点2")], stopReason: .endTurn)
            }
        }
        let compactor = Compactor(triggerMessageCount: 20, preserveRecentCount: 5)
        let msgs = (0..<30).map { Message.user("消息\($0)") }
        XCTAssertTrue(compactor.shouldCompact(msgs))

        let (out, summary) = await compactor.compact(msgs, using: SummarizerLLM())
        // 压缩后 = 1 条摘要(system) + 最近 5 条原文
        XCTAssertEqual(out.count, 6)
        XCTAssertEqual(out.first?.role, .system)
        XCTAssertTrue(out.first?.text.contains("摘要要点1") ?? false)
        XCTAssertNotNil(summary)
        // 最近的原文应保留
        XCTAssertEqual(out.last?.text, "消息29")
    }

    // MARK: MCP（工具包装构造，不连真实 server）

    func testMCPToolWrapsSchema() {
        let client = MCPClient(endpoint: URL(string: "https://example.com/mcp")!)
        let schema: JSONValue = .object(["type": .string("object")])
        let tool = MCPTool(client: client, name: "search", description: "搜索", schema: schema)
        XCTAssertEqual(tool.name, "search")
        XCTAssertEqual(tool.description, "搜索")
        // schema 应原样透传，供转成 OpenAI function 定义
        let openai = tool.toOpenAISchema()
        if case .object(let o) = openai, case .object(let fn)? = o["function"] {
            XCTAssertEqual(fn["name"]?.stringValue, "search")
        } else {
            XCTFail("schema 结构不对")
        }
    }
}
