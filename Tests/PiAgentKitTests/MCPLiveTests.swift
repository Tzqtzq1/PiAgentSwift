import XCTest
@testable import PiAgentKit

/// MCP 端到端集成测试：真连公开的 DeepWiki MCP server。
///
/// 需要网络。无网/被墙时不让测试套失败——先做一次可达性探测，
/// 不可达就 skip（XCTSkip），可达才做真实断言。
///
/// DeepWiki MCP：https://mcp.deepwiki.com/mcp （无需鉴权，Streamable HTTP + SSE 响应）
final class MCPLiveTests: XCTestCase {

    private let endpoint = URL(string: "https://mcp.deepwiki.com/mcp")!

    /// 探测可达性：能连上才继续，否则跳过。
    private func requireReachable() async throws {
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = 10
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        req.httpBody = #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"probe","version":"0"}}}"#.data(using: .utf8)
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw XCTSkip("DeepWiki MCP 不可达，跳过端到端测试")
            }
        } catch let skip as XCTSkip {
            throw skip
        } catch {
            throw XCTSkip("无网络或连接失败，跳过端到端测试：\(error.localizedDescription)")
        }
    }

    /// 用我们的 MCPClient 真正 initialize + tools/list，验证能拿到工具。
    func testLoadToolsFromDeepWiki() async throws {
        try await requireReachable()

        let client = MCPClient(endpoint: endpoint)
        let tools = try await client.loadTools()

        XCTAssertFalse(tools.isEmpty, "应从 DeepWiki 拿到至少一个工具")
        let names = tools.map { $0.name }
        // DeepWiki 已知提供 ask_question / read_wiki_contents 等
        XCTAssertTrue(names.contains("ask_question"),
                      "应包含 ask_question 工具，实际拿到：\(names)")

        // 每个工具都应有非空 schema，可转成 OpenAI function 定义
        for tool in tools {
            let schema = tool.toOpenAISchema()
            if case .object(let o) = schema, case .object(let fn)? = o["function"] {
                XCTAssertNotNil(fn["name"]?.stringValue)
            } else {
                XCTFail("工具 \(tool.name) 的 schema 结构不对")
            }
        }
    }

    /// 真正调用一次远端工具（tools/call），验证端到端能拿到结果。
    /// 这个调用会触发 DeepWiki 的 AI 回答，稍慢；给足超时。
    func testCallToolFromDeepWiki() async throws {
        try await requireReachable()

        let client = MCPClient(endpoint: endpoint)
        let tools = try await client.loadTools()
        guard let ask = tools.first(where: { $0.name == "ask_question" }) else {
            throw XCTSkip("DeepWiki 未提供 ask_question，跳过调用测试")
        }

        let result = try await ask.execute(arguments: [
            "repoName": .string("sst/opencode"),
            "question": .string("What language is this project written in? Answer in one word."),
        ])
        XCTAssertFalse(result.text.isEmpty, "工具调用应返回非空文本")
        print("DeepWiki 回答：\(result.text.prefix(200))")
    }
}
