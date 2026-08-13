import SwiftUI
import Combine
import UniformTypeIdentifiers
import PiAgentKit

// MARK: - ViewModel

/// 把 PiAgentKit 的 Agent 桥接到 SwiftUI。登录后的 agent 由 AppState 的身份/配置驱动。
@MainActor
final class AgentViewModel: ObservableObject {

    struct Bubble: Identifiable {
        let id = UUID()
        let role: Role
        var text: String
        var isToolCall: Bool = false
    }

    @Published var bubbles: [Bubble] = []
    @Published var input: String = ""
    @Published var isRunning = false
    /// 额外注入 system prompt 的上下文（浏览器模式用它告诉 agent「当前页 = 用户看的页」）。
    var extraContext: String = ""
    /// 待自动发送的指令（进入浏览器模式时自动发，如”搜索分析 Boss 职位”）。一次性。
    @Published var pendingAutoPrompt: String?
    /// 用户选择的待处理文件路径（文件选择器设置，send 时注入到上下文中）。
    var pendingFilePath: String?
    /// 待处理文件的显示名。
    var pendingFileName: String?

    private let identity: AppState.Identity
    private let config: AppState.ModelConfig
    private let store = SessionStore()
    /// 该用户的会话前缀（= 默认会话 id）。新建会话在其后加 __<时间戳>。
    private let userPrefix: String
    /// 当前活跃会话 id（可切换）。
    @Published private(set) var sessionId: String
    private var loadedHistory: [Message] = []

    // MCP：配置 + 已加载的远端工具缓存 + 状态提示
    private var mcpServers: [AppState.MCPServerConfig]
    private var mcpTools: [any Tool] = []
    @Published var mcpStatus: String = ""

    // Hermes 式记忆：分层记忆存储 + 复盘器 + 整合器
    private let memory: MemoryStore
    private let reviewer = MemoryReviewer()
    private let consolidator = MemoryConsolidator()
    // 两阶段检索：SQLite FTS5 + 本地向量精排（可能因平台不可用而为 nil）
    private let retriever: MemoryRetriever?

    // 中断：保存正在跑的 agent Task，供"停止"按钮取消
    private var runningTask: Task<Void, Never>?

    // 权限请求：待用户确认的工具调用（nil = 无待决请求）
    @Published var pendingPermission: PendingPermission?
    private var permissionContinuation: CheckedContinuation<Bool, Never>?
    // 已授权的工具（App 级持久化）：第一次允许后记住，之后不再询问
    private static let grantedKey = "grantedTools"
    private var grantedTools: Set<String> = Set(UserDefaults.standard.stringArray(forKey: grantedKey) ?? [])

    struct PendingPermission: Identifiable {
        let id = UUID()
        let toolName: String
        let detail: String
    }

    init(identity: AppState.Identity, config: AppState.ModelConfig, sessionId: String,
         mcpServers: [AppState.MCPServerConfig] = []) {
        self.identity = identity
        self.config = config
        self.userPrefix = sessionId
        // 恢复上次活跃的会话 id（重开 App 回到关闭前那段，含还没发消息的空新会话）；无记录用默认会话
        let lastKey = "lastSession_\(sessionId)"
        self.sessionId = UserDefaults.standard.string(forKey: lastKey) ?? sessionId
        self.mcpServers = mcpServers
        self.memory = MemoryStore(userId: identity.userName)
        // 两阶段检索：每用户一个 SQLite 库 + 本地词向量 embedder。建库失败则降级为 nil。
        let safeUser = identity.userName.isEmpty ? "guest" : identity.userName.replacingOccurrences(of: "/", with: "_")
        let dbURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("mem_\(safeUser).sqlite")
        if let db = try? MemoryDatabase(path: dbURL.path) {
            self.retriever = MemoryRetriever(db: db, embedder: LocalEmbedder(language: "zh"))
        } else {
            self.retriever = nil
        }
        // 恢复这个用户自己的历史对话
        loadHistoryIntoBubbles()
        // 默认后端取登录配置（useLocalMLX 字段沿用，语义=用本地模型）
        useLocalBackend = config.useLocalMLX
    }

    /// 从当前 sessionId 加载历史 → 填充 bubbles。切换/新建会话时复用。
    private func loadHistoryIntoBubbles() {
        loadedHistory = (try? store.load(sessionId: sessionId)) ?? []
        bubbles = loadedHistory.compactMap { m in
            switch m.role {
            case .user: return Bubble(role: .user, text: m.text)
            case .assistant where !m.assistantText.isEmpty:
                return Bubble(role: .assistant, text: m.assistantText)
            default: return nil
            }
        }
    }

