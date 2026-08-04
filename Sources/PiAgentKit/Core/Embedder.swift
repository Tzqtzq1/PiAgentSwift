import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

/// 文本向量化协议。跟 LLMClient 一样做成抽象：默认用苹果本地 NLEmbedding，
/// 以后想换云 embedding / MLX embedding，只换实现，检索管道不动。
public protocol Embedder: Sendable {
    /// 把文本编码成向量。无法编码（框架不可用/空串）返回 nil。
    func embed(_ text: String) -> [Double]?
}

/// 向量工具：余弦相似度。纯函数，可独立测试。
public enum VectorMath {
    /// 余弦相似度 ∈ [-1, 1]，越大越相似。任一为空或零向量返回 0。
    public static func cosine(_ a: [Double], _ b: [Double]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot = 0.0, na = 0.0, nb = 0.0
        for i in 0..<a.count {
            dot += a[i] * b[i]
            na += a[i] * a[i]
            nb += b[i] * b[i]
        }
        guard na > 0, nb > 0 else { return 0 }
        return dot / (na.squareRoot() * nb.squareRoot())
    }
}

/// 本地 embedding：苹果 NaturalLanguage 框架。完全离线、零依赖。
///
/// 注意其能力边界（诚实说明）：`NLEmbedding.wordEmbedding` 是**词向量**，
/// 我们把一句话的词向量求平均得到句向量——这是常见但粗糙的做法，
/// 对短事实够用，语义精度不如专门的句向量模型。想要更好可换云/MLX embedding。
public struct LocalEmbedder: Embedder {
    private let language: NLLanguageWrapper

    public init(language: String = "zh") {
        self.language = NLLanguageWrapper(code: language)
    }

    public func embed(_ text: String) -> [Double]? {
        #if canImport(NaturalLanguage)
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        guard let emb = NLEmbedding.wordEmbedding(for: language.nlLanguage) else { return nil }

        // 分词 → 取每个词的向量 → 求平均得句向量
        var sum: [Double] = []
        var count = 0
        let words = clean.lowercased().split(whereSeparator: { $0.isWhitespace || $0.isPunctuation })
        for w in words {
            guard let vec = emb.vector(for: String(w)) else { continue }
            if sum.isEmpty { sum = vec }
            else { for i in 0..<sum.count { sum[i] += vec[i] } }
            count += 1
        }
        guard count > 0 else { return nil }
        return sum.map { $0 / Double(count) }
        #else
        return nil
        #endif
    }
}

/// 包一层，隔离 NaturalLanguage 类型，让本文件在无该框架的平台也能编译。
public struct NLLanguageWrapper: Sendable {
    let code: String
    public init(code: String) { self.code = code }
    #if canImport(NaturalLanguage)
    var nlLanguage: NLLanguage { NLLanguage(rawValue: code) }
    #endif
}
