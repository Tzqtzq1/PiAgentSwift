import Foundation

/// 两阶段记忆检索：FTS5 全文粗筛 → 向量精排（余弦相似度重排）。
///
/// 这是生产级 RAG 的标准套路（Osaurus 等同款思路）：
///   1. 粗筛：FTS5 关键词 MATCH 快速把几百条缩到 top-N 候选（毫秒级）。
///   2. 精排：只对这 N 条候选算向量相似度，按语义相关度重排。
/// 好处：向量算相似度准但慢，只对少量候选算就兼顾了快与准。
///
/// embedder 为 nil（或本地词向量给不出向量）时，自动退化为纯 FTS5 结果——降级而非报错。
public struct MemoryRetriever: Sendable {
    private let db: MemoryDatabase
    private let embedder: (any Embedder)?
    /// 粗筛候选数（FTS5 召回上限）。
    public let candidateLimit: Int

    public init(db: MemoryDatabase, embedder: (any Embedder)? = nil, candidateLimit: Int = 50) {
        self.db = db
        self.embedder = embedder
        self.candidateLimit = candidateLimit
    }

    /// 存一条记忆：文本落库 + 顺便算好 embedding 存进去（查询时不用重算）。
    @discardableResult
    public func remember(_ text: String) throws -> Int64 {
        let emb = embedder?.embed(text)
        return try db.insert(text: text, embedding: emb)
    }

    /// 检索：返回按相关度排序的记忆文本，最多 topK 条。
    public func search(_ query: String, topK: Int = 5) -> [String] {
        let candidates = db.ftsCandidates(query: query, limit: candidateLimit)
        guard !candidates.isEmpty else { return [] }

        // 无 embedder：直接返回 FTS5 顺序
        guard let embedder, let qvec = embedder.embed(query) else {
            return Array(candidates.prefix(topK).map { $0.text })
        }

        // 向量精排：对有 embedding 的候选算余弦相似度，重排
        let ranked = rank(candidates: candidates, queryVector: qvec, topK: topK)
        return ranked
    }

    /// 纯排序逻辑，抽出来可独立测试（不依赖 DB）。
    static func rankRecords(_ candidates: [MemoryRecord], queryVector: [Double], topK: Int) -> [MemoryRecord] {
        let scored: [(MemoryRecord, Double)] = candidates.map { rec in
            if let e = rec.embedding {
                return (rec, VectorMath.cosine(queryVector, e))
            }
            return (rec, -1)   // 无向量的排最后（仍保留，靠 FTS 命中）
        }
        return scored.sorted { $0.1 > $1.1 }.prefix(topK).map { $0.0 }
    }

    private func rank(candidates: [MemoryRecord], queryVector: [Double], topK: Int) -> [String] {
        Self.rankRecords(candidates, queryVector: queryVector, topK: topK).map { $0.text }
    }
}
