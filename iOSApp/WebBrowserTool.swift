import Foundation
import OSLog
import PiAgentKit
#if canImport(WebKit)
import WebKit
#endif

/// 内嵌浏览器原语工具（方案 A：只提供原语，动作逻辑下沉到 web-browsing skill）。
///
/// 设计原则（按用户要求纠正）：App 侧**不硬编码 open/click/type 这些动作**，
/// 只提供两个最小原语，让 agent 按 skill 里的 JS 套路**自己现写 JS** 操作页面
/// —— 这正是 web-access 强在“给 agent 一个 eval 原语”的本质。
///
///   - browser_eval(js)：在共享浏览器里执行 JS（**支持 await**，可等异步渲染）
///   - browser_wait(selector?)：轮询等元素出现 / 页面就绪（不再瞎等固定时间）
///
/// 二者都作用于 SharedBrowser —— 那个可见、带用户登录态的同一个 WKWebView。
/// 动作（读正文/点击/填表/滚动/等待）全部写在 `web-browsing` skill 的 JS 里，改进不用重编 App。

struct BrowserEvalTool: Tool {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "PiAgent",
        category: "BrowserEvalTool"
    )

    let name = "browser_eval"
    let description = """
    在内嵌浏览器（共享同一个带登录态的页面）里执行 JavaScript 并返回结果。
    JS body 可用 await（如 await fetch、等待渲染）。要打开网址就 eval `location.href='https://...'` 或 `window.open`。
    读正文/点击/填表/滚动等具体操作，先 load_skill("web-browsing") 看 JS 套路。返回值请用 return，对象会自动 JSON 化。
    """
    var permission: ToolPermission { .ask }

    let maxChars: Int
    init(maxChars: Int = 8000) { self.maxChars = maxChars }

    var parametersSchema: JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object([
                "js": .object([
                    "type": .string("string"),
                    "description": .string("要执行的 JavaScript 函数体（可含 await 和 return）"),
                ]),
            ]),
            "required": .array([.string("js")]),
        ])
    }

    func execute(arguments: [String: JSONValue]) async throws -> ToolResult {
        guard let js = arguments["js"]?.stringValue, !js.isEmpty else {
            throw ToolError.missingArgument("js")
        }
        #if canImport(WebKit)
        Self.logger.info("browser_eval：\(js.count) 字符")
        let result = try await SharedBrowser.shared.evalAsync(js)
        let trimmed = result.count > maxChars ? String(result.prefix(maxChars)) + "\n…（已截断）" : result
        return ToolResult(text: trimmed.isEmpty ? "（无返回值）" : trimmed)
        #else
        throw NSError(domain: "BrowserEvalTool", code: -1,
            userInfo: [NSLocalizedDescriptionKey: "此平台无 WebKit。"])
        #endif
    }
}

struct BrowserWaitTool: Tool {
    let name = "browser_wait"
    let description = "等待内嵌浏览器页面就绪或某元素出现（轮询，就绪即返回）。传 selector 等该 CSS 元素出现；不传则等页面加载完成。操作页面后、读取前用它，避免读到还没渲染的内容。"
    var permission: ToolPermission { .allow }   // 只是等待，无副作用

    var parametersSchema: JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object([
                "selector": .object([
                    "type": .string("string"),
                    "description": .string("要等待出现的 CSS 选择器；省略则等页面 readyState=complete"),
                ]),
                "timeout": .object([
                    "type": .string("number"),
                    "description": .string("最长等待秒数，默认 15"),
                ]),
            ]),
        ])
    }

    func execute(arguments: [String: JSONValue]) async throws -> ToolResult {
        #if canImport(WebKit)
        let selector = arguments["selector"]?.stringValue
        let timeout = arguments["timeout"]?.doubleValue ?? 15
        let ok = await SharedBrowser.shared.waitFor(selector: selector, timeout: timeout)
        if ok {
            return ToolResult(text: selector == nil ? "页面已就绪。" : "元素已出现：\(selector!)")
        }
        return ToolResult(text: selector == nil ? "等待超时：页面未就绪。" : "等待超时：未等到元素 \(selector!)。")
        #else
        throw NSError(domain: "BrowserWaitTool", code: -1,
            userInfo: [NSLocalizedDescriptionKey: "此平台无 WebKit。"])
        #endif
    }
}

/// 网页正文抽取 JS（供 web-browsing skill 引用；也是 read 动作的标准片段）。
enum WebExtractJS {
    static let js = """
    (function () {
      try {
        function extract(node) {
          if (!node) return '';
          var clone = node.cloneNode(true);
          var kill = clone.querySelectorAll('script,style,noscript,nav,footer,header,aside,svg,iframe');
          for (var i = 0; i < kill.length; i++) {
            if (kill[i].parentNode) kill[i].parentNode.removeChild(kill[i]);
          }
          var text = clone.textContent || '';
          return text
            .replace(/\\r/g, '')
            .replace(/[ \\t]+\\n/g, '\\n')
            .replace(/\\n[ \\t]+/g, '\\n')
            .replace(/\\n{3,}/g, '\\n\\n')
            .trim();
        }

        var candidates = [
          { name: 'article', node: document.querySelector('article') },
          { name: 'main', node: document.querySelector('main') },
          { name: 'body', node: document.body }
        ];
        var best = { name: 'none', text: '' };
        for (var i = 0; i < candidates.length; i++) {
          var text = extract(candidates[i].node);
          if (text.length > best.text.length) best = { name: candidates[i].name, text: text };
          if (text.length >= 100) {
            return JSON.stringify({ ok: true, text: text, source: candidates[i].name });
          }
        }
        return JSON.stringify({ ok: true, text: best.text, source: best.name });
      } catch (e) {
        return JSON.stringify({
          ok: false,
          text: '',
          error: String(e && e.stack ? e.stack : e)
        });
      }
    })();
    """
}

