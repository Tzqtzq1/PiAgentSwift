<p align="center">
  <h1 align="center">PiAgent Swift</h1>
  <p align="center">
    在 iPhone 上运行的 AI Agent — 把 <a href="https://github.com/earendil-works/pi">pi</a> 的核心 agent loop 用 Swift 重写，配合 SwiftUI 聊天界面。
  </p>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Swift-5.9+-F05138?logo=swift&logoColor=white" alt="Swift 5.9+">
  <img src="https://img.shields.io/badge/iOS-16+-000000?logo=apple&logoColor=white" alt="iOS 16+">
  <img src="https://img.shields.io/badge/macOS-13+-000000?logo=apple&logoColor=white" alt="macOS 13+">
  <img src="https://img.shields.io/badge/License-MIT-blue" alt="MIT License">
</p>

---

> 不是逐行翻译 21 万行 TypeScript，而是抽取 agent 的核心骨架：**调模型 → 执行工具 → 回喂结果 → 循环收敛**。所有 coding agent（Claude Code / pi / OpenCode）共用这套模式。

## 特性

**Agent 内核**
- 完整的 agent loop：模型推理 → 工具执行 → 结果回喂 → 循环至收敛
- 截断保护：输出被 token 上限截断时，自动失败回喂而非执行不完整的工具调用
- 可中断：运行中随时停止（Swift Task cancellation）

**模型接入**
- OpenAI 兼容流式客户端 — 接入 DeepSeek / Qwen / Kimi / 本地 Ollama 等任意兼容后端
- 端侧 MLX 本地推理 — Apple Silicon 设备完全离线运行，隐私零外泄
- `LLMClient` 协议抽象 — 云端/本地一键切换，agent 逻辑无需改动

**记忆系统**
- 对话压缩（Compaction）— 历史过长时摘要化旧消息，防 context 溢出
- Hermes 式长期记忆 — 每轮后台复盘，提炼用户画像与事实，越用越懂你
- 记忆整合（Consolidation）— 事实攒到阈值时归纳去重，防止无限膨胀
- 两阶段检索 — SQLite FTS5 全文粗筛 + NLEmbedding 本地向量精排

**工具与扩展**
- 内置工具：当前时间、计算器、HTTP 抓取、记忆搜索、创建提醒（EventKit）
- 内嵌浏览器：WKWebView 后台加载 + JS 注入提取正文（搜索 + 读网页）
- MCP 客户端：连接远程 MCP server，动态接入外部工具
- Skill 技能系统：Markdown 操作手册按需加载注入
- 权限系统：allow / ask / deny 三级控制，副作用操作执行前弹窗确认

## 架构

```
┌─────────────────────────────────────────────────────┐
│  SwiftUI App (iOSApp/)                              │
│  LoginView → AgentView → MemoryView / MCPConfigView │
└─────────────────┬───────────────────────────────────┘
                  │ 依赖
┌─────────────────▼───────────────────────────────────┐
│  PiAgentKit (Sources/PiAgentKit/)                   │
│                                                     │
│  ┌─────────┐   ┌──────────┐   ┌──────────────────┐ │
│  │  Agent   │──▶│LLMClient │   │     Tools        │ │
│  │  Loop    │   │ protocol │   │ Time/Calc/HTTP/  │ │
│  │         │   ├──────────┤   │ Memory/Reminder/ │ │
│  │  while  │   │OpenAI    │   │ WebSearch/MCP/   │ │
│  │  ToolCall│   │MLX(local)│   │ Skill            │ │
│  │  → 回喂  │   │Llama.cpp │   └──────────────────┘ │
│  └─────────┘   └──────────┘                         │
│                                                     │
│  ┌─────────────────────────────────────────────┐    │
│  │  Memory: Compactor + MemoryStore + Retriever │    │
│  │  Session: SessionStore (JSONL 持久化)         │    │
│  │  Skill: discover *.md → load_skill 按需注入   │    │
│  └─────────────────────────────────────────────┘    │
└─────────────────────────────────────────────────────┘
```

### 核心抽象

| 协议 / 类型 | 职责 |
|---|---|
| `Agent` (actor) | Agent loop — 调模型、执行工具、回喂结果、循环至收敛 |
| `LLMClient` (protocol) | 模型抽象 — 换后端不动 loop |
| `Tool` (protocol) | 工具 = 名字 + 描述 + JSON Schema + execute |
| `AgentEvent` (enum) | 事件流 — UI 订阅做流式渲染 |

## 快速开始

### 命令行验证（Mac）

