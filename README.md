<p align="center">
  <h1 align="center">PiAgent Swift</h1>
  <p align="center">
    在 iPhone 上运行的全能 AI Agent — 聊天、浏览网页、发现资讯、管理求职，一切端侧完成。
  </p>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Swift-5.9+-F05138?logo=swift&logoColor=white" alt="Swift 5.9+">
  <img src="https://img.shields.io/badge/iOS-16+-000000?logo=apple&logoColor=white" alt="iOS 16+">
  <img src="https://img.shields.io/badge/macOS-13+-000000?logo=apple&logoColor=white" alt="macOS 13+">
  <img src="https://img.shields.io/badge/License-MIT-blue" alt="MIT License">
</p>

---

## 特性

### Agent 内核

- 完整的 agent loop：模型推理 → 工具执行 → 结果回喂 → 循环至收敛
- 截断保护：输出被 token 上限截断时，自动失败回喂而非执行不完整的工具调用
- 可中断：运行中随时停止（Swift Task cancellation）
- 多会话管理：自由切换/删除历史会话，JSONL 持久化

### 模型接入

- **云端推理** — OpenAI 兼容流式客户端，接入 DeepSeek / Qwen / Kimi / Ollama 等任意兼容后端
- **端侧推理（llama.cpp）** — 基于 [llama.cpp](https://github.com/ggml-org/llama.cpp) xcframework，加载 GGUF 量化模型，Metal GPU 加速，完全离线运行
- **模型管理 UI** — 一键下载推荐模型（Qwen2.5 0.5B/1.5B、Gemma 2 2B），支持自定义链接下载，管理已安装模型
- **云端/端侧一键切换** — `LLMClient` 协议抽象，设置面板直接切换推理后端

### 浏览器 + AI 精灵球

- **全屏内嵌浏览器** — 共享 WKWebView 单例，持久化 Cookie 保持登录态
- **悬浮 AI 精灵球** — 在浏览器页面右下角悬浮，随时对当前网页提问，agent 直接操作页面 DOM
- **JS 注入与 DOM 等待** — 支持 async JS 执行、元素轮询等待、桌面/移动模式切换
- **Web 搜索** — agent 自主发起 Google/Bing 搜索并提取结果

### 发现模块（Discover）

五个频道的个性化资讯聚合：

| 频道 | 数据源 |
|---|---|
| 热点 | HackerNews |
| 中文 | 知乎热榜 / 微博热搜 / B站热门 等 |
| 项目 | GitHub 高星项目 |
| 论文 | arXiv 最新论文 |
| 招聘 | Remotive 远程岗位 |

- 基于用户画像的个性化推荐排序
- 新闻/论文详情页（WebView 阅读原文 + AI 中文摘要）
- Boss 直聘浏览器跳转与岗位抓取

### 用户画像自动生成（Onboarding）

- 登录 B站 / 知乎 → agent 自动抓取推荐流和浏览历史
- LLM 分析生成结构化用户画像，写入长期记忆
- 后续对话和发现推荐基于画像个性化

### Boss 直聘岗位抓取

- agent 通过浏览器自动抓取 Boss 直聘职位信息
- `SaveJobsTool` 将岗位 JSON 去重累加到本地存储（上限 44 条）
- 招聘详情页展示职位描述 + 一键申请

### 记忆系统

- **对话压缩（Compaction）** — 历史过长时摘要化旧消息，防 context 溢出
- **Hermes 式长期记忆** — 每轮后台复盘，提炼用户画像与事实，越用越懂你
- **记忆整合（Consolidation）** — 事实攒到阈值时归纳去重，防止无限膨胀
- **两阶段检索** — SQLite FTS5 全文粗筛 + NLEmbedding 本地向量精排
- **记忆查看/编辑界面** — 直接浏览、搜索和管理所有记忆条目

### 工具与扩展

- **内置工具**：当前时间、计算器、HTTP 抓取、记忆搜索、创建提醒（EventKit）、保存岗位
- **内嵌浏览器**：WKWebView 后台加载 + JS 注入提取正文（搜索 + 读网页 + DOM 操作）
- **MCP 客户端**：连接远程 MCP server（Streamable HTTP），动态接入外部工具
- **Skill 技能系统**：
  - Markdown 操作手册按需加载注入 system prompt
  - 支持从链接安装（单文件 .md / GitHub 仓库 / zip 包三种格式）
  - Skill 管理界面：安装、开关、删除
- **权限系统**：allow / ask / deny 三级控制，副作用操作执行前弹窗确认

### UI / 体验

- 科技蓝设计主题（电光蓝/青蓝/深蓝渐变 + 流光动画）
- Markdown 富文本气泡（自写渲染器，支持表格/代码块/链接，高度自适应）
- 工具执行结果折叠展示，长按复制
- 三点 typing 动画指示器
- 功能入口宫格（记忆 / 发现 / 浏览器 / MCP / Skill / 模型管理）

## 架构

```
┌──────────────────────────────────────────────────────────────┐
│  SwiftUI App (iOSApp/)                                       │
│                                                              │
│  LoginView → OnboardingProfile → AgentView                   │
│              ├── BrowserChatView (浏览器 + AI 精灵球)          │
│              ├── DiscoverView (发现模块)                       │
│              ├── MemoryView / MCPConfigView / SkillManagerView│
│              ├── ModelManagerView (模型管理)                   │
│              └── SessionMenuSheet (会话/设置)                  │
└─────────────────────┬────────────────────────────────────────┘
                      │ 依赖
┌─────────────────────▼────────────────────────────────────────┐
│  PiAgentKit (Sources/PiAgentKit/)                            │
│                                                              │
│  ┌─────────┐   ┌──────────────┐   ┌───────────────────────┐ │
│  │  Agent   │──▶│  LLMClient   │   │       Tools           │ │
│  │  Loop    │   │   protocol   │   │ Time/Calc/HTTP/       │ │
│  │         │   ├──────────────┤   │ Memory/Reminder/      │ │
│  │  while  │   │OpenAIClient  │   │ WebSearch/SaveJobs/   │ │
│  │  ToolCall│   │LlamaClient   │   │ MCP/Skill             │ │
│  │  → 回喂  │   │(llama.cpp)   │   └───────────────────────┘ │
│  └─────────┘   └──────────────┘                              │
│                                                              │
│  ┌───────────────────────────────────────────────────────┐   │
│  │  Memory: Compactor + MemoryStore + Retriever           │   │
│  │  Session: SessionStore (JSONL 持久化)                   │   │
│  │  Skill: SkillStore (链接安装) → load_skill 按需注入      │   │
│  │  Browser: SharedBrowser (单例 WKWebView + Cookie 持久)  │   │
│  └───────────────────────────────────────────────────────┘   │
└──────────────────────────────────────────────────────────────┘
```

### 核心抽象

| 协议 / 类型 | 职责 |
|---|---|
| `Agent` (actor) | Agent loop — 调模型、执行工具、回喂结果、循环至收敛 |
| `LLMClient` (protocol) | 模型抽象 — 云端 OpenAI / 端侧 llama.cpp 统一接口 |
| `Tool` (protocol) | 工具 = 名字 + 描述 + JSON Schema + execute |
| `AgentEvent` (enum) | 事件流 — UI 订阅做流式渲染 |
| `SharedBrowser` | 进程级单例 WKWebView — UI 展示与 agent 工具共享 |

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
4. （可选）完成用户画像引导 — 登录 B站/知乎让 agent 了解你
5. 试试输入：`现在几点？再帮我算 (12+8)*3`

> 真机需要在 Signing & Capabilities 中选择自己的 Team。杀掉重开后登录态和历史自动恢复。

### 端侧离线推理

1. 设置面板 → 切换到「端侧推理」
2. 模型管理 → 下载推荐模型（Qwen2.5 0.5B 约 400MB，几乎任意 iPhone 可跑）
3. 选择已下载模型为默认 → 开始对话

基于 llama.cpp，Metal GPU 加速，完全离线。端侧小模型不支持 function-calling，仅纯对话。

### 连接 MCP Server

设置面板 →「MCP」→ 填入远程 MCP server 的 URL → 保存。agent 后台加载工具并在对话中可用。配置持久化，重启自动重连。

> iOS 沙箱限制，MCP 仅支持远程 URL 型（Streamable HTTP），不支持 stdio 型。

### 安装 Skill

设置面板 →「Skill」→ 粘贴链接安装。支持三种格式：

- 单文件 `.md` 链接
- GitHub 仓库链接（自动查找 SKILL.md）
- `.zip` 压缩包链接

安装后 agent 可通过 `load_skill` 按需加载使用。

## 目录结构

```
PiAgentSwift/
├── Package.swift                        # SPM 配置（依赖 llama.cpp xcframework）
├── Sources/
│   ├── PiAgentKit/                      # 核心库
│   │   ├── Core/
│   │   │   ├── Agent.swift              # Agent loop
│   │   │   ├── AgentEvent.swift         # 事件 + LLMClient 协议
│   │   │   ├── Messages.swift           # 消息模型
│   │   │   ├── Tool.swift               # 工具协议
│   │   │   ├── JSONValue.swift          # 动态 JSON
│   │   │   ├── SessionStore.swift       # 会话持久化（JSONL）
│   │   │   ├── Compactor.swift          # 对话压缩
│   │   │   ├── Skill.swift              # 技能系统
│   │   │   ├── MemoryStore.swift        # 长期记忆存储
│   │   │   ├── MemoryReviewer.swift     # 记忆复盘提炼
│   │   │   ├── MemoryConsolidator.swift # 记忆整合去重
│   │   │   ├── MemoryDatabase.swift     # SQLite FTS5 记忆库
│   │   │   ├── MemoryRetriever.swift    # 两阶段检索
│   │   │   └── Embedder.swift           # NLEmbedding 向量
│   │   ├── LLM/
│   │   │   ├── OpenAIClient.swift       # OpenAI 兼容流式客户端
│   │   │   ├── LlamaClient.swift        # llama.cpp 端侧推理（GGUF + Metal）
│   │   │   └── MCPClient.swift          # MCP 远程工具客户端
│   │   └── Tools/
│   │       ├── BuiltinTools.swift       # 时间、计算器
│   │       ├── HTTPFetchTool.swift       # HTTP 抓取
│   │       ├── LoadSkillTool.swift       # 技能加载
│   │       └── SearchMemoryTool.swift    # 记忆搜索
│   └── PiAgentDemo/main.swift           # 命令行 demo
├── Tests/PiAgentKitTests/               # 单元测试
└── iOSApp/                              # SwiftUI iOS 界面
    ├── PiAgentApp.swift                 # App 入口
    ├── AppState.swift                   # 登录态 + 配置持久化
    ├── LoginView.swift                  # 登录页
    ├── OnboardingProfile.swift          # 用户画像自动生成引导
    ├── AgentView.swift                  # Agent 聊天主界面
    ├── BubbleRow.swift                  # 聊天气泡（Markdown + 折叠工具结果）
    ├── MarkdownView.swift               # 零依赖 Markdown 渲染器
    ├── BrowserChatView.swift            # 全屏浏览器 + AI 精灵球
    ├── SharedBrowser.swift              # 共享 WKWebView 单例（Cookie 持久化）
    ├── DiscoverView.swift               # 发现模块主页
    ├── DiscoverService.swift            # 发现数据源（HN/arXiv/GitHub/中文热榜/招聘）
    ├── DiscoverDetailViews.swift        # 发现详情页（新闻/论文/岗位）
    ├── BossJobStore.swift               # Boss直聘岗位存储
    ├── SaveJobsTool.swift               # 岗位抓取 agent 工具
    ├── SessionMenuSheet.swift           # 会话管理 + 设置面板
    ├── ModelManagerView.swift           # 本地模型管理界面
    ├── ModelStore.swift                 # GGUF 模型下载/扫描/删除
    ├── MemoryView.swift                 # 记忆查看/编辑
    ├── MCPConfigView.swift              # MCP 配置
    ├── SkillManagerView.swift           # Skill 安装/管理界面
    ├── SkillStore.swift                 # Skill 下载后端（MD/GitHub/zip）
    ├── WebSearchTool.swift              # 内嵌浏览器搜索工具
    ├── WebBrowserTool.swift             # 网页正文提取工具
    ├── ReminderTool.swift               # EventKit 提醒工具
    └── Theme.swift                      # 科技蓝设计主题 + 流光动画
```

## iOS 沙箱须知

iOS 沙箱禁止 shell、子进程、任意文件系统访问。Agent 工具聚焦于：

- App 内数据、网络 API、设备能力
- 系统框架（EventKit / 定位等，需对应权限）
- 内嵌 WKWebView 浏览器操作

## 技术要求

- Swift 5.9+
- iOS 16+ / macOS 13+
- Xcode 15+

## License

MIT
