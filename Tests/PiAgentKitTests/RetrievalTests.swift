import XCTest
@testable import PiAgentKit

final class RetrievalTests: XCTestCase {

    // MARK: 向量数学

    func testCosine() {
        XCTAssertEqual(VectorMath.cosine([1, 0], [1, 0]), 1.0, accuracy: 1e-9)   // 同向
        XCTAssertEqual(VectorMath.cosine([1, 0], [0, 1]), 0.0, accuracy: 1e-9)   // 正交
        XCTAssertEqual(VectorMath.cosine([1, 0], [-1, 0]), -1.0, accuracy: 1e-9) // 反向
        XCTAssertEqual(VectorMath.cosine([], []), 0.0)                          // 空
        XCTAssertEqual(VectorMath.cosine([0, 0], [1, 1]), 0.0)                  // 零向量
    }

    // MARK: 向量精排逻辑（不依赖 DB）

    func testRankRecordsBySimilarity() {
        let q: [Double] = [1, 0, 0]
        let records = [
            MemoryRecord(id: 1, text: "无关", embedding: [0, 1, 0]),      // 正交，相似度0
            MemoryRecord(id: 2, text: "最相关", embedding: [0.9, 0.1, 0]), // 接近同向
            MemoryRecord(id: 3, text: "反向", embedding: [-1, 0, 0]),     // 相似度-1
        ]
        let ranked = MemoryRetriever.rankRecords(records, queryVector: q, topK: 3)
        XCTAssertEqual(ranked.first?.text, "最相关")
        XCTAssertEqual(ranked.last?.text, "反向")
    }

    func testRankRecordsNoEmbeddingSinksToBottom() {
        let q: [Double] = [1, 0]
        let records = [
            MemoryRecord(id: 1, text: "有向量", embedding: [1, 0]),
            MemoryRecord(id: 2, text: "无向量", embedding: nil),
        ]
        let ranked = MemoryRetriever.rankRecords(records, queryVector: q, topK: 2)
        XCTAssertEqual(ranked.first?.text, "有向量")
        XCTAssertEqual(ranked.last?.text, "无向量")
    }

    // MARK: SQLite + FTS5 真实存取

    func testSQLiteStoreAndFTS() throws {
        let db = try MemoryDatabase(path: ":memory:")
        try db.insert(text: "用户在做端侧推理", embedding: nil)
        try db.insert(text: "用户喜欢吃火锅", embedding: nil)
        try db.insert(text: "用户在用 Swift 写 agent", embedding: nil)

        // FTS5 粗筛：搜"推理"应召回第一条
        let hits = db.ftsCandidates(query: "推理", limit: 10)
        XCTAssertTrue(hits.contains { $0.text.contains("端侧推理") },
                      "FTS5 应召回含'推理'的记录，实际：\(hits.map { $0.text })")

        // 全部记录
        XCTAssertEqual(db.allRecords().count, 3)

        try db.deleteAll()
        XCTAssertEqual(db.allRecords().count, 0)
    }

    // MARK: 两阶段检索端到端（本地 embedder + SQLite）

    func testRetrieverEndToEnd() throws {
        let db = try MemoryDatabase(path: ":memory:")
        let retriever = MemoryRetriever(db: db, embedder: LocalEmbedder(language: "en"))
        try retriever.remember("the user loves programming in Swift")
        try retriever.remember("the user has a cat named Mimi")
        try retriever.remember("the user works on machine learning")

        // 搜一个词，至少能返回结果（不崩、不空——具体排序依赖词向量质量）
        let results = retriever.search("Swift", topK: 3)
        XCTAssertFalse(results.isEmpty, "应返回检索结果")
    }

    /// 无 embedder 时应降级为纯 FTS5，仍可用。
    func testRetrieverWithoutEmbedderFallsBackToFTS() throws {
        let db = try MemoryDatabase(path: ":memory:")
        let retriever = MemoryRetriever(db: db, embedder: nil)
        try retriever.remember("用户在做端侧推理")
        try retriever.remember("用户喜欢火锅")
        let results = retriever.search("推理", topK: 3)
        XCTAssertTrue(results.contains { $0.contains("推理") })
    }
}
