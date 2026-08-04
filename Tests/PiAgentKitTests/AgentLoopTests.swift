import XCTest
@testable import PiAgentKit

/// 用一个假的 LLM 验证 agent loop 的核心逻辑，不需要真 API key。
/// 这个 mock 第一轮返回「调用 calculate 工具」，第二轮返回最终文本答案，
/// 正好覆盖 pi 的核心闭环：模型 → 工具 → 回喂 → 模型 → 结束。
final class MockLLM: LLMClient {
    // 用 actor 隔离的可变状态记录调用轮次
    final class Counter: @unchecked Sendable {
        var round = 0
        let lock = NSLock()
        func next() -> Int { lock.lock(); defer { lock.unlock() }; round += 1; return round }
    }
    let counter = Counter()

    func stream(
        systemPrompt: String,
        messages: [Message],
        tools: [any Tool],
        onTextDelta: @Sendable (String) -> Void
    ) async throws -> Message {
        let round = counter.next()
        if round == 1 {
            // 第一轮：发起工具调用
            let call = ToolCall(id: "call_1", name: "calculate",
                                arguments: ["expression": .string("(12 + 8) * 3")])
            return Message(role: .assistant, content: [.toolCall(call)], stopReason: .toolCalls)
        } else {
            // 第二轮：模型看到了工具结果，给出最终答案
            let lastTool = messages.last(where: { $0.role == .toolResult })
            onTextDelta("计算结果是 ")
            let answer = "计算结果是 \(lastTool?.text ?? "?")"
            return Message(role: .assistant, content: [.text(answer)], stopReason: .endTurn)
        }
    }
}

final class AgentLoopTests: XCTestCase {

    func testToolCallLoop() async throws {
        let agent = Agent(
            llm: MockLLM(),
            systemPrompt: "test",
            tools: [CalculatorTool()]
        )

        var toolStarted = false
        var toolResultText = ""
        var ended = false

        let newMessages = await agent.run(userInput: "算一下 (12+8)*3") { event in
            switch event {
            case .toolExecutionStart(_, let name, _):
                if name == "calculate" { toolStarted = true }
            case .toolExecutionEnd(_, _, let result, _):
                toolResultText = result
            case .agentEnd:
                ended = true
            default: break
            }
        }

        // 验证：工具被调用了
        XCTAssertTrue(toolStarted, "calculate 工具应该被调用")
        // 验证：工具算对了 (12+8)*3 = 60
        XCTAssertTrue(toolResultText.contains("60"), "计算结果应含 60，实际：\(toolResultText)")
        // 验证：loop 正常结束
        XCTAssertTrue(ended, "agent 应正常结束")
        // 验证：消息序列 = user → assistant(toolCall) → toolResult → assistant(final)
        XCTAssertEqual(newMessages.count, 4)
        XCTAssertEqual(newMessages[0].role, .user)
        XCTAssertEqual(newMessages[1].role, .assistant)
        XCTAssertEqual(newMessages[2].role, .toolResult)
        XCTAssertEqual(newMessages[3].role, .assistant)
        XCTAssertEqual(newMessages[3].stopReason, .endTurn)
    }

    func testCalculatorTool() async throws {
        let tool = CalculatorTool()
        let result = try await tool.execute(arguments: ["expression": .string("(3 + 4) * 2")])
        XCTAssertTrue(result.text.contains("14"), "结果应含 14，实际：\(result.text)")
    }

    func testUnknownToolReturnsError() async throws {
        // 没有注册任何工具，但 mock 会请求 calculate → 应得到「找不到工具」错误结果，且不崩溃
        final class ToolRequestingLLM: LLMClient {
            let c = MockLLM.Counter()
            func stream(systemPrompt: String, messages: [Message], tools: [any Tool],
                        onTextDelta: @Sendable (String) -> Void) async throws -> Message {
                if c.next() == 1 {
                    let call = ToolCall(id: "x", name: "nonexistent", arguments: [:])
                    return Message(role: .assistant, content: [.toolCall(call)], stopReason: .toolCalls)
                }
                return Message(role: .assistant, content: [.text("好的")], stopReason: .endTurn)
            }
        }
        let agent = Agent(llm: ToolRequestingLLM(), systemPrompt: "t", tools: [])
        var errText = ""
        await agent.run(userInput: "hi") { event in
            if case .toolExecutionEnd(_, _, let r, let isErr) = event, isErr { errText = r }
        }
        XCTAssertTrue(errText.contains("找不到工具"), "应返回找不到工具错误")
    }

    // MARK: 权限系统

    func testPermissionDeniedBlocksTool() async {
        // 一个 ask 权限的工具；permissionHandler 返回 false（拒绝）
        struct AskTool: Tool {
            let name = "danger"
            let description = "有副作用的工具"
            var parametersSchema: JSONValue { .object(["type": .string("object")]) }
            var permission: ToolPermission { .ask }
            let executed: @Sendable () -> Void
            func execute(arguments: [String: JSONValue]) async throws -> ToolResult {
                executed()   // 若被调用则测试失败
                return ToolResult(text: "执行了")
            }
        }
        final class CallDangerLLM: LLMClient {
            let c = MockLLM.Counter()
            func stream(systemPrompt: String, messages: [Message], tools: [any Tool],
                        onTextDelta: @Sendable (String) -> Void) async throws -> Message {
                if c.next() == 1 {
                    return Message(role: .assistant,
                        content: [.toolCall(ToolCall(id: "d", name: "danger", arguments: [:]))],
                        stopReason: .toolCalls)
                }
                return Message(role: .assistant, content: [.text("好")], stopReason: .endTurn)
            }
        }

        let executedBox = ExecFlag()
        let tool = AskTool(executed: { executedBox.fire() })
        let agent = Agent(llm: CallDangerLLM(), systemPrompt: "t", tools: [tool],
                          permissionHandler: { _, _ in false })   // 一律拒绝
        var errText = ""
        await agent.run(userInput: "hi") { event in
            if case .toolExecutionEnd(_, _, let r, let isErr) = event, isErr { errText = r }
        }
        XCTAssertFalse(executedBox.fired, "被拒绝的工具不应真正执行")
        XCTAssertTrue(errText.contains("拒绝"), "应返回拒绝提示，实际：\(errText)")
    }
}

final class ExecFlag: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var fired = false
    func fire() { lock.lock(); fired = true; lock.unlock() }
}