    // MARK: 会话管理（新建 / 切换 / 列表）

    /// 记住当前活跃会话 id，供重开 App 恢复。
    private func rememberActiveSession() {
        UserDefaults.standard.set(sessionId, forKey: "lastSession_\(userPrefix)")
    }

    /// 过往会话列表（含当前）。
    func sessionList() -> [SessionStore.SessionInfo] {
        store.sessionInfos(prefix: userPrefix)
    }

    /// 开启一条全新会话：生成新 sessionId，清空当前界面（旧会话已存盘，可从列表找回）。
    func startNewSession() {
        guard !isRunning else { return }
        let stamp = Int(Date().timeIntervalSince1970)
        sessionId = "\(userPrefix)__\(stamp)"
        loadedHistory = []
        bubbles = []
        rememberActiveSession()
    }

    /// 切换到某条过往会话。
    func switchSession(to id: String) {
        guard !isRunning, id != sessionId else { return }
        sessionId = id
        loadHistoryIntoBubbles()
        rememberActiveSession()
    }

    /// 删除某条过往会话。若删的是当前会话，回到默认会话。
    func deleteSession(_ id: String) {
        try? store.delete(sessionId: id)
        if id == sessionId {
            sessionId = userPrefix
            loadHistoryIntoBubbles()
            rememberActiveSession()
        }
    }

    /// 更新 MCP 配置并（重新）加载远端工具。UI 改动配置后调用。
    func reloadMCP(_ servers: [AppState.MCPServerConfig]) async {
        mcpServers = servers
        mcpTools = []
        guard !servers.isEmpty else { mcpStatus = ""; return }
        mcpStatus = "正在连接 MCP…"
        var loaded: [any Tool] = []
        for server in servers {
            guard let url = URL(string: server.url) else { continue }
            var headers: [String: String] = [:]
            if !server.authHeader.isEmpty { headers["Authorization"] = server.authHeader }
            let client = MCPClient(endpoint: url, headers: headers)
            do {
                let tools = try await client.loadTools()
                loaded.append(contentsOf: tools)
            } catch {
                mcpStatus = "MCP「\(server.name)」连接失败：\(error.localizedDescription)"
            }
        }
        mcpTools = loaded
        if !loaded.isEmpty {
            mcpStatus = "已连接 MCP，加载 \(loaded.count) 个工具"
        } else if mcpStatus.isEmpty {
            mcpStatus = "MCP 未返回可用工具"
        }
    }

