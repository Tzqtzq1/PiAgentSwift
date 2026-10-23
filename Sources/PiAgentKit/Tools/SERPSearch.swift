import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// 一条搜索结果。
public struct SERPItem: Equatable, Sendable {
    public let title: String
    public let url: String
    public let snippet: String

    public init(title: String, url: String, snippet: String) {
        self.title = title
        self.url = url
        self.snippet = snippet
    }
}

/// 单个关键词的搜索结果（HTTP 路径，可并行）。
public struct SERPQueryResult: Equatable, Sendable {
    public let query: String
    public let engine: String
    public let items: [SERPItem]
    public let note: String?

    public init(query: String, engine: String, items: [SERPItem], note: String? = nil) {
        self.query = query
        self.engine = engine
        self.items = items
        self.note = note
    }
}

/// HTTP 抓取搜索引擎结果页（SERP），不依赖 WebView，因此可以用 TaskGroup 并行多个 query。
///
/// 引擎回退与 WebSearchTool 一致：DuckDuckGo HTML → 必应中国版 → 百度。
/// 解析失败/被墙时返回空 items，由调用方再走 WebView 兜底。
public enum SERPSearch {
    public static let maxQueries = 5

    /// 从工具参数收集关键词：优先 `queries`，兼容单个 `query`，去重后最多 `maxQueries` 条。
    public static func collectQueries(from arguments: [String: JSONValue]) -> [String] {
        var list: [String] = []
        func append(_ raw: String) {
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return }
            if list.contains(where: { $0.caseInsensitiveCompare(t) == .orderedSame }) { return }
            list.append(t)
        }
        if let arr = arguments["queries"]?.arrayValue {
            for v in arr {
                if let s = v.stringValue { append(s) }
            }
        }
        if let q = arguments["query"]?.stringValue { append(q) }
        return Array(list.prefix(maxQueries))
    }

    /// 并行搜索多个关键词。单个 query 内部仍按引擎顺序回退。
    public static func searchHTTP(queries: [String], maxResults: Int = 8) async -> [SERPQueryResult] {
        let capped = Array(queries.prefix(maxQueries))
        guard !capped.isEmpty else { return [] }

        var slots = [SERPQueryResult?](repeating: nil, count: capped.count)
        await withTaskGroup(of: (Int, SERPQueryResult).self) { group in
            for (index, query) in capped.enumerated() {
                group.addTask {
                    (index, await searchOneHTTP(query: query, maxResults: maxResults))
                }
            }
            for await (index, result) in group {
                slots[index] = result
            }
        }
        return slots.enumerated().map { i, result in
            result ?? SERPQueryResult(query: capped[i], engine: "", items: [], note: "搜索未完成")
        }
    }

    public static func format(_ results: [SERPQueryResult]) -> String {
        results.map { r in
            if r.items.isEmpty {
                let reason = r.note ?? "外网引擎可能不可访问，已尝试国内源仍无结果"
                return "「\(r.query)」没有搜到结果（\(reason)）。"
            }
            let text = r.items.enumerated().map { i, it in
                "\(i + 1). \(it.title)\n   \(it.url)\n   \(it.snippet)"
            }.joined(separator: "\n\n")
            return "「\(r.query)」的搜索结果（来源：\(r.engine)）：\n\n\(text)"
        }.joined(separator: "\n\n——\n\n")
    }

    // MARK: - 单 query HTTP

    public static func searchOneHTTP(query: String, maxResults: Int) async -> SERPQueryResult {
        var lastNote: String?
        for engine in engines(query: query) {
            do {
                let html = try await fetchHTML(url: engine.url, timeout: engine.timeout)
                let items = engine.parse(html, maxResults)
                if !items.isEmpty {
                    return SERPQueryResult(query: query, engine: engine.name, items: items)
                }
                lastNote = "\(engine.name) 无结果"
            } catch {
                lastNote = "\(engine.name)：\(error.localizedDescription)"
            }
        }
        return SERPQueryResult(query: query, engine: "", items: [], note: lastNote)
    }

    // MARK: - HTML 解析（供测试）

    static func parseDDG(_ html: String, limit: Int) -> [SERPItem] {
        let anchors = HTML.anchors(in: html)
        var titles: [(url: String, title: String)] = []
        for a in anchors where HTML.hasClass(a.attrs, "result__a") {
            var href = HTML.decodeEntities(HTML.attr(a.attrs, "href") ?? "")
            if let uddg = HTML.queryParam(href, "uddg") {
                href = uddg
            }
            if href.hasPrefix("//") { href = "https:" + href }
            let title = HTML.visibleText(a.inner)
            guard !title.isEmpty, href.lowercased().hasPrefix("http") else { continue }
            titles.append((href, title))
            if titles.count >= limit { break }
        }
        let snippets = HTML.elements(in: html, className: "result__snippet").map { HTML.visibleText($0) }
        return titles.enumerated().map { i, t in
            SERPItem(title: t.title, url: t.url, snippet: i < snippets.count ? snippets[i] : "")
        }
    }

    static func parseBing(_ html: String, limit: Int) -> [SERPItem] {
        let blocks = HTML.blocks(in: html, tag: "li", className: "b_algo")
        var items: [SERPItem] = []
        for block in blocks {
            let heading = HTML.tagBlocks(in: block, tag: "h2").first ?? block
            guard let a = HTML.anchors(in: heading).first else { continue }
            var href = HTML.decodeEntities(HTML.attr(a.attrs, "href") ?? "")
            if href.hasPrefix("//") { href = "https:" + href }
            let title = HTML.visibleText(a.inner)
            guard title.count >= 2, href.lowercased().hasPrefix("http") else { continue }
            if href.contains("bing.com/search") { continue }
            let snippet = HTML.firstClassText(block, names: ["b_caption", "b_algoSlug"])
                ?? HTML.visibleText(HTML.firstTag(block, "p") ?? "")
            items.append(SERPItem(title: title, url: href, snippet: snippet))
            if items.count >= limit { break }
        }
        return items
    }

    static func parseBaidu(_ html: String, limit: Int) -> [SERPItem] {
        // 百度块嵌套深，按 h3>a 顺序抽标题，摘要就近取 c-abstract。
        let headingAnchors = HTML.tagBlocks(in: html, tag: "h3").compactMap { h3 -> (attrs: String, inner: String)? in
            HTML.anchors(in: h3).first
        }
        var items: [SERPItem] = []
        for a in headingAnchors {
            var href = HTML.decodeEntities(HTML.attr(a.attrs, "href") ?? "")
            if href.hasPrefix("//") { href = "https:" + href }
            let title = HTML.visibleText(a.inner)
            guard title.count >= 2, !href.isEmpty else { continue }
            if href.hasPrefix("/") { href = "https://www.baidu.com" + href }
            guard href.lowercased().hasPrefix("http") else { continue }
            items.append(SERPItem(title: title, url: href, snippet: ""))
            if items.count >= limit { break }
        }
        let abstracts = HTML.elements(in: html, className: "c-abstract").map { HTML.visibleText($0) }
        if !abstracts.isEmpty {
            items = items.enumerated().map { i, it in
                SERPItem(title: it.title, url: it.url, snippet: i < abstracts.count ? abstracts[i] : it.snippet)
            }
        }
        return items
    }

    // MARK: - 引擎

    private struct Engine {
        let name: String
        let url: URL
        let timeout: TimeInterval
        let parse: (String, Int) -> [SERPItem]
    }

    private static func engines(query: String) -> [Engine] {
        var list: [Engine] = []
        var ddg = URLComponents(string: "https://html.duckduckgo.com/html/")!
        ddg.queryItems = [URLQueryItem(name: "q", value: query)]
        if let u = ddg.url {
            list.append(Engine(name: "DuckDuckGo", url: u, timeout: 8, parse: parseDDG))
        }
        var bing = URLComponents(string: "https://cn.bing.com/search")!
        bing.queryItems = [URLQueryItem(name: "q", value: query)]
        if let u = bing.url {
            list.append(Engine(name: "Bing", url: u, timeout: 12, parse: parseBing))
        }
        var baidu = URLComponents(string: "https://www.baidu.com/s")!
        baidu.queryItems = [URLQueryItem(name: "wd", value: query)]
        if let u = baidu.url {
            list.append(Engine(name: "百度", url: u, timeout: 12, parse: parseBaidu))
        }
        return list
    }

    private static let desktopUA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    private static func fetchHTML(url: URL, timeout: TimeInterval) async throws -> String {
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        req.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
        req.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        req.setValue("zh-CN,zh;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200..<400).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        if let s = String(data: data, encoding: .utf8), !s.isEmpty { return s }
        return String(data: data, encoding: .ascii) ?? ""
    }
}

