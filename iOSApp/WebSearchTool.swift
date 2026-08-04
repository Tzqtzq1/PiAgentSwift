import Foundation
import OSLog
import PiAgentKit
#if canImport(WebKit)
import WebKit
#endif

/// 内嵌浏览器搜索工具（方案 C）。
///
/// 用 WKWebView 加载 DuckDuckGo 的精简 HTML 版搜索页（html.duckduckgo.com/html/），
/// 注入 JS 抽出结果的「标题 + 链接 + 摘要」列表返回给模型。
/// 与 WebBrowserTool 组合成闭环：先 web_search 拿到候选 URL，再 browse_page 深读某条。
///
/// 选 DuckDuckGo HTML 版的原因：它是服务端渲染的静态 HTML，结果结构稳定、无需登录、
/// 反爬相对宽松，最适合在受限的 iOS WebView 里抽取。
struct WebSearchTool: Tool {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "PiAgent",
        category: "WebSearchTool"
    )

    let name = "web_search"
    let description = "用内嵌浏览器搜索网页，返回结果的标题、链接和摘要列表。需要查最新/外部信息时先用它，再用 browse_page 深读。"
    var permission: ToolPermission { .ask }

    let maxResults: Int
    init(maxResults: Int = 8) { self.maxResults = maxResults }

    var parametersSchema: JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object([
                "query": .object([
                    "type": .string("string"),
                    "description": .string("搜索关键词"),
                ]),
            ]),
            "required": .array([.string("query")]),
        ])
    }

    func execute(arguments: [String: JSONValue]) async throws -> ToolResult {
        guard let query = arguments["query"]?.stringValue, !query.isEmpty else {
            throw ToolError.missingArgument("query")
        }
        #if canImport(WebKit)
        Self.logger.info("web_search 开始：查询长度 \(query.count) 字符，最多 \(maxResults) 条")

        // 多引擎回退：先 DuckDuckGo（结果质量好但国内常访问不了），失败/空则退到百度（国内可访问）。
        // 顺序尝试，任一拿到结果即返回。
        let engines = Self.engines(query: query, limit: maxResults)
        var lastError: Error?
        for engine in engines {
            do {
                let json = try await WebPageLoader.shared.loadText(url: engine.url, js: engine.js, timeout: engine.timeout)
                let items = Self.parse(json)
                if !items.isEmpty {
                    Self.logger.info("web_search 完成：\(engine.name) 返回 \(items.count) 条")
                    let text = items.enumerated().map { i, it in
                        "\(i + 1). \(it.title)\n   \(it.url)\n   \(it.snippet)"
                    }.joined(separator: "\n\n")
                    return ToolResult(text: "「\(query)」的搜索结果（来源：\(engine.name)）：\n\n\(text)")
                }
                Self.logger.notice("web_search \(engine.name) 无结果，尝试下一个引擎")
            } catch {
                lastError = error
                Self.logger.error("web_search \(engine.name) 失败：\(error.localizedDescription, privacy: .public)，尝试下一个引擎")
            }
        }
        // 所有引擎都失败/无结果
        if let lastError { _ = lastError }
        return ToolResult(text: "没有搜到「\(query)」的结果（外网引擎可能不可访问，已尝试国内源仍无结果）。")
        #else
        throw NSError(domain: "WebSearchTool", code: -1,
            userInfo: [NSLocalizedDescriptionKey: "此平台无 WebKit，无法使用内嵌浏览器搜索。"])
        #endif
    }

    private struct SearchItem: Decodable {
        let title: String
        let url: String
        let snippet: String
    }

    private struct Engine {
        let name: String
        let url: URL
        let js: String
        let timeout: TimeInterval
    }

    /// 搜索引擎列表（按优先级）：DuckDuckGo → 百度。DDG 国内常被墙，百度兜底。
    /// DDG 给短超时（8s），被墙时快速失败、尽快回退到百度，不让用户干等。
    private static func engines(query: String, limit: Int) -> [Engine] {
        var list: [Engine] = []
        var ddg = URLComponents(string: "https://html.duckduckgo.com/html/")!
        ddg.queryItems = [URLQueryItem(name: "q", value: query)]
        if let u = ddg.url { list.append(Engine(name: "DuckDuckGo", url: u, js: extractDDGJS(limit: limit), timeout: 8)) }
        // 必应中国版：国内可直接访问，结果质量远好于百度（广告/营销号少），作为首选国内源
        var bing = URLComponents(string: "https://cn.bing.com/search")!
        bing.queryItems = [URLQueryItem(name: "q", value: query)]
        if let u = bing.url { list.append(Engine(name: "Bing", url: u, js: extractBingJS(limit: limit), timeout: 18)) }
        // 百度：最后兜底
        var baidu = URLComponents(string: "https://www.baidu.com/s")!
        baidu.queryItems = [URLQueryItem(name: "wd", value: query)]
        if let u = baidu.url { list.append(Engine(name: "百度", url: u, js: extractBaiduJS(limit: limit), timeout: 20)) }
        return list
    }

    private static func parse(_ json: String) -> [SearchItem] {
        guard let data = json.data(using: .utf8),
              let items = try? JSONDecoder().decode([SearchItem].self, from: data) else { return [] }
        return items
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
}