    func send() {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (!text.isEmpty || pendingFilePath != nil), !isRunning else { return }
        guard URL(string: config.baseURL) != nil else { return }

        // 若有待处理文件，把路径信息附加到用户消息中，引导模型调用 read_document
        if let filePath = pendingFilePath {
            let fileName = pendingFileName ?? "文件"
            if text.isEmpty {
                text = "请读取并分析这个文件的内容：\(fileName)"
            }
            text += "\n[附件文件路径: \(filePath)]"
            pendingFilePath = nil
            pendingFileName = nil
        }

        input = ""
        bubbles.append(Bubble(role: .user, text: text))
        isRunning = true

        // 技能：内置一个示例；实际可从 App bundle 的 Skills 目录 discover。
        let skillRegistry = Self.buildSkillRegistry()
        var tools: [any Tool] = [
            CurrentTimeTool(), CalculatorTool(), HTTPFetchTool(),
            SearchMemoryTool(store: memory, retriever: retriever),
            ReminderTool(),
            WebSearchTool(),
            BrowserEvalTool(),
            BrowserWaitTool(),
            SaveJobsTool(),
            DocumentConvertTool(),
        ]
        if !skillRegistry.skills.isEmpty {
            tools.append(LoadSkillTool(registry: skillRegistry))
        }
        // 远程 MCP 工具（若已连接）
        tools.append(contentsOf: mcpTools)

        let systemPrompt = identity.systemPrompt()
            + skillRegistry.availableListForPrompt()
            + memory.buildMemoryBlock()
            + extraContext

        var assistantIndex = bubbles.count
        bubbles.append(Bubble(role: .assistant, text: ""))

        runningTask = Task { [self] in
            // 选择推理后端：端侧 MLX 或云 API。MLX 需 async 加载（首次下载权重）。
            let llm: any LLMClient
            do {
                llm = try await self.makeLLM()
            } catch {
                self.bubbles.append(Bubble(role: .toolResult, text: "💥 模型加载失败：\(error.localizedDescription)"))
                self.isRunning = false
                return
            }

            let agent = Agent(
                llm: llm,
                systemPrompt: systemPrompt,
                tools: tools,
                history: self.loadedHistory,
                compactor: Compactor(),
                permissionHandler: { [weak self] name, args in
                    await self?.requestPermission(tool: name, args: args) ?? true
                }
            )

            let newMessages = await agent.run(userInput: text) { [weak self] event in
                Task { @MainActor in
                    guard let self else { return }
                    switch event {
                    case .textDelta(let delta):
                        self.bubbles[assistantIndex].text += delta
                    case .toolExecutionStart(_, let name, let args):
                        self.bubbles.append(Bubble(role: .toolResult,
                            text: "🔧 \(name)  \(Self.describe(args))", isToolCall: true))
                    case .toolExecutionEnd(_, _, let result, let isError):
                        let shown = result.count > 300 ? String(result.prefix(300)) + "…" : result
                        self.bubbles.append(Bubble(role: .toolResult,
                            text: "\(isError ? "❌" : "✅") \(shown)", isToolCall: true))
                        assistantIndex = self.bubbles.count
                        self.bubbles.append(Bubble(role: .assistant, text: ""))
                    case .error(let msg):
                        self.bubbles.append(Bubble(role: .toolResult, text: "💥 \(msg)"))
                    case .agentEnd:
                        self.bubbles.removeAll { $0.role == .assistant && $0.text.isEmpty }
                        self.isRunning = false
                    default: break
                    }
                }
            }
            // 更新内存历史并存盘（这个用户的专属记忆）
            self.loadedHistory += newMessages
            try? self.store.save(sessionId: self.sessionId, messages: self.loadedHistory)
            self.rememberActiveSession()   // 标记为最近活跃，重开 App 恢复到这段

            // Hermes 式记忆复盘：后台让模型提炼「关于用户的稳定事实」写入长期记忆。
            // 用一个独立的轻量 LLM 客户端，不影响主对话。
            if let url = URL(string: self.config.baseURL) {
                let reviewLLM = OpenAIClient(baseURL: url, apiKey: self.config.apiKey, model: self.config.model)
                let added = await self.reviewer.review(
                    recentMessages: newMessages, using: reviewLLM, into: self.memory)
                if !added.isEmpty {
                    self.mcpStatus = "📝 已记住 \(added.count) 条关于你的信息"
                    // 同步进检索库：建 FTS5 索引 + 算 embedding，之后可被 search_memory 语义检索到
                    for fact in added { _ = try? self.retriever?.remember(fact) }
                }
                // 记忆整合：facts 攒多了就归纳进用户画像、去冗余，防止无限膨胀。
                if self.consolidator.shouldConsolidate(self.memory) {
                    let did = await self.consolidator.consolidate(self.memory, using: reviewLLM)
                    if did { self.mcpStatus = "🧹 已整理长期记忆" }
                }
            }
        }
    }

    // MARK: 记忆读写（供 MemoryView 查看/编辑，让记忆透明可控）

    func memoryProfile() -> String { memory.loadUserProfile() }
    func memoryFacts() -> [String] { memory.loadFacts() }
    func saveMemoryProfile(_ text: String) { memory.saveUserProfile(text) }
    func removeMemoryFact(_ fact: String) { memory.removeFact(fact) }

    /// 是否已有画像（决定“发现”页是否个性化）。
    var hasProfile: Bool {
        !memory.loadUserProfile().trimmingCharacters(in: .whitespaces).isEmpty || !memory.loadFacts().isEmpty
    }

    /// 批量把英文标题翻译成中文（供“发现”页标题翻译）。
    /// 返回与输入等长的中文数组；无云端/失败则原样返回。
    func translateToChinese(_ texts: [String]) async -> [String] {
        guard !texts.isEmpty, let url = URL(string: config.baseURL) else { return texts }
        let llm = OpenAIClient(baseURL: url, apiKey: config.apiKey, model: config.model)
        let numbered = texts.enumerated().map { "\($0 + 1). \($1)" }.joined(separator: "\n")
        let sys = """
        把下面每一行英文标题翻译成简洁、地道的中文。严格按「序号. 中文译文」逐行输出，
        行数与输入完全一致，不要合并、不要多余说明。已经是中文的原样返回。
        """
        do {
            let reply = try await llm.stream(systemPrompt: sys, messages: [.user(numbered)], tools: []) { _ in }
            let text = reply.assistantText.isEmpty ? reply.text : reply.assistantText
            // 解析「序号. 译文」
            var map: [Int: String] = [:]
            for line in text.split(separator: "\n") {
                let s = line.trimmingCharacters(in: .whitespaces)
                guard let dot = s.firstIndex(of: ".") ?? s.firstIndex(of: "、"),
                      let n = Int(s[s.startIndex..<dot].trimmingCharacters(in: .whitespaces)) else { continue }
                let zh = s[s.index(after: dot)...].trimmingCharacters(in: .whitespaces)
                if !zh.isEmpty { map[n] = zh }
            }
            return texts.enumerated().map { map[$0 + 1] ?? $1 }
        } catch { return texts }
    }