```bash
git clone https://github.com/Tzqtzq1/PiAgentSwift.git
cd PiAgentSwift

# 运行测试（不需要 API key）
swift test

# 真实对话（需要 OpenAI 兼容 API key）
export LLM_API_KEY=sk-xxx
# export LLM_BASE_URL=https://api.deepseek.com/v1
# export LLM_MODEL=deepseek-chat
swift run PiAgentDemo "现在几点？再算 (12+8)*3"
```

### iOS App（Xcode）

1. 用 Xcode 打开 `PiAgent.xcodeproj`
2. 选择 iPhone 模拟器或真机，点击 **▶** 运行
3. 首次启动在登录页填写名字和 API Key，点「进入」
4. 试试输入：`现在几点？再帮我算 (12+8)*3`

> 真机需要在 Signing & Capabilities 中选择自己的 Team。杀掉重开后登录态和历史自动恢复。

### 连接 MCP Server

登录后点右上 `…` →「连接 / 管理 MCP」→ 填入远程 MCP server 的 URL → 保存。agent 会后台加载工具并在对话中可用。配置持久化，重启自动重连。

> iOS 沙箱限制，MCP 仅支持远程 URL 型（Streamable HTTP），不支持 stdio 型。

## 目录结构

```
PiAgentSwift/
├── Package.swift                       # SPM 配置
├── Sources/
│   ├── PiAgentKit/                     # 核心库
│   │   ├── Core/
│   │   │   ├── Agent.swift             # Agent loop
│   │   │   ├── AgentEvent.swift        # 事件 + LLMClient 协议
│   │   │   ├── Messages.swift          # 消息模型
│   │   │   ├── Tool.swift              # 工具协议
│   │   │   ├── JSONValue.swift         # 动态 JSON
│   │   │   ├── SessionStore.swift      # 会话持久化
│   │   │   ├── Compactor.swift         # 对话压缩
│   │   │   ├── Skill.swift             # 技能系统
│   │   │   ├── MemoryStore.swift       # 长期记忆存储
│   │   │   ├── MemoryReviewer.swift    # 记忆复盘提炼
│   │   │   ├── MemoryConsolidator.swift# 记忆整合去重
│   │   │   ├── MemoryDatabase.swift    # SQLite FTS5 记忆库
│   │   │   ├── MemoryRetriever.swift   # 两阶段检索
│   │   │   └── Embedder.swift          # NLEmbedding 向量
│   │   ├── LLM/
│   │   │   ├── OpenAIClient.swift      # OpenAI 兼容流式客户端
│   │   │   ├── MCPClient.swift         # MCP 远程工具客户端
│   │   │   └── LlamaClient.swift       # llama.cpp 本地推理
│   │   └── Tools/
│   │       ├── BuiltinTools.swift      # 时间、计算器
│   │       ├── HTTPFetchTool.swift      # HTTP 抓取
│   │       ├── LoadSkillTool.swift      # 技能加载
│   │       └── SearchMemoryTool.swift   # 记忆搜索
│   └── PiAgentDemo/main.swift          # 命令行 demo
├── Tests/PiAgentKitTests/              # 单元测试
└── iOSApp/                             # SwiftUI iOS 界面
    ├── PiAgentApp.swift                # App 入口
    ├── AppState.swift                  # 登录态 + 配置持久化
    ├── LoginView.swift                 # 登录页
    ├── AgentView.swift                 # Agent 聊天主界面
    ├── MemoryView.swift                # 记忆查看/编辑
    ├── MCPConfigView.swift             # MCP 配置
    ├── WebSearchTool.swift             # 内嵌浏览器搜索
    ├── WebBrowserTool.swift            # 网页正文提取
    ├── ReminderTool.swift              # EventKit 提醒
    └── ...
```

## 端侧本地模型

基于 Apple [mlx-swift-lm](https://github.com/ml-explore/mlx-swift-lm)，让 agent 完全在 iPhone 本地离线运行。

**启用步骤：**

1. Xcode → File → Add Package Dependencies → `https://github.com/ml-explore/mlx-swift-lm`
2. 将 MLXLLM / MLXLMCommon / MLXHuggingFace 加到 App target
3. 登录页展开「模型配置」→ 打开「使用本地模型」→ 进入

首次会下载量化权重（约几百 MB），之后离线可用。

**限制：** 仅 Apple Silicon 真机可用；端侧小模型 function-calling 能力有限，复杂工具调用建议切回云模型。

## iOS 沙箱须知

iOS 沙箱禁止 shell、子进程、任意文件系统访问。Agent 工具应聚焦于：

- App 内数据、网络 API、设备能力
- 系统框架（HealthKit / EventKit / 定位等，需对应权限）

## 技术要求

- Swift 5.9+
- iOS 16+ / macOS 13+
- Xcode 15+

## License

MIT