#if canImport(WebKit)
/// 后台无界面地加载网页并抽取文本。WKWebView 必须在主线程使用。
@MainActor
final class WebPageLoader: NSObject, WKNavigationDelegate {
    static let shared = WebPageLoader()

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "PiAgent",
        category: "WebPageLoader"
    )

    private var webView: WKWebView?
    private var continuation: CheckedContinuation<Void, Error>?
    private var timeoutTask: Task<Void, Never>?
    private var activeRequestID: String?

    func loadText(url: URL, js: String, timeout: TimeInterval = 25) async throws -> String {
        let requestID = String(UUID().uuidString.prefix(8))
        if let activeRequestID {
            Self.logger.error("[\(requestID, privacy: .public)] 拒绝并发加载；当前请求 [\(activeRequestID, privacy: .public)] 尚未结束")
            throw BrowseError.busy
        }
        activeRequestID = requestID
        defer { cleanup() }
        Self.logger.info("[\(requestID, privacy: .public)] 开始加载：\(url.absoluteString, privacy: .public)，超时 \(timeout) 秒")

        // 等页面加载完成
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    let config = WKWebViewConfiguration()
                    // innerText 依赖布局；给隐藏 WebView 一个接近 iPhone 的真实 viewport。
                    let viewport = CGRect(x: 0, y: 0, width: 390, height: 844)
                    let wv = WKWebView(frame: viewport, configuration: config)
                    #if DEBUG
                    if #available(iOS 16.4, macOS 13.3, *) { wv.isInspectable = true }
                    #endif
                    wv.navigationDelegate = self
                    self.webView = wv
                    self.continuation = cont
                    self.timeoutTask = Task { [weak self] in
                        do {
                            try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                        } catch {
                            return
                        }
                        Self.logger.error("[\(requestID, privacy: .public)] 页面加载超时")
                        self?.failIfPending(BrowseError.timeout, requestID: requestID)
                    }
                    wv.load(URLRequest(url: url))
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.cancelIfActive(requestID: requestID)
                }
            }
        } catch {
            Self.logger.error("[\(requestID, privacy: .public)] 导航阶段失败：\(error.localizedDescription, privacy: .public)")
            throw error
        }

        // didFinish 表示主导航完成，但 SPA/响应式页面仍可能继续更新 DOM。
        try await Task.sleep(nanoseconds: 350_000_000)
        try Task.checkCancellation()

        // 加载完成后再抽正文
        Self.logger.debug("[\(requestID, privacy: .public)] 开始执行正文抽取 JS")
        let result: Any?
        do {
            result = try await webView?.evaluateJavaScript(js)
        } catch {
            Self.logger.error("[\(requestID, privacy: .public)] JS 执行失败：\(error.localizedDescription, privacy: .public)")
            throw error
        }
        let text = (result as? String) ?? ""
        Self.logger.info("[\(requestID, privacy: .public)] JS 抽取完成：\(text.count) 字符")
        return text
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Self.logger.info("[\(self.requestLabel, privacy: .public)] 导航完成：\(self.urlLabel(webView), privacy: .public)")
        resume(nil)
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Self.logger.error("[\(self.requestLabel, privacy: .public)] 页面导航失败：\(error.localizedDescription, privacy: .public)，URL：\(self.urlLabel(webView), privacy: .public)")
        resume(error)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Self.logger.error("[\(self.requestLabel, privacy: .public)] 初始导航失败：\(error.localizedDescription, privacy: .public)，URL：\(self.urlLabel(webView), privacy: .public)")
        resume(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Self.logger.fault("[\(self.requestLabel, privacy: .public)] WebContent 进程退出，URL：\(self.urlLabel(webView), privacy: .public)")
        resume(BrowseError.webContentProcessTerminated)
    }

    private func resume(_ error: Error?) {
        timeoutTask?.cancel(); timeoutTask = nil
        guard let cont = continuation else {
            Self.logger.debug("[\(self.requestLabel, privacy: .public)] 收到重复或过期的导航回调")
            return
        }
        continuation = nil
        if let error { cont.resume(throwing: error) } else { cont.resume() }
    }
    private func failIfPending(_ error: Error, requestID: String) {
        guard activeRequestID == requestID else { return }
        resume(error)
    }
    private func cancelIfActive(requestID: String) {
        guard activeRequestID == requestID else { return }
        Self.logger.notice("[\(requestID, privacy: .public)] 收到任务取消，停止网页加载")
        webView?.stopLoading()
        resume(CancellationError())
    }
    private func cleanup() {
        Self.logger.debug("[\(self.requestLabel, privacy: .public)] 清理 WKWebView")
        timeoutTask?.cancel()
        timeoutTask = nil
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView = nil
        continuation = nil
        activeRequestID = nil
    }

    private var requestLabel: String { activeRequestID ?? "无活动请求" }
    private func urlLabel(_ webView: WKWebView) -> String {
        webView.url?.absoluteString ?? "<nil>"
    }

    enum BrowseError: Error, LocalizedError {
        case timeout
        case busy
        case webContentProcessTerminated

        var errorDescription: String? {
            switch self {
            case .timeout: return "页面加载超时"
            case .busy: return "已有网页正在加载，请稍后再试"
            case .webContentProcessTerminated: return "网页内容进程意外退出"
            }
        }
    }
}
#endif
