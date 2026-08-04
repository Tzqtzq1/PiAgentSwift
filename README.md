# Pi Agent · Swift 版（iOS）

把 [`earendil-works/pi`](https://github.com/earendil-works/pi)（74k★ 的 TypeScript agent harness，21 万行）的**核心 agent loop**，用 Swift 重写成一个可在 iOS 运行的最小内核 + SwiftUI 聊天 App。

> 这不是逐行翻译 21 万行 TS——那既不现实也无意义（TUI、CLI、Node 环境在 iOS 上用不上）。这里抽取的是 agent 的**灵魂**：`调模型 → 若要调工具则执行并回喂 → 循环直到收敛`。所有 coding agent（Claude Code / pi / OpenCode）共用这套骨架。

## 已验证

- ✅ `swift build` 编译通过
- ✅ `swift test` 16 个测试全过（含真连 DeepWiki 的 MCP 端到端测试）
- ✅ **MCP 端到端实测**：用 `MCPClient` 真连公开的 DeepWiki MCP server（`https://mcp.deepwiki.com/mcp`），成功 `initialize → tools/list → tools/call`，问「sst/opencode 用什么语言」得到正确回答「TypeScript」。实测中还抓出并修复了一个真实 bug：SSE 响应用 CRLF 换行，残留的 `\r` 会破坏 JSON 解析（`extractJSON` 已按 `\r\n` 归一）。

## 功能清单

- **agent loop**：调模型 → 执行工具 → 回喂 → 循环收敛
- **OpenAI 兼容流式客户端**：接任意兼容后端
- **工具**：当前时间、计算器、HTTP 联网抓取、记忆搜索、创建提醒(EventKit)
- **会话持久化**：整段对话存盘，App 重开自动续接
- **记忆压缩 (compaction)**：对话过长时把旧历史摘要化，防 context 爆（参考 OpenCode）
- **Hermes 式长期记忆**：agent 每轮后台复盘，主动提炼「关于用户的稳定事实」写入分层记忆（用户画像 + 事实），下次自动注入 prompt——「越用越懂你」（参考 NousResearch/hermes-agent）
- **记忆整合 (consolidation)**：facts 攒到阈值时归纳进用户画像、去重去过时，防止记忆无限膨胀撑爆 prompt（Hermes 的 curated memory）
- **记忆搜索**：`search_memory` 工具让 agent 主动检索长期记忆。两阶段检索：**SQLite FTS5 全文粗筛 → 本地向量精排**（余弦相似度重排，参考 Osaurus + 生产级 RAG 套路）。embedding 用苹果 NaturalLanguage 本地词向量，离线；不可用时降级为纯 FTS5
- **Skill 技能**：带 frontmatter 的操作手册，按需加载注入（参考 OpenCode 的 SKILL.md）
- **MCP 客户端**：连远程 URL 型 MCP server，把远端工具接入 agent（iOS 唯一可行的 MCP 形态）
- **权限系统**：每个工具有 allow/ask/deny 级别；有副作用的工具（联网/MCP/写系统）执行前弹窗询问用户（参考 OpenCode 的 per-tool permission）
- **中断 / 停止**：跑到一半可点"停止"按钮取消（Swift Task cancellation）
- **友好错误**：LLM/网络错误给出可操作的中文提示（401→检查 Key、429→额度不足…）
- **iOS 原生工具**：创建系统提醒（EventKit），让 agent 能在设备上办事
- **内嵌浏览器搜索/读网页**（方案 C）：WKWebView 后台加载页面（能跑 JS），注入 JS 抽正文——`web_search`（DuckDuckGo HTML 版抽结果列表）+ `browse_page`（渲染后正文转文本）。思路借鉴 web-access skill（页面内 eval JS 提取文本）
- **端侧 MLX 本地模型**：可切换成 iPhone 本地推理（Apple MLX），完全离线跑，隐私零外泄。云/端侧一键切换——agent 其余部分（工具/记忆/权限）完全不改，因为都只依赖 `LLMClient` 抽象

## 三块能力（对照 OpenCode）

| 能力 | 文件 | 对应 OpenCode | 做法 |
|---|---|---|---|
| **记忆 / 压缩** | `Core/Compactor.swift` | `session/compaction.ts` | 保留最近 N 条原文，更早的用摘要模型压成一段，支持增量合并 |
| **长期记忆** | `Core/MemoryStore.swift` + `Core/MemoryReviewer.swift` | 参考 Hermes | 每轮后台复盘提炼「关于用户的稳定事实」→ 分层存储 → 注入 prompt，越用越懂你 |
| **记忆整合** | `Core/MemoryConsolidator.swift` | Hermes curated memory | facts 攒到阈值 → 归纳进用户画像、去重去过时 → 压缩 facts，防膨胀 |
| **记忆检索** | `Core/MemoryDatabase.swift` + `Core/MemoryRetriever.swift` + `Core/Embedder.swift` | Osaurus + 生产级 RAG | SQLite FTS5 全文粗筛 → 本地向量(NLEmbedding)余弦精排；两阶段，快且准 |
| **Skill** | `Core/Skill.swift` + `Tools/LoadSkillTool.swift` | `skill/` + `tool/skill.ts` | 发现 `*.md`(带 name/description frontmatter) → 清单进 prompt → 模型调 `load_skill` 按需拉全文 |
| **MCP** | `LLM/MCPClient.swift` | `mcp/` | JSON-RPC over Streamable HTTP：initialize → tools/list → tools/call，每个远端工具包成本地 Tool |

> iOS 说明：MCP 只做「远程 URL 型」——stdio（本地子进程）型被 iOS 沙箱禁止。Skill 文件可放进 App bundle 的 `Skills/` 目录（`*.md`），启动自动 discover；没有则用内置示例。

### 在 App 里连 MCP

登录进 agent 后，点右上 `…` →「连接 / 管理 MCP」→ 填一个远程 MCP server 的 URL（Streamable HTTP 端点，需要鉴权就填 Authorization）→ 保存。agent 会后台加载该 server 的工具，顶部提示「已连接 MCP，加载 N 个工具」，之后对话中模型即可调用这些远端工具。配置持久化，重开自动重连。

## 目录结构

```
PiAgentSwift/
├── Package.swift
├── Sources/
│   ├── PiAgentKit/                 # 核心库（可被 iOS App 依赖）
│   │   ├── Core/
│   │   │   ├── Messages.swift      # 消息模型（对应 pi 的 AgentMessage）
│   │   │   ├── JSONValue.swift     # 动态 JSON（工具参数 / schema）
│   │   │   ├── Tool.swift          # 工具协议（对应 pi 的 AgentTool）
│   │   │   ├── AgentEvent.swift    # 事件 + LLMClient 协议（对应 StreamFn）
│   │   │   └── Agent.swift         # ★ agent loop（对应 pi 的 agent-loop.ts）
│   │   ├── LLM/
│   │   │   └── OpenAIClient.swift  # OpenAI 兼容流式客户端（URLSession/SSE）
│   │   ├── Core/SessionStore.swift # 会话持久化（对应 pi 的 session/jsonl-repo）
│   │   └── Tools/
│   │       ├── BuiltinTools.swift  # 示例工具：当前时间、计算器
│   │       └── HTTPFetchTool.swift # 联网工具：抓取 URL 文本
│   └── PiAgentDemo/main.swift      # 命令行 demo（Mac 上验证内核）
├── Tests/PiAgentKitTests/          # 单元测试（mock LLM，无需 API key）
└── iOSApp/                         # SwiftUI iOS 界面（登录即 agent）
    ├── PiAgentApp.swift            # 入口：按登录态切换 登录页 / agent 页
    ├── AppState.swift              # 登录态 + 身份 + 模型配置 + MCP 配置（持久化）
    ├── LoginView.swift             # 登录页：设定身份 + 人设 + 模型
    ├── AgentView.swift             # 登录后：你的专属 agent 聊天主界面
    ├── MCPConfigView.swift         # MCP server 配置界面
    ├── MemoryView.swift            # 记忆查看/编辑界面（记忆透明可控）
    ├── ReminderTool.swift          # iOS 原生工具：创建提醒（EventKit）
    ├── MLXClient.swift             # 端侧 MLX 本地模型适配器（实现 LLMClient）
    ├── WebBrowserTool.swift        # 内嵌浏览器网页转文本（WKWebView，方案 C）
    └── WebSearchTool.swift         # 内嵌浏览器搜索（WKWebView + DuckDuckGo，方案 C）
```

## 「登录即 Agent」的设计

打开 App → **登录页**（填你的名字、给 agent 起名和设定人设、填模型配置）→ 点「进入」→ 整个 App 就是**你的专属 agent**：

- **身份驱动人设**：你设定的 agent 名字 + 人设，直接拼成 system prompt，决定"登录后这个 agent 是谁"。
- **按用户隔离记忆**：会话 id = `user_<你的名字>`，不同人登录各自独立的对话历史（`SessionStore`）。
- **登录态持久化**：身份和配置存 `UserDefaults`，App 重开保持登录，历史自动恢复。
- **菜单**（右上 …）：清空对话记忆 / 退出登录。
- agent 自带三个工具：当前时间、计算器、HTTP 联网抓取。

## 三个核心设计（对应 pi 的哪部分）

| 本项目 | pi 里的对应物 | 作用 |
|---|---|---|
| `Agent.run()` 里的 `while` 循环 | `agent-loop.ts` 的 `runLoop` | agent 的灵魂：调模型→执行工具→回喂→循环 |
| `LLMClient` 协议 | `StreamFn` | 抽象掉具体模型，换后端不动 loop |
| `Tool` 协议 | `AgentTool` | 工具 = 名字+描述+schema+execute |
| `AgentEvent` 事件流 | `AgentEvent` | UI 订阅它做流式渲染 |

关键点（都从 pi 学来）：
- **工具结果回喂**：执行完工具，把结果作为 `toolResult` 消息塞回上下文，模型下一轮就能看到——这是 agent「会用工具」的本质。
- **截断保护**：模型输出被 token 上限截断时（`stopReason == .length`），工具参数可能不完整，全部失败回喂而非贸然执行（对应 pi 的 `failToolCallsFromTruncatedMessage`）。
- **终止判断**：模型不再发起 tool call = 正常结束；或所有工具都要求 terminate。

## 在 Mac 上先验证内核

```bash
cd PiAgentSwift
swift test                              # 不需要 API key，验证 loop 逻辑

export LLM_API_KEY=sk-xxx               # 真跑一次（OpenAI 兼容即可）
# export LLM_BASE_URL=https://api.deepseek.com/v1   # 换 DeepSeek/Qwen/Kimi/本地…
# export LLM_MODEL=deepseek-chat
swift run PiAgentDemo "现在几点？再算 (12+8)*3"
```

## 跑成 iOS App（Xcode）

仓库已包含可直接运行的 `PiAgent.xcodeproj`，它会引用当前目录中的本地 `PiAgentKit` Package：

1. 用 Xcode 打开 `PiAgent.xcodeproj`。
2. 运行模拟器：顶部 Scheme 选择 **PiAgent** 和任意 iPhone 模拟器，点击 ▶。
3. 安装到真机：连接 iPhone，在 PiAgent target 的 **Signing & Capabilities** 中选择自己的 Team；如 Bundle Identifier 冲突，改成自己唯一的标识，然后选择该 iPhone 并点击 ▶。
4. 首次启动后，在登录页填写名字和 API Key（展开「模型配置」），点「进入」。
5. 试着输入：`现在几点？再帮我算 (12+8)*3`。杀掉重开后登录态和历史仍会保留。

工程已经配置 iOS 16 最低版本、EventKit 提醒事项权限说明和自动签名。`MLXClient` 默认通过 `#if canImport` 使用占位实现；不添加 MLX 依赖时仍可正常构建并使用云 API。要启用本地模型，见下方「端侧 MLX」。

## iOS 的边界（重要）

pi 原本有 shell、文件系统、子进程等工具——**这些在 iOS 沙箱里被禁止**（和之前聊的 Osaurus 同理）。所以这里内置的示例工具（时间、计算器）是 iOS 沙箱内安全的。iOS 上做 agent，工具应聚焦于：
- App 内数据、HealthKit/日历/定位（需权限）、网络 API、设备能力
- **不要**指望跑 shell、开子进程、访问任意文件系统

## 端侧 MLX 本地模型

让整个 agent 完全跑在 iPhone 本地，离线、隐私零外泄。基于 Apple 的 [mlx-swift-lm](https://github.com/ml-explore/mlx-swift-lm)。

**为什么切换后端不用改 agent**：agent loop / 工具 / 记忆 / 权限全部只依赖 `LLMClient` 协议。`MLXClient` 只是这个协议的另一个实现（对应云端的 `OpenAIClient`）。这就是当初把 LLM 抽象成协议的价值。

**在 Xcode 里启用**：
1. File → Add Package Dependencies → `https://github.com/ml-explore/mlx-swift-lm`，把 **MLXLLM / MLXLMCommon / MLXHuggingFace** 加到 App target。
2. `MLXClient.swift` 里的 `#if canImport(MLXLMCommon)` 分支会自动启用真实推理代码（当前基于 `ChatSession` + `streamResponse` API）。
3. 登录页展开「模型配置」→ 打开「使用本地模型」→ 进入。首次会下载量化权重（如 `gemma3_1B_qat_4bit`，约几百 MB），之后离线可用。

**限制**：
- 只能在 **Apple Silicon 真机**（或 arm64 macOS）跑，模拟器/Intel 不行。
- 端侧小模型（1B/4bit）**function-calling 能力弱**，`MLXClient` 目前只做文本流式；需要复杂工具调用时切回云模型。
- MLX API 仍在演进；`MLXClient.swift` 用的是当前 `mlx-swift-lm` 的 `ChatSession` API，若上游有变按编译报错微调即可。

## 下一步可扩展

- 加更多 iOS 原生工具（联系人、定位、HealthKit、HTTP 请求）
- 端侧模型的工具调用（手动解析小模型输出的 function call）
- 记忆的向量检索（当前是关键词匹配，可升级 embedding）
