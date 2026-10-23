import Foundation
import PiAgentKit

// 命令行 demo：在 Mac 上验证 agent 内核能真正跑通。
// 用法：
//   export LLM_API_KEY=sk-xxx
//   export LLM_BASE_URL=https://api.openai.com/v1     (可选，默认 OpenAI)
//   export LLM_MODEL=gpt-4o-mini                       (可选)
//   swift run PiAgentDemo "现在几点？顺便算一下 (12+8)*3"

@main
struct Demo {
    static func main() async {
        let args = CommandLine.arguments
        let prompt = args.count > 1 ? args[1...].joined(separator: " ") : "现在几点了？再帮我算 (12 + 8) * 3"

        guard let apiKey = ProcessInfo.processInfo.environment["LLM_API_KEY"], !apiKey.isEmpty else {
            print("""
            ⚠️  未设置 LLM_API_KEY。
            这是纯内核验证 demo，需要一个 OpenAI 兼容的 API key 才能真正调模型。
            设置后重跑：
                export LLM_API_KEY=sk-xxx
                swift run PiAgentDemo "现在几点？"
            （不想花钱也行——单元测试用 mock 模型验证了 loop 逻辑：swift test）
            """)
            return
        }

        let baseURLString = ProcessInfo.processInfo.environment["LLM_BASE_URL"] ?? "https://api.openai.com/v1"
        let model = ProcessInfo.processInfo.environment["LLM_MODEL"] ?? "gpt-4o-mini"

        let llm = OpenAIClient(
            baseURL: URL(string: baseURLString)!,
            apiKey: apiKey,
            model: model
        )

        let agent = Agent(
            llm: llm,
            systemPrompt: "你是一个有用的助手。需要时调用工具，不要编造工具能给出的答案。互相独立的查询请在同一轮一次发出多个工具调用，系统会并行执行。",
            tools: [CurrentTimeTool(), CalculatorTool(), HTTPFetchTool()]
        )

        print("👤 用户: \(prompt)\n")

        await agent.run(userInput: prompt) { event in
            switch event {
            case .textDelta(let d):
                print(d, terminator: "")
            case .toolExecutionStart(_, let name, let args):
                print("\n🔧 调用工具 [\(name)] 参数: \(args)")
            case .toolExecutionEnd(_, _, let result, let isError):
                print("\(isError ? "❌" : "✅") 结果: \(result)\n")
            case .agentEnd:
                print("\n\n— 完成 —")
            case .error(let msg):
                print("\n💥 错误: \(msg)")
            default:
                break
            }
        }
    }
}