// MARK: - 极简 HTML 抽取

enum HTML {
    static func anchors(in html: String) -> [(attrs: String, inner: String)] {
        matches(html, pattern: #"<a\b([^>]*)>([\s\S]*?)</a>"#).compactMap { m in
            guard m.count >= 3 else { return nil }
            return (m[1], m[2])
        }
    }

    static func elements(in html: String, className: String) -> [String] {
        let escaped = NSRegularExpression.escapedPattern(for: className)
        let pattern = #"<([a-zA-Z0-9]+)[^>]*class="[^"]*\#(escaped)[^"]*"[^>]*>([\s\S]*?)</\1>"#
        return matches(html, pattern: pattern).compactMap { $0.count >= 3 ? $0[2] : nil }
    }

    static func blocks(in html: String, tag: String, className: String) -> [String] {
        let escaped = NSRegularExpression.escapedPattern(for: className)
        let pattern = "<\(tag)\\b[^>]*class=\"[^\"]*\(escaped)[^\"]*\"[^>]*>([\\s\\S]*?)</\(tag)>"
        return matches(html, pattern: pattern).compactMap { $0.count >= 2 ? $0[1] : nil }
    }

    static func tagBlocks(in html: String, tag: String) -> [String] {
        let pattern = "<\(tag)\\b[^>]*>([\\s\\S]*?)</\(tag)>"
        return matches(html, pattern: pattern).compactMap { $0.count >= 2 ? $0[1] : nil }
    }

