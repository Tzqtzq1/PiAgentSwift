import Foundation
#if canImport(SQLite3)
import SQLite3
#endif

/// 一条记忆记录。
public struct MemoryRecord: Sendable, Equatable {
    public let id: Int64
    public let text: String
    public let embedding: [Double]?

    public init(id: Int64, text: String, embedding: [Double]? = nil) {
        self.id = id
        self.text = text
        self.embedding = embedding
    }
}

/// SQLite + FTS5 记忆存储。参考 Osaurus 的 MemoryDatabase（精简版）。
///
/// - 主表 `memories` 存文本 + embedding（float blob）。
/// - FTS5 虚拟表 `memories_fts` 做全文粗筛（MATCH 关键词召回）。
/// - 检索：FTS5 粗筛出候选 → 上层用向量精排（见 MemoryRetriever）。
///
/// 用系统自带 SQLite3（iOS/macOS 均有）。命令行/无 SQLite3 平台用 #if 保护，
/// 相关方法降级为“不可用”，保证核心库仍能编译测试。
public final class MemoryDatabase: @unchecked Sendable {
    #if canImport(SQLite3)
    private var db: OpaquePointer?
    private let lock = NSLock()

    /// - path: 数据库文件路径；传 ":memory:" 用内存库（测试用）。
    public init(path: String) throws {
        guard sqlite3_open(path, &db) == SQLITE_OK else {
            throw DBError.open(String(cString: sqlite3_errmsg(db)))
        }
        try exec("""
            CREATE TABLE IF NOT EXISTS memories(
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                text TEXT NOT NULL,
                embedding BLOB
            );
        """)
        // FTS5 全文索引（contentless 用外部内容表同步）。用 trigram 以支持中文子串。
        try exec("""
            CREATE VIRTUAL TABLE IF NOT EXISTS memories_fts
            USING fts5(text, content='memories', content_rowid='id', tokenize='trigram');
        """)
        // 同步触发器：主表增删改 → FTS 同步
        try exec("""
            CREATE TRIGGER IF NOT EXISTS mem_ai AFTER INSERT ON memories BEGIN
                INSERT INTO memories_fts(rowid, text) VALUES (new.id, new.text);
            END;
            CREATE TRIGGER IF NOT EXISTS mem_ad AFTER DELETE ON memories BEGIN
                INSERT INTO memories_fts(memories_fts, rowid, text) VALUES('delete', old.id, old.text);
            END;
        """)
    }

    deinit { if db != nil { sqlite3_close(db) } }

    /// 插入一条记忆，返回其 id。
    @discardableResult
    public func insert(text: String, embedding: [Double]?) throws -> Int64 {
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "INSERT INTO memories(text, embedding) VALUES(?, ?);", -1, &stmt, nil) == SQLITE_OK else {
            throw DBError.prepare(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, (text as NSString).utf8String, -1, nil)
        if let embedding {
            let blob = Self.encode(embedding)
            _ = blob.withUnsafeBytes { sqlite3_bind_blob(stmt, 2, $0.baseAddress, Int32(blob.count), nil) }
        } else {
            sqlite3_bind_null(stmt, 2)
        }
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DBError.step(String(cString: sqlite3_errmsg(db)))
        }
        return sqlite3_last_insert_rowid(db)
    }

    /// FTS5 全文粗筛：按查询召回候选记录（limit 条）。
    /// FTS 查不到时回退到全表返回（让向量精排兜底）。
    public func ftsCandidates(query: String, limit: Int) -> [MemoryRecord] {
        lock.lock(); defer { lock.unlock() }
        // trigram 需要 >=3 字符；用引号包裹避免特殊字符破坏 FTS 语法
        let escaped = query.replacingOccurrences(of: "\"", with: "")
        let ftsQuery = "\"\(escaped)\""
        var rows = queryRows(sql: """
            SELECT m.id, m.text, m.embedding FROM memories_fts f
            JOIN memories m ON m.id = f.rowid
            WHERE memories_fts MATCH ? ORDER BY rank LIMIT ?;
        """, bindText: ftsQuery, bindInt: Int32(limit))
        if rows.isEmpty {
            // 回退：返回最近的 limit 条，交给向量精排
            rows = queryRows(sql: "SELECT id, text, embedding FROM memories ORDER BY id DESC LIMIT ?;",
                             bindText: nil, bindInt: Int32(limit))
        }
        return rows
    }

    /// 全部记录（用于全向量扫描或调试）。
    public func allRecords(limit: Int = 500) -> [MemoryRecord] {
        lock.lock(); defer { lock.unlock() }
        return queryRows(sql: "SELECT id, text, embedding FROM memories ORDER BY id DESC LIMIT ?;",
                         bindText: nil, bindInt: Int32(limit))
    }

    public func deleteAll() throws {
        try exec("DELETE FROM memories;")
    }

    // MARK: 私有

    private func queryRows(sql: String, bindText: String?, bindInt: Int32) -> [MemoryRecord] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var idx: Int32 = 1
        if let bindText { sqlite3_bind_text(stmt, idx, (bindText as NSString).utf8String, -1, nil); idx += 1 }
        sqlite3_bind_int(stmt, idx, bindInt)

        var out: [MemoryRecord] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = sqlite3_column_int64(stmt, 0)
            let text = String(cString: sqlite3_column_text(stmt, 1))
            var emb: [Double]? = nil
            if sqlite3_column_type(stmt, 2) == SQLITE_BLOB,
               let ptr = sqlite3_column_blob(stmt, 2) {
                let n = Int(sqlite3_column_bytes(stmt, 2))
                emb = Self.decode(Data(bytes: ptr, count: n))
            }
            out.append(MemoryRecord(id: id, text: text, embedding: emb))
        }
        return out
    }

    private func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(err)
            throw DBError.exec(msg)
        }
    }

    // embedding ↔ blob（Double 数组按小端字节序列化）
    private static func encode(_ v: [Double]) -> Data {
        var data = Data(capacity: v.count * 8)
        for d in v { var bits = d.bitPattern.littleEndian; data.append(Data(bytes: &bits, count: 8)) }
        return data
    }
    private static func decode(_ data: Data) -> [Double] {
        let n = data.count / 8
        var out = [Double](); out.reserveCapacity(n)
        for i in 0..<n {
            let bits = data.subdata(in: i*8..<i*8+8).withUnsafeBytes { $0.load(as: UInt64.self) }
            out.append(Double(bitPattern: UInt64(littleEndian: bits)))
        }
        return out
    }

    public enum DBError: Error, LocalizedError {
        case open(String), exec(String), prepare(String), step(String)
        public var errorDescription: String? {
            switch self {
            case .open(let m): return "打开数据库失败：\(m)"
            case .exec(let m): return "执行 SQL 失败：\(m)"
            case .prepare(let m): return "准备语句失败：\(m)"
            case .step(let m): return "执行语句失败：\(m)"
            }
        }
    }

    #else
    // 无 SQLite3 的平台：降级占位，保证核心库编译。
    public init(path: String) throws {
        throw NSError(domain: "MemoryDatabase", code: -1,
            userInfo: [NSLocalizedDescriptionKey: "此平台无 SQLite3"])
    }
    public func insert(text: String, embedding: [Double]?) throws -> Int64 { 0 }
    public func ftsCandidates(query: String, limit: Int) -> [MemoryRecord] { [] }
    public func allRecords(limit: Int = 500) -> [MemoryRecord] { [] }
    public func deleteAll() throws {}
    #endif
}