    /// 用中文总结一段内容（论文摘要/文章）。供详情页“AI 中文总结”。
    func summarizeInChinese(title: String, body: String) async -> String {
        guard let url = URL(string: config.baseURL) else { return "" }
        let llm = OpenAIClient(baseURL: url, apiKey: config.apiKey, model: config.model)
        let sys = """
        用中文简洁总结下面的内容（论文/文章）。输出：
        1) 一句话核心结论；
        2) 3-5 个要点（每条一行，以「-」开头）。
        面向懂技术的读者，术语可保留英文。不要寒暄。
        """
        do {
            let reply = try await llm.stream(systemPrompt: sys,
                messages: [.user("标题：\(title)\n\n内容：\(String(body.prefix(4000)))")], tools: []) { _ in }
            return reply.assistantText.isEmpty ? reply.text : reply.assistantText
        } catch { return "总结失败：\(error.localizedDescription)" }
    }

    /// 从用户画像推导“发现”页的检索关键词。
    /// 返回：英文关键词（给 arXiv/HackerNews/GitHub）+ 中文岗位词（给 Boss）+ 中文兴趣词（给中文热榜筛选）。
    /// 无画像或无云端时返回 nil，调用方用默认词。
    func discoveryKeywords() async -> (en: String, zhJob: String, zhInterests: [String])? {
        let profile = memory.loadUserProfile()
        let facts = memory.loadFacts().joined(separator: "\n")
        let combined = (profile + "\n" + facts).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !combined.isEmpty, let url = URL(string: config.baseURL) else { return nil }
        let llm = OpenAIClient(baseURL: url, apiKey: config.apiKey, model: config.model)
        let sys = """
        你是内容推荐关键词生成器。仅依据下面这位用户的真实画像，提炼他最关心的领域，
        输出用于信息检索的关键词。严格返回一行 JSON：
        {"en":"3-6个能代表该用户兴趣的英文关键词，空格分隔","zhJob":"最贴合该用户的中文岗位/身份词","zhInterests":["3-8个中文兴趣关键词，用于从中文热榜里筛选相关内容"]}
        要求：关键词必须来自画像本身，不同用户结果应明显不同；不要套用任何示例；不要编造画像里没有的方向。
        只输出 JSON，不要多余文字。
        """
        do {
            let reply = try await llm.stream(systemPrompt: sys,
                messages: [.user("用户画像：\n\(String(combined.prefix(2000)))")], tools: []) { _ in }
            let text = (reply.assistantText.isEmpty ? reply.text : reply.assistantText)
            guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}") else { return nil }
            let json = String(text[start...end])
            guard let data = json.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            let en = (obj["en"] as? String) ?? ""
            let zh = (obj["zhJob"] as? String) ?? ""
            let interests = (obj["zhInterests"] as? [String]) ?? []
            guard !en.isEmpty else { return nil }
            return (en, zh.isEmpty ? en : zh, interests)
        } catch { return nil }
    }

    /// 用抓取到的网页内容，让云端 LLM 总结用户画像并写入长期记忆。
    /// 供“了解我”引导流程调用。返回总结出的画像文本（也已写入 memory）。
    /// 注意：画像总结走云端（需要较强的归纳能力），端侧小模型不适合。
    func summarizeProfile(from pageDumps: [String], site: String) async -> String {
        let joined = pageDumps.joined(separator: "\n\n---\n\n")
        guard !joined.trimmingCharacters(in: .whitespaces).isEmpty,
              let url = URL(string: config.baseURL) else { return "" }
        let llm = OpenAIClient(baseURL: url, apiKey: config.apiKey, model: config.model)
        let sys = """
        你是用户画像分析师。下面是从「\(site)」抓取的两方面内容：
        ①【推荐流·多批】——平台推荐给该用户的内容，最能反映其兴趣偏好（算法投其所好）；
        ②【浏览历史】——用户实际看过的内容。
        请综合两者，总结这个用户的兴趣、偏好、领域、习惯，输出 5-10 条**关于用户的稳定事实**，
        每条一行、以「- 」开头、简洁具体（如「- 关注 AI 推理加速与端侧部署」）。
        推荐流反映潜在兴趣，浏览历史反映真实行为，两者印证的兴趣更可信。
        只输出事实列表，不要寒暄、不要编造页面里没有的信息。
        """
        do {
            let reply = try await llm.stream(
                systemPrompt: sys,
                messages: [.user("以下是页面内容：\n\n\(String(joined.prefix(12000)))")],
                tools: []) { _ in }
            let text = reply.assistantText.isEmpty ? reply.text : reply.assistantText
            // 拆成一条条事实写入记忆
            let facts = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            for f in facts { memory.appendFact(f); _ = try? retriever?.remember(f) }
            return text
        } catch {
            return ""
        }
    }


    // MARK: 选择推理后端（云 API / 端侧 llama.cpp）

    /// 当前使用本地端侧模型？可运行时切换（会话面板里的分段控件）。默认取登录配置。
    @Published var useLocalBackend: Bool = false

    /// 运行时切换云/端后端。运行中不允许切；本地无模型文件时切回云并提示。
    func setLocalBackend(_ local: Bool) {
        guard !isRunning, local != useLocalBackend else { return }
        if local && !hasLocalModel() {
            mcpStatus = "未找到本地模型：Models/\(config.localModelId).gguf，请先在「本地模型」里下载"
            return
        }
        useLocalBackend = local
        mcpStatus = local ? "已切到端侧模型（\(config.localModelId)）" : "已切到云端模型（\(config.model)）"
    }

    /// 本地是否已存在当前 localModelId 对应的 gguf。
    func hasLocalModel() -> Bool {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let path = docs.appendingPathComponent("Models/\(config.localModelId).gguf").path
        return FileManager.default.fileExists(atPath: path)
    }

    /// 供 UI 展示的后端名。
    var cloudModelName: String { config.model.isEmpty ? "云端" : config.model }
    var localModelName: String { config.localModelId.isEmpty ? "本地" : config.localModelId }

    /// 根据当前后端返回 LLMClient。云/端各缓存一个，切换互不影响。
    private var cachedLocal: (any LLMClient)?
    private var cachedCloud: (any LLMClient)?
    private func makeLLM() async throws -> any LLMClient {
        if useLocalBackend {
            if let cachedLocal { return cachedLocal }
            mcpStatus = "正在加载本地模型…"
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let modelPath = docs.appendingPathComponent("Models/\(config.localModelId).gguf").path
            guard FileManager.default.fileExists(atPath: modelPath) else {
                mcpStatus = ""
                throw NSError(domain: "local", code: -1, userInfo: [
                    NSLocalizedDescriptionKey: "未找到本地模型文件：Models/\(config.localModelId).gguf。请先在「本地模型」里下载。"
                ])
            }
            let client = try await Task.detached(priority: .userInitiated) {
                try LlamaClient(modelPath: modelPath)
            }.value
            cachedLocal = client
            mcpStatus = "本地模型已就绪（离线）"
            return client
        }
        if let cachedCloud { return cachedCloud }
        guard let url = URL(string: config.baseURL) else {
            throw NSError(domain: "config", code: -1,
                userInfo: [NSLocalizedDescriptionKey: "云端 Base URL 无效"])
        }
        let client = OpenAIClient(baseURL: url, apiKey: config.apiKey, model: config.model)
        cachedCloud = client
        return client
    }

    // MARK: 中断

    /// 停止正在跑的 agent（对应"停止"按钮）。
    func stop() {
        runningTask?.cancel()
        // 若正卡在权限询问上，视为拒绝，解除阻塞
        permissionContinuation?.resume(returning: false)
        permissionContinuation = nil
        pendingPermission = nil
        isRunning = false
    }

    // MARK: 权限询问（工具执行前弹窗）

    /// 由 Agent 的 permissionHandler 调用。已授权过的工具直接放行；否则弹窗询问（仅第一次）。
    func requestPermission(tool: String, args: [String: JSONValue]) async -> Bool {
        if grantedTools.contains(tool) { return true }   // 用过一次就不再问
        let detail = args.map { "\($0)=\($1.stringValue ?? "\($1)")" }.joined(separator: ", ")
        return await withCheckedContinuation { cont in
            Task { @MainActor in
                self.permissionContinuation = cont
                self.pendingPermission = PendingPermission(toolName: tool, detail: detail)
            }
        }
    }

    /// UI 回调：用户对权限请求做出选择。允许则记住该工具，以后不再询问。
    func resolvePermission(_ allowed: Bool) {
        if allowed, let name = pendingPermission?.toolName {
            grantedTools.insert(name)
            UserDefaults.standard.set(Array(grantedTools), forKey: Self.grantedKey)
        }
        permissionContinuation?.resume(returning: allowed)
        permissionContinuation = nil
        pendingPermission = nil
    }

    /// 清对话历史（不动长期记忆——记忆是跨会话积累的资产）。
    func clearHistory() {
        bubbles.removeAll()
        loadedHistory.removeAll()
        try? store.delete(sessionId: sessionId)
    }

    /// 本地插入一条 assistant 气泡（用于 /help 等命令输出，不走 LLM）。
    func appendAssistantNote(_ text: String) {
        bubbles.append(Bubble(role: .assistant, text: text))
    }

    /// 清空长期记忆（用户画像 + 记住的事实）。
    func clearMemory() {
        memory.clear()
        mcpStatus = "已清空长期记忆"
    }

    private static func describe(_ args: [String: JSONValue]) -> String {
        args.map { "\($0)=\($1.stringValue ?? "\($1)")" }.joined(separator: ", ")
    }

    /// 构建技能库：内置示例 skill + 用户下载并启用的 skill（SkillStore）。
    @MainActor
    private static func buildSkillRegistry() -> SkillRegistry {
        var skills = builtinSkills()
        // 合并用户下载且启用的 skill（同名以下载的为准）
        let downloaded = SkillStore.shared.enabledSkills()
        let builtinNames = Set(skills.map { $0.name })
        skills += downloaded.filter { !builtinNames.contains($0.name) }
        return SkillRegistry(skills: skills)
    }

    /// 内置示例技能。
    private static func builtinSkills() -> [Skill] {
        return [
            Skill(
                name: "code-reviewer",
                description: "当用户让你审查代码时使用",
                content: """
                以资深工程师视角审查代码，按顺序检查并给出可执行建议：
                1. 正确性：边界条件、空值、并发问题
                2. 可读性：命名、函数长度、重复
                3. 安全：注入、越权、密钥泄露
                4. 性能：不必要的循环/分配
                每条问题标注严重级别（高/中/低）。
                """
            ),
            Skill(
                name: "web-browsing",
                description: "用内嵌浏览器操作网页（读正文/点击/填表/滚动/抓数据/在已登录站点操作）时加载",
                content: """
                你有两个浏览器原语，作用于同一个带用户登录态的可见 WebView：
                - browser_eval(js)：执行 JS 函数体，可用 await，用 return 返回（对象自动 JSON 化）
                - browser_wait(selector?)：轮询等元素出现 / 页面就绪

                黄金法则：每次导航或点击后，先 browser_wait 再读取——直接读会读到空内容。

                套路（按实际 DOM 改选择器，别套死模板）：
                · 打开：browser_eval `location.href="https://…"; return "go";` 然后 browser_wait()
                · 读正文：克隆 body，删 script/style/nav/footer，取 article||main||body 的 textContent
                · 点击：querySelector(sel).scrollIntoView(); .click()，点完 browser_wait("预期新元素")
                · 填表：设 el.value 后派发 input/change 事件（bubbles:true），否则响应式框架不认
                · 抓列表：return JSON.stringify([...querySelectorAll(".item")].map(n=>({...})))
                · 等异步：eval 里 for 循环 + await setTimeout 轮询直到元素出现

                定位技巧：先 return document.title+location.href 确认页面；再 return body.innerText.slice(0,500) 看结构；再探选择器。

                限制（如实告知用户）：需登录的站点先让用户在「打开浏览器」界面登一次；反爬站点可能返回空页/验证码；跨域 iframe 读不到。
                """
            ),
        ]
    }
}