    static func firstTag(_ html: String, _ tag: String) -> String? {
        tagBlocks(in: html, tag: tag).first
    }

    static func firstClassText(_ html: String, names: [String]) -> String? {
        for name in names {
            if let inner = elements(in: html, className: name).first {
                let t = visibleText(inner)
                if !t.isEmpty { return t }
            }
        }
        return nil
    }

    static func attr(_ attrs: String, _ name: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: name)
        let pattern = #"\#(escaped)\s*=\s*["']([^"']*)["']"#
        return matches(attrs, pattern: pattern).first.flatMap { $0.count >= 2 ? $0[1] : nil }
    }

    static func hasClass(_ attrs: String, _ name: String) -> Bool {
        guard let cls = attr(attrs, "class") else { return false }
        return cls.split(whereSeparator: { $0.isWhitespace }).contains { $0 == name }
    }

    static func visibleText(_ html: String) -> String {
        var s = html
        s = s.replacingOccurrences(of: "<script[^>]*>[\\s\\S]*?</script>", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "<style[^>]*>[\\s\\S]*?</style>", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        s = decodeEntities(s)
        s = s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func decodeEntities(_ raw: String) -> String {
        var s = raw
        s = s.replacingOccurrences(of: "&amp;", with: "&")
        s = s.replacingOccurrences(of: "&lt;", with: "<")
        s = s.replacingOccurrences(of: "&gt;", with: ">")
        s = s.replacingOccurrences(of: "&quot;", with: "\"")
        s = s.replacingOccurrences(of: "&#39;", with: "'")
        s = s.replacingOccurrences(of: "&#x27;", with: "'")
        s = s.replacingOccurrences(of: "&nbsp;", with: " ")
        return s
    }

    static func queryParam(_ url: String, _ name: String) -> String? {
        let decoded = decodeEntities(url)
        if let items = URLComponents(string: decoded)?.queryItems,
           let v = items.first(where: { $0.name == name })?.value,
           !v.isEmpty {
            return v
        }
        // 相对路径 /l/?uddg=...
        if let q = decoded.split(separator: "?").last,
           let items = URLComponents(string: "https://dummy.invalid?\(q)")?.queryItems,
           let v = items.first(where: { $0.name == name })?.value,
           !v.isEmpty {
            return v
        }
        return nil
    }

    private static func matches(_ text: String, pattern: String) -> [[String]] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return re.matches(in: text, options: [], range: range).compactMap { match in
            (0..<match.numberOfRanges).compactMap { i in
                guard let r = Range(match.range(at: i), in: text) else { return nil }
                return String(text[r])
            }
        }
    }
}
