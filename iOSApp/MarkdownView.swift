import SwiftUI
#if canImport(WebKit)
import WebKit
#endif

/// Markdown 富文本渲染（标题/表格/链接/加粗/列表/代码）。
///
/// 为什么用 WKWebView 而非 SwiftUI Text：SwiftUI 的 Text(markdown:) 只支持行内格式
/// （加粗/链接），**不支持表格、标题等块级元素**。agent 回复里常有 Markdown 表格，
/// 所以用一个轻量 Markdown→HTML 转换 + WKWebView 渲染，表格/链接都能正确显示。
///
/// 零第三方依赖：转换器是自写的（覆盖 agent 输出的常见元素），HTML/CSS 内联，不联网。
/// 链接点击 → 用系统 Safari 打开（不在气泡内跳转）。高度自适应内容。
#if canImport(WebKit)
struct MarkdownView: UIViewRepresentable {
    let markdown: String
    @Binding var height: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> WKWebView {
        let wv = WKWebView()
        wv.navigationDelegate = context.coordinator
        wv.scrollView.isScrollEnabled = false      // 由 SwiftUI 外层滚动
        wv.isOpaque = false
        wv.backgroundColor = .clear
        wv.scrollView.backgroundColor = .clear
        return wv
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        webView.loadHTMLString(Self.htmlDocument(from: markdown), baseURL: nil)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let parent: MarkdownView
        init(_ parent: MarkdownView) { self.parent = parent }

        // 页面加载完 → 量出真实内容高度，回传给 SwiftUI
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.evaluateJavaScript("document.body.scrollHeight") { result, _ in
                if let h = result as? CGFloat {
                    DispatchQueue.main.async { self.parent.height = h }
                }
            }
        }

        // 链接点击 → 用系统浏览器打开，不在气泡内导航
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
            } else {
                decisionHandler(.allow)
            }
        }
    }

    // MARK: Markdown → HTML 文档

    static func htmlDocument(from markdown: String) -> String {
        let body = MarkdownToHTML.convert(markdown)
        return """
        <!doctype html><html><head><meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
          :root { color-scheme: light dark; }
          body { font: -apple-system-body, sans-serif; margin: 0; padding: 0;
                 color: -apple-system-label; -webkit-text-size-adjust: 100%;
                 word-wrap: break-word; }
          h1,h2,h3 { margin: 8px 0 4px; font-weight: 600; }
          h1 { font-size: 1.3em; } h2 { font-size: 1.15em; } h3 { font-size: 1.05em; }
          p { margin: 4px 0; line-height: 1.5; }
          a { color: #7C3AED; text-decoration: none; }
          code { background: rgba(127,127,127,0.15); padding: 1px 4px; border-radius: 4px;
                 font-family: ui-monospace, monospace; font-size: 0.9em; }
          pre { background: rgba(127,127,127,0.12); padding: 10px; border-radius: 8px; overflow-x: auto; }
          pre code { background: none; padding: 0; }
          ul,ol { margin: 4px 0; padding-left: 20px; }
          li { line-height: 1.5; }
          table { border-collapse: collapse; width: 100%; margin: 6px 0; font-size: 0.92em; }
          th,td { border: 1px solid rgba(127,127,127,0.35); padding: 6px 8px; text-align: left; }
          th { background: rgba(124,58,237,0.12); font-weight: 600; }
          @media (prefers-color-scheme: dark) { a { color: #A78BFA; } }
        </style></head><body>\(body)</body></html>
        """
    }
}

