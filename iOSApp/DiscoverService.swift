import Foundation
import Combine

/// “发现”数据层：拉取 AI 热点新闻 + 招聘信息。纯网络 + JSON，无 UI 依赖。
///
/// 数据源（均免费、无需 key）：
///  - 新闻：HackerNews Algolia（全球科技/AI 热点，带热度分与评论数）
///  - 招聘：Remotive（远程/海外岗，可按关键词搜）
/// 国内招聘（Boss 等）无公开 API，走 App 内浏览器方案，不在此层。

struct NewsItem: Identifiable, Hashable {
    let id: String
    let title: String
    let url: String
    let points: Int
    let author: String
    let comments: Int
    let createdAt: Date?

    /// 展示用来源域名（如 github.com）。
    var host: String {
        guard let h = URL(string: url)?.host else { return "" }
        return h.replacingOccurrences(of: "www.", with: "")
    }
}

struct JobItem: Identifiable, Hashable, Codable {
    let id: String
    let title: String
    let company: String
    let url: String
    let location: String
    let category: String
    let jobType: String
    let salary: String
    let descriptionHTML: String
    let publishedAt: Date?
    let companyLogo: String

    /// 去 HTML 标签的纯文本描述。
    var descriptionText: String {
        DiscoverService.stripHTML(descriptionHTML)
    }
}

struct PaperItem: Identifiable, Hashable {
    let id: String
    let title: String
    let summary: String
    let url: String
    let authors: [String]
    let published: Date?

    var authorLine: String {
        let shown = authors.prefix(3).joined(separator: ", ")
        return authors.count > 3 ? shown + " 等" : shown
    }
}

struct RepoItem: Identifiable, Hashable {
    let id: String          // full_name
    let name: String        // owner/repo
    let description: String
    let url: String
    let stars: Int
    let language: String
    var starsText: String {
        stars >= 1000 ? String(format: "%.1fk", Double(stars) / 1000) : "\(stars)"
    }
}

struct CNNewsItem: Identifiable, Hashable {
    let id: String
    let title: String
    let url: String
    let source: String
    let published: Date?
    var rank: Int = 0        // 榜单名次（1 起），0 = 无
}

/// 中文热榜平台（orz.ai hot_news 聚合 API）。
struct HotPlatform: Identifiable, Hashable {
    let id: String       // API platform code
    let name: String     // 展示名
    let icon: String
    static let all: [HotPlatform] = [
        .init(id: "zhihu", name: "知乎", icon: "text.bubble.fill"),
        .init(id: "weibo", name: "微博", icon: "number"),
        .init(id: "bilibili", name: "B站", icon: "play.tv.fill"),
        .init(id: "douyin", name: "抖音", icon: "music.note"),
        .init(id: "juejin", name: "掘金", icon: "hammer.fill"),
        .init(id: "36kr", name: "36氪", icon: "chart.line.uptrend.xyaxis"),
        .init(id: "ithome", name: "IT之家", icon: "desktopcomputer"),
        .init(id: "baidu", name: "百度", icon: "magnifyingglass"),
    ]
}

enum DiscoverService {
    // MARK: 新闻（HackerNews Algolia）

    enum NewsSort { case hot, latest }

    /// 拉取科技/AI 热点。query 传兴趣关键词；sort=.hot 按热度、.latest 按时间。
    /// 兜底：个性化关键词可能过窄导致 HN 返回空，此时退回通用热点，保证有内容。
    static func fetchNews(query: String = "AI OR LLM OR GPU", sort: NewsSort = .hot, limit: Int = 25) async throws -> [NewsItem] {
        let items = try await hnSearch(query: query, sort: sort, limit: limit)
        if items.isEmpty && query != Self.defaultNewsQuery {
            return try await hnSearch(query: Self.defaultNewsQuery, sort: sort, limit: limit)
        }
        return items
    }

    static let defaultNewsQuery = "technology"

