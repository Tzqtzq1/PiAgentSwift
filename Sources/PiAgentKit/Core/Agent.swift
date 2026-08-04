import Foundation

/// Agent 循环 —— 整个 harness 的灵魂。
///
/// 这是从 pi 的 `packages/agent/src/agent-loop.ts` 提炼出的最小核心。
/// pi 的 runLoop 有 steering / follow-up / compaction / 并行工具等复杂特性，
/// 这里只保留最本质的一条主线：
///
///   1. 把用户消息加入上下文
///   2. 调模型，流式拿到一条 assistant 消息
///   3. 如果 assistant 发起了 tool call → 执行工具，把结果作为 toolResult 消息回喂
///   4. 回到第 2 步，直到 assistant 不再调工具（正常结束）
///
/// 这就是所有 coding agent（Claude Code / pi / OpenCode）的共同骨架。
public actor Agent {
    /// 权限询问回调：当工具需要 ask 时调用，返回 true=允许 / false=拒绝。
    public typealias PermissionHandler = @Sendable (_ toolName: String, _ args: [String: JSONValue]) async -> Bool

    private let llm: any LLMClient
    private let systemPrompt: String
    private let tools: [any Tool]
    private let maxTurns: Int
    private let compactor: Compactor?
    private let permissionHandler: PermissionHandler?

    /// 对话历史（不含 system prompt，system 单独传给 LLM）。
    public private(set) var messages: [Message] = []
    /// 最近一次压缩产生的摘要，用于下次增量合并。
    private var lastSummary: String?

    public init(
        llm: any LLMClient,
        systemPrompt: String,
        tools: [any Tool] = [],
        maxTurns: Int = 100,
        history: [Message] = [],
        compactor: Compactor? = nil,
        permissionHandler: PermissionHandler? = nil
    ) {
        self.llm = llm
        self.systemPrompt = systemPrompt
        self.tools = tools
        self.maxTurns = maxTurns
        self.messages = history
        self.compactor = compactor
        self.permissionHandler = permissionHandler
    }

    /// 导出当前完整历史，供 SessionStore 保存。
    public func exportHistory() -> [Message] { messages }

    /// 发送一条用户消息，跑完整个 agent loop。
    /// - emit: 事件回调，UI 层用它实时更新界面。
    /// - 返回：本轮新增的所有消息（assistant + toolResult…）。
    @discardableResult
    public func run(
        userInput: String,
        emit: @Sendable @escaping (AgentEvent) -> Void
    ) async -> [Message] {
        let userMessage = Message.user(userInput)
        messages.append(userMessage)

        // 记忆压缩：对话过长时，把较早历史摘要化，防止 context 爆。
        if let compactor, compactor.shouldCompact(messages) {
            let (compacted, summary) = await compactor.compact(messages, using: llm, previousSummary: lastSummary)
            messages = compacted
            lastSummary = summary
        }

        var newMessages: [Message] = [userMessage]
        emit(.agentStart)
        emit(.messageStart(userMessage))
        emit(.messageEnd(userMessage))

        var turn = 0
        while turn < maxTurns {
            // 中断：用户点了"停止" → Task 被取消，干净收尾。
            if Task.isCancelled {
                emit(.error("已停止"))
                emit(.agentEnd(messages: newMessages))
                return newMessages
            }
            turn += 1
            emit(.turnStart)

            // --- 第 2 步：调模型，流式拿 assistant 消息 ---
            let assistant: Message
            do {
                let toolsForCall = tools
                assistant = try await llm.stream(
                    systemPrompt: systemPrompt,
                    messages: messages,
                    tools: toolsForCall,
                    onTextDelta: { delta in emit(.textDelta(delta)) }
                )
            } catch {
                emit(.error(error.localizedDescription))
                emit(.agentEnd(messages: newMessages))
                return newMessages
            }

            messages.append(assistant)
            newMessages.append(assistant)
            emit(.messageStart(assistant))
            emit(.messageEnd(assistant))

            // --- 第 3 步：检查 tool call ---
            let calls = assistant.toolCalls
            if calls.isEmpty {
                // 没有工具调用 → agent 正常结束（对应 pi 的 endTurn）
                emit(.agentEnd(messages: newMessages))
                return newMessages
            }

            // 被 token 上限截断时，参数可能不完整，全部失败回喂（对应 pi 的 failToolCallsFromTruncatedMessage）
            let truncated = assistant.stopReason == .length

            var shouldTerminate = calls.count > 0
            for call in calls {
                emit(.toolExecutionStart(toolCallId: call.id, toolName: call.name, args: call.arguments))

                let resultMessage: Message
                if truncated {
                    resultMessage = Self.errorToolResult(
                        for: call,
                        message: "工具未执行：模型输出被 token 上限截断，参数可能不完整，请用完整参数重新调用。"
                    )
                    shouldTerminate = false
                } else {
                    let (msg, term) = await executeTool(call)
                    resultMessage = msg
                    if !term { shouldTerminate = false }
                }

                emit(.toolExecutionEnd(
                    toolCallId: call.id,
                    toolName: call.name,
                    result: resultMessage.text,
                    isError: resultMessage.isError
                ))

                // --- 把 toolResult 回喂进上下文，模型下一轮就能看到 ---
                messages.append(resultMessage)
                newMessages.append(resultMessage)
                emit(.messageStart(resultMessage))
                emit(.messageEnd(resultMessage))
            }

            // 所有工具都要求终止 → 结束（对应 pi 的 shouldTerminateToolBatch）
            if shouldTerminate {
                emit(.agentEnd(messages: newMessages))
                return newMessages
            }
            // 否则回到 while 顶部，带着工具结果再问一次模型
        }

        // 到达最大轮数上限
        emit(.error("已达到最大轮数上限 (\(maxTurns))"))
        emit(.agentEnd(messages: newMessages))
        return newMessages
    }

    /// 执行单个工具调用。对应 pi 的 prepareToolCall + executePreparedToolCall。
    private func executeTool(_ call: ToolCall) async -> (Message, Bool) {
        guard let tool = tools.first(where: { $0.name == call.name }) else {
            return (Self.errorToolResult(for: call, message: "找不到工具：\(call.name)"), false)
        }

        // 权限闸门（对应 OpenCode 的 per-tool permission）
        switch tool.permission {
        case .deny:
            return (Self.errorToolResult(for: call, message: "工具「\(call.name)」被禁止使用。"), false)
        case .ask:
            let allowed = await permissionHandler?(call.name, call.arguments) ?? true
            if !allowed {
                return (Self.errorToolResult(for: call, message: "用户拒绝了工具「\(call.name)」的执行。"), false)
            }
        case .allow:
            break
        }

        do {
            let result = try await tool.execute(arguments: call.arguments)
            let msg = Message(
                role: .toolResult,
                text: result.text,
                toolCallId: call.id,
                toolName: call.name,
                isError: false
            )
            return (msg, result.terminate)
        } catch {
            return (Self.errorToolResult(for: call, message: error.localizedDescription), false)
        }
    }

    private static func errorToolResult(for call: ToolCall, message: String) -> Message {
        Message(
            role: .toolResult,
            text: message,
            toolCallId: call.id,
            toolName: call.name,
            isError: true
        )
    }
}
