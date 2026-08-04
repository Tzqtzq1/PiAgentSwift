import Foundation

/// 记忆搜索工具。参考 Osaurus 的 search_memory：让 agent 主动检索自己的长期记忆。
///
/// Osaurus 用 SQLite FTS5 全文索引 + LIKE 回退。对我们 iOS 上的记忆规模
/// （几十~几百条 facts + 一段画像），直接用轻量关键词匹配就够——不必上 FTS5，
/// 那是 Osaurus 为大规模 + 加密做的重工程。这里保留「搜索作为工具让模型自己调」
/// 这个关键设计。
public struct SearchMemoryTool: Tool {
    private let store: MemoryStore
    /// 可选的两阶段检索器（SQLite FTS5 + 向量精排）。为 nil 时用轻量关键词匹配。
    private let retriever: MemoryRetriever?

    public init(store: MemoryStore, retriever: MemoryRetriever? = nil) {
        self.store = store
        self.retriever = retriever
    }

    public let name = "search_memory"
    public let description = "搜索你对当前用户的长期记忆（画像 + 记住的事实）。当需要回忆用户之前提过的信息时使用。"
    public var parametersSchema: JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object([
                "query": .object([
                    "type": .string("string"),
                    "description": .string("要检索的关键词或自然语言查询"),
                ]),
            ]),
            "required": .array([.string("query")]),
        ])
    }

    public func execute(arguments: [String: JSONValue]) async throws -> ToolResult {
        guard let query = arguments["query"]?.stringValue else {
            throw ToolError.missingArgument("query")
        }
        // 优先用两阶段检索器（FTS5 + 向量精排）；没配则回退到轻量关键词匹配。
        let hits: [String]
        if let retriever {
            hits = retriever.search(query, topK: 5)
        } else {
            hits = Self.search(query: query, profile: store.loadUserProfile(), facts: store.loadFacts())
        }
        if hits.isEmpty {
            return ToolResult(text: "没有找到与「\(query)」相关的记忆。")
        }
        return ToolResult(text: "关于「\(query)」的相关记忆：\n" + hits.joined(separator: "\n"))
    }

    /// 轻量搜索：按查询中的词做大小写不敏感匹配，命中越多分越高，按分排序。
    /// 可独立测试。
    static func search(query: String, profile: String, facts: [String]) -> [String] {
        let terms = query.lowercased()
            .split(whereSeparator: { $0.isWhitespace || $0.isPunctuation })
            .map(String.init)
            .filter { !$0.isEmpty }
        guard !terms.isEmpty else { return [] }

        // 待搜条目：画像按行拆，加上每条 fact
        var candidates: [String] = facts
        for line in profile.split(separator: "\n") {
            let s = line.trimmingCharacters(in: .whitespaces)
            if !s.isEmpty { candidates.append(s) }
        }

        // 打分：命中的不同关键词数
        var scored: [(String, Int)] = []
        for item in candidates {
            let lower = item.lowercased()
            let score = terms.reduce(0) { $0 + (lower.contains($1) ? 1 : 0) }
            if score > 0 { scored.append((item, score)) }
        }
        return scored.sorted { $0.1 > $1.1 }.map { $0.0 }
    }
}