// MARK: - 登录后的 Agent 主界面

struct AgentView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var vm: AgentViewModelHolder = AgentViewModelHolder()
    @State private var showMenu = false
    @State private var showMCP = false
    @State private var showMemory = false
    @State private var showBrowserChat = false
    @State private var showSkills = false
    @State private var showModels = false
    @State private var showOnboard = false
    @State private var showDiscover = false
    @State private var showDocPicker = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                Divider()
                if let status = vm.model?.mcpStatus, !status.isEmpty {
                    Text(status).font(.caption2).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.vertical, 4)
                        .background(Color(.systemGray6))
                }
                chatArea
                inputBar
            }
            .navigationBarHidden(true)
        }
        .onAppear {
            vm.configure(identity: app.identity, config: app.config,
                         sessionId: app.sessionId, mcpServers: app.mcpServers)
        }
        .sheet(isPresented: $showMenu) {
            if let model = vm.model {
                SessionMenuSheet(
                    vm: model,
                    onMemory: { showMenu = false; showMemory = true },
                    onBrowser: { showMenu = false; showBrowserChat = true },
                    onMCP: { showMenu = false; showMCP = true },
                    onSkills: { showMenu = false; showSkills = true },
                    onModels: { showMenu = false; showModels = true },
                    onOnboard: { showMenu = false; showOnboard = true },
                    onDiscover: { showMenu = false; showDiscover = true },
                    onLogout: { showMenu = false; app.logout() }
                )
                .environmentObject(app)
                .presentationDetents([.large, .medium])
                .presentationDragIndicator(.visible)
            }
        }
        .sheet(isPresented: $showMemory) {
            if let model = vm.model { MemoryView(vm: model) }
        }
        .sheet(isPresented: $showMCP) {
            MCPConfigView { servers in
                // 保存后重新加载 MCP 工具
                Task { await vm.model?.reloadMCP(servers) }
            }
            .environmentObject(app)
        }
        .fullScreenCover(isPresented: $showBrowserChat) {
            if let model = vm.model {
                BrowserChatView(vm: model)
            }
        }
        .sheet(isPresented: $showSkills) {
            SkillManagerView()
        }
        .sheet(isPresented: $showModels) {
            ModelManagerView().environmentObject(app)
        }
        .fullScreenCover(isPresented: $showOnboard) {
            if let model = vm.model {
                ProfileOnboardingView(vm: model)
            }
        }
        .sheet(isPresented: $showDiscover) {
            if let model = vm.model {
                DiscoverView(vm: model, openBossInBrowser: { url, keyword in
                    showDiscover = false
                    // 复用会话：同关键词且未过期则秒开，不重复搜索；否则搜最新岗位并让 agent 分析
                    let didSearch = SharedBrowser.shared.openBossSearch(url: url, keyword: keyword)
                    if didSearch {
                        model.pendingAutoPrompt = """
                        我在 Boss直聘 搜索「\(keyword)」岗位。请按步骤：\
                        1) 用 browser_wait 等页面职位列表加载出来；\
                        2) 用 browser_eval 读取当前页面里的职位卡片，抽出每条的 title(岗位名)、company(公司)、salary(薪资)、location(地点)、url(详情链接)、tags(技能要求)；\
                        3) 调 save_jobs 把这些岗位保存到招聘页（会自动累加去重、最多 44 条）；\
                        4) 结合我的画像简要点评哪些最适合我。若页面要求登录，先提示我登录。
                        """
                    }
                    showBrowserChat = true
                })
            }
        }
        .alert("允许使用工具？", isPresented: Binding(
            get: { vm.model?.pendingPermission != nil },
            set: { if !$0 { vm.model?.resolvePermission(false) } }
        ), presenting: vm.model?.pendingPermission) { _ in
            Button("允许") { vm.model?.resolvePermission(true) }
            Button("拒绝", role: .cancel) { vm.model?.resolvePermission(false) }
        } message: { p in
            Text("Agent 想调用「\(p.toolName)」\(p.detail.isEmpty ? "" : "\n参数：\(p.detail)")")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(Theme.brandGradient)
                .frame(width: 40, height: 40)
                .overlay(Text(String(app.identity.agentName.prefix(1))).foregroundStyle(.white).bold())
            VStack(alignment: .leading, spacing: 2) {
                Text(app.identity.agentName).font(.headline)
                Text("\(app.identity.userName) 的专属 Agent")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                withAnimation { vm.model?.startNewSession() }
            } label: {
                Image(systemName: "square.and.pencil").font(.title3)
            }
            .disabled(vm.model?.isRunning ?? false)
            Button { showMenu = true } label: {
                Image(systemName: "ellipsis.circle").font(.title2)
            }
        }
        .padding(.horizontal).padding(.vertical, 10)
    }

    private var chatArea: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if let model = vm.model {
                    LazyVStack(spacing: 10) {
                        if model.bubbles.isEmpty {
                            emptyHint.padding(.top, 60)
                        }
                        ForEach(model.bubbles) { bubble in
                            BubbleRow(bubble: bubble).id(bubble.id)
                                .transition(.asymmetric(
                                    insertion: .move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.95)),
                                    removal: .opacity
                                ))
                        }
                    }
                    .padding()
                    .animation(.spring(response: 0.35, dampingFraction: 0.8), value: model.bubbles.count)
                }
            }
            .onChange(of: vm.model?.bubbles.count ?? 0) { _ in
                if let last = vm.model?.bubbles.last {
                    withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
    }

    private var emptyHint: some View {
        VStack(spacing: 10) {
            Image(systemName: "bubble.left.and.text.bubble.right")
                .font(.system(size: 44)).foregroundStyle(.secondary)
            Text("你好，我是 \(app.identity.agentName)").font(.title3.bold())
            Text("试试：现在几点？算 (12+8)*3，或抓一个网址给我看看")
                .font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 40)
    }

    private var inputBar: some View {
        VStack(spacing: 0) {
            // 已选文件提示条
            if let fileName = vm.model?.pendingFileName {
                HStack(spacing: 6) {
                    Image(systemName: "doc.fill").font(.caption).foregroundStyle(.blue)
                    Text(fileName).font(.caption).lineLimit(1)
                    Spacer()
                    Button {
                        vm.model?.pendingFilePath = nil
                        vm.model?.pendingFileName = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Color.blue.opacity(0.08))
                .cornerRadius(8)
                .padding(.horizontal).padding(.top, 6)
            }

            HStack(spacing: 8) {
                Button { showDocPicker = true } label: {
                    Image(systemName: "paperclip").font(.title3)
                }
                .disabled(vm.model?.isRunning ?? false)

                TextField("和 \(app.identity.agentName) 说点什么…", text: Binding(
                    get: { vm.model?.input ?? "" },
                    set: { vm.model?.input = $0 }
                ), axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...4)
                    .disabled(vm.model?.isRunning ?? false)
                if vm.model?.isRunning ?? false {
                    Button { vm.model?.stop() } label: {
                        Image(systemName: "stop.circle.fill").font(.title2).foregroundStyle(.red)
                    }
                } else {
                    Button { vm.model?.send() } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.title2)
                    }
                    .disabled((vm.model?.input.trimmingCharacters(in: .whitespaces).isEmpty ?? true)
                              && vm.model?.pendingFilePath == nil)
                }
            }
            .padding()
        }
        .background(.bar)
        .fileImporter(isPresented: $showDocPicker,
                      allowedContentTypes: [.pdf, .plainText,
                                            .init(filenameExtension: "docx")!, .init(filenameExtension: "doc")!,
                                            .init(filenameExtension: "pptx")!, .init(filenameExtension: "ppt")!,
                                            .init(filenameExtension: "xlsx")!, .init(filenameExtension: "xls")!,
                                            .init(filenameExtension: "epub")!,
                                            .init(filenameExtension: "csv")!, .init(filenameExtension: "rtf")!],
                      allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                handlePickedFile(url)
            }
        }
    }

    private func handlePickedFile(_ url: URL) {
        guard url.startAccessingSecurityScopedResource() else { return }
        defer { url.stopAccessingSecurityScopedResource() }

        let dest = FileManager.default.temporaryDirectory.appendingPathComponent(url.lastPathComponent)
        try? FileManager.default.removeItem(at: dest)
        try? FileManager.default.copyItem(at: url, to: dest)

        vm.model?.pendingFilePath = dest.path
        vm.model?.pendingFileName = url.lastPathComponent
    }
}