/// 极简 Markdown→HTML 转换器（覆盖 agent 输出常见元素）。可独立测试。
/// 支持：标题(#/##/###)、表格(| |)、无序/有序列表、加粗**、斜体*、行内代码`、
/// 代码块```、链接[t](u)、段落。
enum MarkdownToHTML {
    static func convert(_ md: String) -> String {
        let lines = md.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var html = ""
        var i = 0

        func inline(_ s: String) -> String {
            var t = escape(s)
            // 代码 `x`
            t = replace(t, #"`([^`]+)`"#) { "<code>\($0[1])</code>" }
            // 加粗 **x**
            t = replace(t, #"\*\*([^*]+)\*\*"#) { "<strong>\($0[1])</strong>" }
            // 斜体 *x*
            t = replace(t, #"(?<!\*)\*([^*]+)\*(?!\*)"#) { "<em>\($0[1])</em>" }
            // 链接 [t](u)
            t = replace(t, #"\[([^\]]+)\]\(([^)]+)\)"#) { "<a href=\"\($0[2])\">\($0[1])</a>" }
            return t
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // 代码块 ```
            if trimmed.hasPrefix("```") {
                var code = ""
                i += 1
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    code += escape(lines[i]) + "\n"; i += 1
                }
                html += "<pre><code>\(code)</code></pre>"
                i += 1; continue
            }

            // 表格：当前行含 | 且下一行是分隔行 |---|
            if trimmed.contains("|"), i + 1 < lines.count,
               lines[i+1].trimmingCharacters(in: .whitespaces).range(of: #"^\|?[\s:|-]+\|?$"#, options: .regularExpression) != nil,
               lines[i+1].contains("-") {
                let header = splitRow(trimmed)
                var t = "<table><thead><tr>" + header.map { "<th>\(inline($0))</th>" }.joined() + "</tr></thead><tbody>"
                i += 2
                while i < lines.count && lines[i].trimmingCharacters(in: .whitespaces).contains("|") {
                    let cells = splitRow(lines[i].trimmingCharacters(in: .whitespaces))
                    t += "<tr>" + cells.map { "<td>\(inline($0))</td>" }.joined() + "</tr>"
                    i += 1
                }
                t += "</tbody></table>"
                html += t; continue
            }

            // 标题
            if let m = trimmed.range(of: #"^(#{1,3})\s+"#, options: .regularExpression) {
                let level = trimmed.distance(from: trimmed.startIndex, to: trimmed.index(before: m.upperBound))
                let clampLevel = min(3, trimmed.prefix(while: { $0 == "#" }).count)
                _ = level
                let content = String(trimmed[m.upperBound...])
                html += "<h\(clampLevel)>\(inline(content))</h\(clampLevel)>"
                i += 1; continue
            }

            // 无序列表
            if trimmed.range(of: #"^[-*]\s+"#, options: .regularExpression) != nil {
                var items = ""
                while i < lines.count,
                      let r = lines[i].trimmingCharacters(in: .whitespaces).range(of: #"^[-*]\s+"#, options: .regularExpression) {
                    let c = String(lines[i].trimmingCharacters(in: .whitespaces)[r.upperBound...])
                    items += "<li>\(inline(c))</li>"; i += 1
                }
                html += "<ul>\(items)</ul>"; continue
            }

            // 有序列表
            if trimmed.range(of: #"^\d+\.\s+"#, options: .regularExpression) != nil {
                var items = ""
                while i < lines.count,
                      let r = lines[i].trimmingCharacters(in: .whitespaces).range(of: #"^\d+\.\s+"#, options: .regularExpression) {
                    let c = String(lines[i].trimmingCharacters(in: .whitespaces)[r.upperBound...])
                    items += "<li>\(inline(c))</li>"; i += 1
                }
                html += "<ol>\(items)</ol>"; continue
            }

            // 空行 / 分隔线
            if trimmed.isEmpty { i += 1; continue }
            if trimmed == "---" { html += "<hr>"; i += 1; continue }

            // 普通段落
            html += "<p>\(inline(trimmed))</p>"
            i += 1
        }
        return html
    }

    private static func splitRow(_ s: String) -> [String] {
        var r = s
        if r.hasPrefix("|") { r.removeFirst() }
        if r.hasSuffix("|") { r.removeLast() }
        return r.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
         .replacingOccurrences(of: "<", with: "&lt;")
         .replacingOccurrences(of: ">", with: "&gt;")
    }

    /// 正则替换辅助：捕获组用闭包生成替换。
    private static func replace(_ s: String, _ pattern: String, _ transform: ([String]) -> String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return s }
        let ns = s as NSString
        var result = ""
        var last = 0
        re.enumerateMatches(in: s, range: NSRange(location: 0, length: ns.length)) { m, _, _ in
            guard let m else { return }
            result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            var groups: [String] = []
            for g in 0..<m.numberOfRanges {
                let r = m.range(at: g)
                groups.append(r.location == NSNotFound ? "" : ns.substring(with: r))
            }
            result += transform(groups)
            last = m.range.location + m.range.length
        }
        result += ns.substring(from: last)
        return result
    }
}
#endif
