import Foundation
import OSLog
import PiAgentKit
#if canImport(WebKit)
import WebKit
#endif

/// 网页搜索工具。
///
/// 两条路径：
/// 1. **HTTP / API 模式**（默认）：`URLSession` 拉搜索页 HTML 再解析。不占 WebView，
///    多个 `queries` 用 `TaskGroup` 并行。
/// 2. **WebView 兜底**：HTTP 抽空或失败时，再用隐藏 WKWebView 渲染后跑 JS。
///    `WebPageLoader` 是单例，兜底路径只能串行。
///
/// 拿到候选 URL 后，用 `fetch_url` 或 `browser_eval` 深读。
struct WebSearchTool: Tool {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "PiAgent",
        category: "WebSearchTool"
    )

    let name = "web_search"
    let description = """
    搜索网页，返回结果的标题、链接和摘要。需要最新/外部信息时先用它，再用 fetch_url 或 browser_eval 深读。\
    一次可传多个关键词（queries），会并行搜索后合并返回；只有一个词时也可传 query。\
    多个独立搜索或读网页，请在同一轮同时调用 web_search / fetch_url，不要拆成多轮。
    """
    var permission: ToolPermission { .ask }

    let maxResults: Int
    init(maxResults: Int = 8) { self.maxResults = maxResults }

    var parametersSchema: JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object([
                "queries": .object([
                    "type": .string("array"),
                    "description": .string("要搜索的关键词列表，可一次传多个并行查询（最多 \(SERPSearch.maxQueries) 个）"),
                    "items": .object(["type": .string("string")]),
                ]),
                "query": .object([
                    "type": .string("string"),
                    "description": .string("单个搜索关键词（兼容旧调用；多个词请用 queries）"),
                ]),
            ]),
            "required": .array([.string("queries")]),
        ])
    }

    func execute(arguments: [String: JSONValue]) async throws -> ToolResult {
        let queries = SERPSearch.collectQueries(from: arguments)
        guard !queries.isEmpty else {
            throw ToolError.missingArgument("queries")
        }
        Self.logger.info("web_search 开始：\(queries.count) 个查询，每查询最多 \(self.maxResults) 条")

        var results = await SERPSearch.searchHTTP(queries: queries, maxResults: maxResults)

        #if canImport(WebKit)
        for i in results.indices where results[i].items.isEmpty {
            let query = results[i].query
            Self.logger.notice("web_search HTTP 无结果，WebView 兜底：\(query, privacy: .public)")
            let fallback = await searchViaWebView(query: query)
            if !fallback.items.isEmpty {
                results[i] = fallback
            } else if results[i].note == nil {
                results[i] = SERPQueryResult(query: query, engine: "", items: [], note: fallback.note)
            }
        }
        #endif

        let text = SERPSearch.format(results)
        let hits = results.filter { !$0.items.isEmpty }.count
        Self.logger.info("web_search 完成：\(hits)/\(queries.count) 个查询有结果")
        return ToolResult(text: text)
    }

    #if canImport(WebKit)
    private func searchViaWebView(query: String) async -> SERPQueryResult {
        let engines = Self.engines(query: query, limit: maxResults)
        var lastNote: String?
        for engine in engines {
            do {
                let json = try await WebPageLoader.shared.loadText(url: engine.url, js: engine.js, timeout: engine.timeout)
                let items = Self.parseJSItems(json)
                if !items.isEmpty {
                    Self.logger.info("web_search WebView \(engine.name) 返回 \(items.count) 条")
                    return SERPQueryResult(query: query, engine: engine.name, items: items)
                }
                lastNote = "\(engine.name) 无结果"
                Self.logger.notice("web_search WebView \(engine.name) 无结果，尝试下一个引擎")
            } catch {
                lastNote = "\(engine.name)：\(error.localizedDescription)"
                Self.logger.error("web_search WebView \(engine.name) 失败：\(error.localizedDescription, privacy: .public)")
            }
        }
        return SERPQueryResult(query: query, engine: "", items: [], note: lastNote)
    }

    private struct Engine {
        let name: String
        let url: URL
        let js: String
        let timeout: TimeInterval
    }

    /// WebView 兜底引擎：DuckDuckGo → 必应 → 百度。DDG 短超时，被墙时尽快回退。
    private static func engines(query: String, limit: Int) -> [Engine] {
        var list: [Engine] = []
        var ddg = URLComponents(string: "https://html.duckduckgo.com/html/")!
        ddg.queryItems = [URLQueryItem(name: "q", value: query)]
        if let u = ddg.url { list.append(Engine(name: "DuckDuckGo", url: u, js: extractDDGJS(limit: limit), timeout: 8)) }
        var bing = URLComponents(string: "https://cn.bing.com/search")!
        bing.queryItems = [URLQueryItem(name: "q", value: query)]
        if let u = bing.url { list.append(Engine(name: "Bing", url: u, js: extractBingJS(limit: limit), timeout: 18)) }
        var baidu = URLComponents(string: "https://www.baidu.com/s")!
        baidu.queryItems = [URLQueryItem(name: "wd", value: query)]
        if let u = baidu.url { list.append(Engine(name: "百度", url: u, js: extractBaiduJS(limit: limit), timeout: 20)) }
        return list
    }

    private static func parseJSItems(_ json: String) -> [SERPItem] {
        struct Item: Decodable {
            let title: String
            let url: String
            let snippet: String
        }
        guard let data = json.data(using: .utf8),
              let items = try? JSONDecoder().decode([Item].self, from: data) else { return [] }
        return items.map { SERPItem(title: $0.title, url: $0.url, snippet: $0.snippet) }
    }

    /// 抽取必应结果。结果块 li.b_algo，标题在 h2 a（href 是真实 URL，不像百度是跳转包装），
    /// 摘要在 .b_caption p 或 .b_algoSlug。质量高、链接干净，是国内可访问里的首选。
    static func extractBingJS(limit: Int) -> String {
        """
        (function () {
          try {
            var out = [];
            var nodes = document.querySelectorAll('#b_results > li.b_algo, li.b_algo');
            for (var i = 0; i < nodes.length && out.length < \(limit); i++) {
              var a = nodes[i].querySelector('h2 a');
              if (!a) continue;
              var title = (a.innerText || a.textContent || '').trim();
              var href = a.getAttribute('href') || '';
              var snEl = nodes[i].querySelector('.b_caption p, .b_algoSlug, p');
              var snippet = snEl ? (snEl.innerText || '').trim() : '';
              if (title && href && href.indexOf('http') === 0) out.push({ title: title, url: href, snippet: snippet });
            }
            return JSON.stringify(out);
          } catch (e) { return '[]'; }
        })();
        """
    }

    /// 抽取 DuckDuckGo HTML 版结果。结果块是 .result，标题在 .result__a，摘要在 .result__snippet。
    /// DDG 的链接是重定向包装的（/l/?uddg=...），JS 里解出真实 URL。
    static func extractDDGJS(limit: Int) -> String {
        """
        (function () {
          try {
            var out = [];
            var nodes = document.querySelectorAll('.result');
            for (var i = 0; i < nodes.length && out.length < \(limit); i++) {
              var a = nodes[i].querySelector('.result__a');
              if (!a) continue;
              var title = (a.innerText || '').trim();
              var href = a.getAttribute('href') || '';
              try {
                var m = href.match(/[?&]uddg=([^&]+)/);
                if (m) href = decodeURIComponent(m[1]);
              } catch (e) {}
              var sn = nodes[i].querySelector('.result__snippet');
              var snippet = sn ? (sn.innerText || '').trim() : '';
              if (title && href) out.push({ title: title, url: href, snippet: snippet });
            }
            return JSON.stringify(out);
          } catch (e) { return '[]'; }
        })();
        """
    }

    /// 抽取百度搜索结果。百度结果块为 .result / .c-container，标题在 h3 a，摘要在 .c-abstract 或正文。
    /// 百度真实链接是跳转包装的（baidu.com/link?url=...），但对模型来说标题+摘要已够用，url 保留跳转链接即可点开。
    static func extractBaiduJS(limit: Int) -> String {
        """
        (function () {
          try {
            var out = [];
            var nodes = document.querySelectorAll('#content_left .result, #content_left .c-container, .result, .c-container');
            for (var i = 0; i < nodes.length && out.length < \(limit); i++) {
              var a = nodes[i].querySelector('h3 a, a.c-title-text, .t a');
              if (!a) continue;
              var title = (a.innerText || a.textContent || '').trim();
              var href = a.getAttribute('href') || '';
              var snEl = nodes[i].querySelector('.c-abstract, .content-right_2s-H4, [class*="abstract"], .c-span-last');
              var snippet = snEl ? (snEl.innerText || '').trim() : '';
              if (!snippet) {
                var t = (nodes[i].innerText || '').replace(/\\s+/g, ' ').trim();
                snippet = t.slice(0, 120);
              }
              if (title && href) out.push({ title: title, url: href, snippet: snippet });
            }
            return JSON.stringify(out);
          } catch (e) { return '[]'; }
        })();
        """
    }
    #endif
}