    private static func hnSearch(query: String, sort: NewsSort, limit: Int) async throws -> [NewsItem] {
        // /search = 按相关+热度；/search_by_date = 按时间倒序（最新）
        let endpoint = sort == .hot ? "search" : "search_by_date"
        var c = URLComponents(string: "https://hn.algolia.com/api/v1/\(endpoint)")!
        c.queryItems = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "tags", value: "story"),
            URLQueryItem(name: "hitsPerPage", value: String(limit)),
        ]
        let (data, _) = try await URLSession.shared.data(from: c.url!)
        let resp = try JSONDecoder().decode(HNResponse.self, from: data)
        let iso = ISO8601DateFormatter()
        return resp.hits.compactMap { h in
            guard let title = h.title, let url = h.url, !url.isEmpty else { return nil }
            return NewsItem(
                id: h.objectID, title: title, url: url,
                points: h.points ?? 0, author: h.author ?? "",
                comments: h.num_comments ?? 0,
                createdAt: h.created_at.flatMap { iso.date(from: $0) }
            )
        }
    }

    // MARK: 招聘（Remotive 远程岗）

    /// 拉取远程/海外岗。search 传关键词（如 "ai engineer"）。
    static func fetchJobs(search: String = "ai", limit: Int = 25) async throws -> [JobItem] {
        var c = URLComponents(string: "https://remotive.com/api/remote-jobs")!
        c.queryItems = [
            URLQueryItem(name: "search", value: search),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        let (data, _) = try await URLSession.shared.data(from: c.url!)
        let resp = try JSONDecoder().decode(RemotiveResponse.self, from: data)
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return resp.jobs.map { j in
            JobItem(
                id: String(j.id), title: j.title, company: j.company_name,
                url: j.url, location: j.candidate_required_location,
                category: j.category, jobType: j.job_type ?? "",
                salary: j.salary ?? "", descriptionHTML: j.description,
                publishedAt: j.publication_date.flatMap { fmt.date(from: $0) },
                companyLogo: j.company_logo ?? ""
            )
        }
    }

    // MARK: 论文（arXiv Atom API）

    enum PaperSort { case latest, hot }

    /// arXiv 限流保护：官方要求请求间隔 ≥3 秒，否则返回 "Rate exceeded"。
    /// 记录上次请求时间，太密就先等一会儿。
    private static var lastArxivAt: Date?

    /// 拉取 arXiv 论文。query 传领域关键词；
    /// sort=.latest 按提交时间倒序；sort=.hot 按相关度（arXiv 无引用数，relevance 近似"热"）。
    static func fetchPapers(query: String = "large language model inference", sort: PaperSort = .latest, limit: Int = 20) async throws -> [PaperItem] {
        // query 只取前 3 个词做 AND，太长 arXiv 会返回空/异常
        let terms = query.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "|" })
            .map(String.init).filter { $0.uppercased() != "OR" && !$0.isEmpty }.prefix(3)
        let searchQuery = terms.isEmpty ? "artificial intelligence" : terms.joined(separator: " AND ")

        // 节流：距上次请求不足 3.5 秒就补足间隔，避免触发限流
        if let last = lastArxivAt {
            let gap = Date().timeIntervalSince(last)
            if gap < 3.5 { try? await Task.sleep(nanoseconds: UInt64((3.5 - gap) * 1_000_000_000)) }
        }
        lastArxivAt = Date()

        var c = URLComponents(string: "https://export.arxiv.org/api/query")!
        c.queryItems = [
            URLQueryItem(name: "search_query", value: "all:\(searchQuery)"),
            URLQueryItem(name: "sortBy", value: sort == .latest ? "submittedDate" : "relevance"),
            URLQueryItem(name: "sortOrder", value: "descending"),
            URLQueryItem(name: "max_results", value: String(limit)),
        ]
        var req = URLRequest(url: c.url!)
        req.setValue("PiAgentSwift/0.1", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.data(for: req)
        // arXiv 限流时返回 200 + "Rate exceeded" 文本，据此明确报错
        if let s = String(data: data.prefix(300), encoding: .utf8), s.contains("Rate exceeded") {
            throw NSError(domain: "arXiv", code: 429, userInfo: [
                NSLocalizedDescriptionKey: "arXiv 请求过于频繁，请稍等几秒再刷新"])
        }
        return ArxivParser.parse(data)
    }

    // MARK: GitHub 项目

    enum RepoSort { case stars, recent }

    /// 拉取 GitHub 项目。query 传领域关键词（来自画像）。
    /// - sort=.stars：按星降序（经典高星，不限时间）
    /// - sort=.recent：近一年内创建、按星降序（新兴高星项目）
    static func fetchRepos(query: String = "llm", sort: RepoSort = .stars,
                           minStars: Int = 1000, limit: Int = 25) async throws -> [RepoItem] {
        // GitHub 关键词只取首词——多词 AND 会把结果压得很少（llm inference 同时命中的库很少）
        let kw = query.split(whereSeparator: { $0 == " " || $0 == "," || $0 == "|" })
            .map(String.init).first(where: { $0.uppercased() != "OR" && !$0.isEmpty }) ?? "trending"
        var q = "\(kw) stars:>\(minStars)"
        if sort == .recent {
            // 近一年创建的新项目；门槛降低点，否则太新攒不到很高星
            q = "\(kw) stars:>300 created:>2025-01-01"
        }
        var c = URLComponents(string: "https://api.github.com/search/repositories")!
        c.queryItems = [
            URLQueryItem(name: "q", value: q),
            URLQueryItem(name: "sort", value: sort == .stars ? "stars" : "updated"),
            URLQueryItem(name: "order", value: "desc"),
            URLQueryItem(name: "per_page", value: String(limit)),
        ]
        var req = URLRequest(url: c.url!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("PiAgentSwift", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.data(for: req)
        let resp = try JSONDecoder().decode(GHResponse.self, from: data)
        return resp.items.map { r in
            RepoItem(id: r.full_name, name: r.full_name,
                     description: r.description ?? "", url: r.html_url,
                     stars: r.stargazers_count, language: r.language ?? "")
        }
    }

    // MARK: 中文热榜（orz.ai hot_news 多平台聚合）

    /// 拉取某平台的中文热榜（知乎/微博/B站/掘金…）。约每半小时刷新。
    static func fetchCNNews(platform: String = "zhihu", limit: Int = 30) async throws -> [CNNewsItem] {
        var c = URLComponents(string: "https://orz.ai/api/v1/dailynews/")!
        c.queryItems = [URLQueryItem(name: "platform", value: platform)]
        var req = URLRequest(url: c.url!)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.data(for: req)
        let resp = try JSONDecoder().decode(HotResponse.self, from: data)
        let name = HotPlatform.all.first { $0.id == platform }?.name ?? platform
        return resp.data.prefix(limit).enumerated().compactMap { i, h in
            guard !h.title.isEmpty else { return nil }
            return CNNewsItem(id: h.url.isEmpty ? "\(platform)-\(i)" : h.url,
                              title: h.title, url: h.url, source: name,
                              published: nil, rank: i + 1)
        }
    }

    /// 聚合多个平台的中文热榜到一个列表（并发拉取，各平台失败互不影响）。
    /// 用于"一个 list + 只看和我相关"的场景。
    static func fetchCNNewsAll(platforms: [String], perPlatform: Int = 30) async throws -> [CNNewsItem] {
        var merged: [CNNewsItem] = []
        await withTaskGroup(of: [CNNewsItem].self) { group in
            for p in platforms {
                group.addTask { (try? await fetchCNNews(platform: p, limit: perPlatform)) ?? [] }
            }
            for await items in group { merged.append(contentsOf: items) }
        }
        // 按 url 去重（不同平台可能转同一篇）
        var seen = Set<String>()
        return merged.filter { item in
            let key = item.url.isEmpty ? item.title : item.url
            return seen.insert(key).inserted
        }
    }

    // MARK: HTML → 纯文本
    static func stripHTML(_ html: String) -> String {
        var s = html
        for p in ["<script[^>]*>[\\s\\S]*?</script>", "<style[^>]*>[\\s\\S]*?</style>", "<[^>]+>"] {
            s = s.replacingOccurrences(of: p, with: " ", options: .regularExpression)
        }
        s = s.replacingOccurrences(of: "&nbsp;", with: " ")
             .replacingOccurrences(of: "&amp;", with: "&")
             .replacingOccurrences(of: "&lt;", with: "<")
             .replacingOccurrences(of: "&gt;", with: ">")
             .replacingOccurrences(of: "&#39;", with: "'")
             .replacingOccurrences(of: "&quot;", with: "\"")
        s = s.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: DTO

    private struct HNResponse: Decodable { let hits: [HNHit] }
    private struct HNHit: Decodable {
        let objectID: String
        let title: String?
        let url: String?
        let points: Int?
        let author: String?
        let num_comments: Int?
        let created_at: String?
    }
    struct GHResponse: Decodable { let items: [GHRepo] }
    struct GHRepo: Decodable {
        let full_name: String
        let description: String?
        let html_url: String
        let stargazers_count: Int
        let language: String?
    }
    struct HotResponse: Decodable { let data: [HotItem] }
    struct HotItem: Decodable {
        let title: String
        let url: String
    }
    private struct RemotiveResponse: Decodable { let jobs: [RemotiveJob] }
    private struct RemotiveJob: Decodable {
        let id: Int
        let title: String
        let company_name: String
        let company_logo: String?
        let category: String
        let job_type: String?
        let candidate_required_location: String
        let salary: String?
        let publication_date: String?
        let url: String
        let description: String
    }
}

/// arXiv Atom XML 解析（SAX 式）。arXiv 返回 Atom feed，用 XMLParser 抽 entry。
private final class ArxivParser: NSObject, XMLParserDelegate {
    static func parse(_ data: Data) -> [PaperItem] {
        let p = ArxivParser()
        let parser = XMLParser(data: data)
        parser.delegate = p
        parser.parse()
        return p.items
    }

    private var items: [PaperItem] = []
    private var cur = ""            // 当前累积的文本
    private var inEntry = false
    private var id = "", title = "", summary = "", link = ""
    private var authors: [String] = []
    private var published = ""

    func parser(_ parser: XMLParser, didStartElement el: String, namespaceURI: String?,
                qualifiedName qN: String?, attributes attrs: [String: String]) {
        cur = ""
        if el == "entry" {
            inEntry = true; id = ""; title = ""; summary = ""; link = ""; authors = []; published = ""
        }
        // <link rel="alternate" href="..."> 是论文摘要页
        if inEntry, el == "link", attrs["rel"] == "alternate" || attrs["rel"] == nil,
           let href = attrs["href"] { link = href }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { cur += string }

    func parser(_ parser: XMLParser, didEndElement el: String, namespaceURI: String?, qualifiedName qN: String?) {
        let text = cur.trimmingCharacters(in: .whitespacesAndNewlines)
        guard inEntry else { return }
        switch el {
        case "id": if id.isEmpty { id = text }
        case "title": title = text.replacingOccurrences(of: "\n", with: " ")
        case "summary": summary = text.replacingOccurrences(of: "\n", with: " ")
        case "name": if !text.isEmpty { authors.append(text) }
        case "published": published = text
        case "entry":
            inEntry = false
            let iso = ISO8601DateFormatter()
            let url = link.isEmpty ? id : link
            items.append(PaperItem(
                id: id.isEmpty ? url : id, title: title, summary: summary,
                url: url, authors: authors, published: iso.date(from: published)))
        default: break
        }
        cur = ""
    }
}
