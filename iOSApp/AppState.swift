import SwiftUI

/// 全局应用状态：管理「是否已登录」以及登录用户的身份和模型配置。
/// 登录信息持久化到 UserDefaults，App 重开保持登录。
///
/// 设计理念：一次登录 = 一个专属 agent。
/// 用户名决定会话隔离（不同人各自独立的记忆），
/// agent 名字 + 人设决定这个 agent 的性格。
@MainActor
final class AppState: ObservableObject {
    @Published var isLoggedIn: Bool
    @Published var identity: Identity
    @Published var config: ModelConfig
    /// 已配置的远程 MCP server（可挂多个）。
    @Published var mcpServers: [MCPServerConfig]

    /// 一个远程 MCP server 配置。
    struct MCPServerConfig: Codable, Equatable, Identifiable {
        var id = UUID()
        var name: String       // 显示名
        var url: String        // MCP 端点 URL（Streamable HTTP）
        var authHeader: String // 可选：Authorization 头的值（如 "Bearer xxx"），空则不带
    }

    /// 用户身份 + agent 人设。
    struct Identity: Codable, Equatable {
        var userName: String        // 你是谁（用于会话隔离和称呼）
        var agentName: String       // 你的 agent 叫什么
        var persona: String         // 这个 agent 的人设/职责

        static let empty = Identity(userName: "", agentName: "Pi", persona: "一个专属的私人助理，简洁、可靠、会用工具办事。")

        /// 拼成给模型的 system prompt —— 这决定了「登录后这个 agent 是谁」。
        func systemPrompt() -> String {
            """
            你是 \(agentName)，\(userName.isEmpty ? "用户" : userName) 的专属 AI 助理，运行在他/她的 iPhone 上。
            你的人设：\(persona)

            工作方式：
            - 需要精确计算、当前时间、或查网页/接口信息时，调用相应工具，绝不编造工具能给出的答案。
            - 互相独立的搜索、网页抓取、计算，请在同一轮一次发出多个工具调用（可多次 web_search / fetch_url），系统会并行执行。
            - 操作浏览器时遵循 Observe → Action → Wait → Observe：用 browser_observe 读可操作元素和滚动容器，browser_action 按 ref 做单步动作。点投递弹出的新窗口会变成新标签，用 browser_tabs switch / wait_popup。
            - 补全求职档案：用户上传简历时 load_skill("career-intake") 并 read_document，再提问补空缺；用户每答一项立刻 update_career_profile。
            - 填招聘网站申请表时：先 load_skill("job-apply")、get_career_profile、browser_plan_career_form，按 fillable 填写并用 browser_observe 验证，不要自己猜值。档案没有、但表单需要的字段：停下来问用户（每次最多 3 项），得到答案后立刻 update_career_profile 记住，再填进页面。禁止编造。
            - 填完申请表后列出「填了什么 / 空了什么」，禁止点击提交、投递、发送。验证码和滑块留给用户。
            - 用户发来图片时请看图回答；图上看不到的内容不要编造。
            - 回答简洁、直接，用中文。
            - 你有持续记忆，能记住和 \(userName.isEmpty ? "用户" : userName) 的历史对话；求职相关字段以求职档案为准。
            推理后端用用户在登录时配置的云端模型，不要假设自己是 OpenAI。
            """
        }
    }

    /// 模型配置（OpenAI 兼容 或 端侧 llama.cpp）。
    struct ModelConfig: Codable, Equatable {
        var baseURL: String
        var apiKey: String
        var model: String
        /// true = 用 iPhone 本地模型推理（llama.cpp/GGUF）；false = 用云 API。
        /// 注：字段名沿用 useLocalMLX 仅为兼容已持久化的旧配置，语义 = 用本地模型。
        var useLocalMLX: Bool = false
        /// 本地模型标识（对应 Documents/Models/<id>.gguf）。
        var localModelId: String = "qwen2.5-0.5b-instruct-q4km"
        static let `default` = ModelConfig(baseURL: "https://api.deepseek.com/v1", apiKey: "", model: "deepseek-chat")
    }

    private let defaults = UserDefaults.standard

    init() {
        // 恢复上次登录
        let savedIdentity = AppState.decode(Identity.self, from: defaults.data(forKey: "identity"))
        let savedConfig = AppState.decode(ModelConfig.self, from: defaults.data(forKey: "config"))
        let savedMCP = AppState.decode([MCPServerConfig].self, from: defaults.data(forKey: "mcpServers"))
        self.identity = savedIdentity ?? .empty
        self.config = savedConfig ?? .default
        self.mcpServers = savedMCP ?? []
        self.isLoggedIn = defaults.bool(forKey: "isLoggedIn") && savedIdentity != nil
    }

    /// 添加一个 MCP server 并持久化。
    func addMCPServer(_ server: MCPServerConfig) {
        mcpServers.append(server)
        persist()
    }

    /// 删除一个 MCP server。
    func removeMCPServer(id: UUID) {
        mcpServers.removeAll { $0.id == id }
        persist()
    }

    /// 保存当前 config（供设置类界面改完后持久化）。
    func saveConfig() { persist() }

    /// 登录：保存身份和配置，进入 agent。
    func login(identity: Identity, config: ModelConfig) {
        self.identity = identity
        self.config = config
        self.isLoggedIn = true
        persist()
    }

    /// 退出登录（保留会话历史，只是回到登录页）。
    func logout() {
        isLoggedIn = false
        defaults.set(false, forKey: "isLoggedIn")
    }

    /// 会话 id：按用户名隔离，不同人各自独立记忆。
    var sessionId: String {
        let safe = identity.userName.isEmpty ? "guest" : identity.userName
        return "user_" + safe.replacingOccurrences(of: "/", with: "_")
    }

    private func persist() {
        defaults.set(try? JSONEncoder().encode(identity), forKey: "identity")
        defaults.set(try? JSONEncoder().encode(config), forKey: "config")
        defaults.set(try? JSONEncoder().encode(mcpServers), forKey: "mcpServers")
        defaults.set(isLoggedIn, forKey: "isLoggedIn")
    }

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data?) -> T? {
        guard let data else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