/// 持有 AgentViewModel 的壳 —— 因为 VM 的初始化依赖 AppState（onAppear 才拿得到），
/// 用一个可观察 holder 延迟创建，并把内部 VM 的变化透传给视图。
@MainActor
final class AgentViewModelHolder: ObservableObject {
    @Published var model: AgentViewModel?
    private var configured = false
    private var cancellables = Set<AnyCancellable>()

    func configure(identity: AppState.Identity, config: AppState.ModelConfig, sessionId: String,
                   mcpServers: [AppState.MCPServerConfig] = []) {
        guard !configured else { return }
        configured = true
        let m = AgentViewModel(identity: identity, config: config, sessionId: sessionId, mcpServers: mcpServers)
        // 推迟到下一个 runloop，避免在 .onAppear 的 view update 周期内改 @Published
        // （否则报 "Publishing changes from within view updates is not allowed"）。
        Task { @MainActor [weak self] in
            guard let self else { return }
            // 把内部 VM 的 objectWillChange 透传出去，驱动界面刷新
            m.objectWillChange.sink { [weak self] in
                self?.objectWillChange.send()
            }.store(in: &self.cancellables)
            self.model = m
            // 启动时若已有 MCP 配置，后台加载其工具
            if !mcpServers.isEmpty {
                await m.reloadMCP(mcpServers)
            }
        }
    }
}

// MARK: - 气泡

