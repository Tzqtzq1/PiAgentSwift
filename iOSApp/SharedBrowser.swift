import Foundation
import OSLog
#if canImport(WebKit)
import WebKit
#endif

/// 共享浏览器内核（方案 A+B 的底座）。
///
/// 一个进程级单例 WKWebView，同时被两方使用：
///   - UI（BrowserView）显示出来，让**用户亲自登录**、观察 agent 操作
///   - agent（browser_eval / browser_wait 工具）在**同一个带登录态的 WebView** 上执行 JS
///
/// 关键设计（对标 web-access 的“准且快”）：
///   1. 持久化 WKWebsiteDataStore(.default) → cookie/登录态跨会话保留（解决反爬/登录墙）
///   2. evalAsync 用 callAsyncJavaScript → **JS 里能 await**，可等异步渲染（web-access 的 awaitPromise 等价物）
///   3. waitFor 轮询 readyState/元素出现 → 就绪即返回、不瞎等（web-access 的 waitForLoad 等价物）
///
/// 这三点正是之前“找不到位置、效果差”的根因修复。引擎仍是系统 WKWebView（iOS 唯一合规选择）。
#if canImport(WebKit)
@MainActor
final class SharedBrowser: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    static let shared = SharedBrowser()

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "PiAgent",
        category: "SharedBrowser"
    )

    /// 供 UI 和 agent 共用的同一个 WebView。持久化 data store 保留登录态。
    let webView: WKWebView

    /// 供 UI 观察的当前地址（地址栏用）。
    @Published var currentURL: String = ""
    @Published var isLoading: Bool = false
    /// 最近一次加载错误（nil = 无错），供 UI 显示失败提示 + 重试。
    @Published var lastError: String?
    /// 桌面模式开关（true = 用桌面 UA，网站给网页版；false = 移动版）。
    @Published var desktopMode: Bool = false
    /// 最近一次尝试的地址，供重试。
    private var lastURL: URL?

    /// Boss 会话缓存：记住已搜的关键词与时间，避免每次点都重新搜索（慢）。
    private var bossKeyword: String?
    private var bossSearchedAt: Date?
    /// 岗位数据保鲜时长：超过则认为过时，下次进入重新搜最新岗位。
    private static let bossFreshness: TimeInterval = 600   // 10 分钟

    /// 打开 Boss 搜索页。若同一关键词且未过期，直接复用当前页（不重新导航）。
    /// 返回 true = 这次真的发起了新搜索（外层据此决定是否触发 agent 分析）。
    @discardableResult
    func openBossSearch(url: String, keyword: String) -> Bool {
        let fresh = bossKeyword == keyword
        let recent = (bossSearchedAt.map { Date().timeIntervalSince($0) < Self.bossFreshness }) ?? false
        if fresh && recent {
            return false   // 复用已有结果，秒开
        }
        bossKeyword = keyword
        bossSearchedAt = Date()
        openSmart(url)
        return true
    }

    private static let mobileUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
    private static let desktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    /// 切换桌面/移动模式：对标 Safari 的“请求桌面网站”。
    /// 关键：不能只换 UA——那样网站发桌面版页面，但 WebView 视口仍是手机宽度，
    /// 页面被压缩渲染，点击坐标就对不上。必须同时切布局视口，这由
    /// decidePolicyFor…preferences 里的 preferredContentMode 负责（见下方 delegate）。
    func toggleDesktopMode() {
        setDesktopMode(!desktopMode)
    }

    /// 显式设桌面/移动模式（引导流程强制用桌面版：内容更全、DOM 更稳）。
    func setDesktopMode(_ on: Bool) {
        guard on != desktopMode else { return }
        desktopMode = on
        webView.customUserAgent = on ? Self.desktopUA : Self.mobileUA
        webView.reloadFromOrigin()
    }

    private var navContinuation: CheckedContinuation<Void, Error>?
    private var navTimeoutTask: Task<Void, Never>?
    /// 本次导航是否已提交（收到服务器响应、开始渲染）。SPA/长连接站点常“永不 didFinish”，
    /// 只要已提交就说明页面在渲染了，超时应按成功处理，而非报错。
    private var navCommitted = false

    private override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()        // 持久化 → 保留 cookie/登录态
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        // 用移动端 UA，拿到移动版页面（DOM 更简单、更适合抽取）
        wv.customUserAgent = Self.mobileUA
        self.webView = wv
        super.init()
        wv.navigationDelegate = self
        wv.uiDelegate = self        // 处理 target="_blank" 开新窗口的链接
        #if DEBUG
        if #available(iOS 16.4, macOS 13.3, *) { wv.isInspectable = true }
        #endif
    }

    // MARK: 导航

    /// 打开 URL，等主导航完成（readyState 由 waitFor 进一步保证）。
    /// 健壮性：加载前先停掉正在进行的导航（防单例 WebView 并发冲突）；
    /// 遇 -1005（连接丢失，真机常见偶发）自动重试一次。
    func load(_ url: URL, timeout: TimeInterval = 25) async throws {
        Self.logger.info("load：\(url.absoluteString, privacy: .public)")
        // 停掉上一次可能还在进行的导航，清掉悬空的 continuation，避免冲突
        if navContinuation != nil {
            webView.stopLoading()
            finishNav(BrowserError.superseded)
        }
        do {
            try await loadOnce(url, timeout: timeout)
        } catch let e as NSError where e.code == NSURLErrorNetworkConnectionLost || e.code == NSURLErrorNotConnectedToInternet {
            // -1005/-1009 偶发，重试一次
            Self.logger.notice("load 遇到 \(e.code)，重试一次")
            try await Task.sleep(nanoseconds: 400_000_000)
            try await loadOnce(url, timeout: timeout)
        }
    }

    private func loadOnce(_ url: URL, timeout: TimeInterval) async throws {
        isLoading = true
        defer { isLoading = false }
        navCommitted = false
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            navContinuation = cont
            navTimeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                // 超时：若页面已提交（SPA 在渲染），按成功返回；否则才算超时失败。
                if self?.navCommitted == true { self?.finishNav(nil) }
                else { self?.finishNav(BrowserError.timeout) }
            }
            webView.load(URLRequest(url: url))
        }
    }

    /// 智能地址栏：像网址就直接开，否则用 DuckDuckGo 搜索（对标 Chrome/Safari 的地址栏）。
    /// 失败写入 lastError，供 UI 显示 + 重试。
    func openSmart(_ input: String) {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return }
        let url: URL?
        if Self.looksLikeURL(s) {
            url = URL(string: s.contains("://") ? s : "https://\(s)")
        } else {
            // 普通词 → 百度搜索（国内网络可稳定访问；DuckDuckGo/Google 在大陆被墙会 -1005）
            var c = URLComponents(string: "https://www.baidu.com/s")!
            c.queryItems = [URLQueryItem(name: "wd", value: s)]
            url = c.url
        }
        guard let url else { return }
        lastURL = url
        Task {
            do {
                lastError = nil
                try await load(url)
            } catch {
                lastError = error.localizedDescription
                Self.logger.error("openSmart 加载失败：\(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// 重试上一次地址（失败提示的“重试”按钮用）。
    func retryLast() {
        guard let url = lastURL else { return }
        Task {
            do { lastError = nil; try await load(url) }
            catch { lastError = error.localizedDescription }
        }
    }

    /// 判断输入像不像网址：含协议、或含点且无空格（domain.tld）。
    static func looksLikeURL(_ s: String) -> Bool {
        if s.hasPrefix("http://") || s.hasPrefix("https://") { return true }
        if s.contains(" ") { return false }
        // 含点且点后有内容，像 baidu.com / a.cn
        if let dot = s.firstIndex(of: "."), s.index(after: dot) != s.endIndex { return true }
        return false
    }

    func goBack() { if webView.canGoBack { webView.goBack() } }
    func goForward() { if webView.canGoForward { webView.goForward() } }
    func reload() { webView.reload() }
    var canGoBack: Bool { webView.canGoBack }
    var canGoForward: Bool { webView.canGoForward }

    // MARK: eval —— 支持 async/await 的 JS 执行（web-access awaitPromise 等价物）

    /// 执行 JS（可含 await）。返回可序列化结果转成的字符串。
    /// 用 callAsyncJavaScript：body 里能写 `await ...`，这是 evaluateJavaScript 做不到的。
    func evalAsync(_ js: String, timeout: TimeInterval = 20) async throws -> String {
        let wrapped = "\(js)"   // 调用方传的就是函数体，可含 return / await
        let result = try await withThrowingTaskGroup(of: Any?.self) { group -> Any? in
            group.addTask { @MainActor in
                try await self.webView.callAsyncJavaScript(
                    wrapped, arguments: [:], contentWorld: .defaultClient)
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                throw BrowserError.timeout
            }
            let first = try await group.next() ?? nil
            group.cancelAll()
            return first
        }
        return Self.stringify(result)
    }

    // MARK: waitFor —— 轮询等待就绪/元素出现（web-access waitForLoad 等价物）

    /// 轮询直到条件满足或超时。
    /// - selector 为 nil：等 document.readyState === 'complete'
    /// - selector 非 nil：等该 CSS 选择器能选到元素
    /// 返回是否满足（false = 超时）。
    func waitFor(selector: String?, timeout: TimeInterval = 15, interval: TimeInterval = 0.4) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        let condition: String
        if let selector, !selector.isEmpty {
            condition = "!!document.querySelector(\(Self.jsString(selector)))"
        } else {
            condition = "document.readyState === 'complete'"
        }
        while Date() < deadline {
            if let v = try? await webView.evaluateJavaScript(condition), (v as? Bool) == true {
                return true
            }
            try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
        }
        return false
    }

    // MARK: WKNavigationDelegate

    /// 拦截所有非 http/https 的导航：这些 `xxx://`（bilibili://、weixin:// 等）是想拉起
    /// 外部 App 的 scheme。全部 cancel，把用户留在 App 内浏览器，绝不跳出去。
    ///
    /// 同时在这里设 preferredContentMode：这是 Safari「请求桌面网站」背后的官方 API，
    /// 桌面模式下让 WebKit 用桌面**布局视口**（980pt 宽），而不只是换 UA——
    /// 否则页面按桌面宽度排版却被压进手机窄屏，触摸坐标就和元素对不上。
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 preferences: WKWebpagePreferences,
                 decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        preferences.preferredContentMode = desktopMode ? .desktop : .mobile
        if let scheme = navigationAction.request.url?.scheme?.lowercased(),
           scheme != "http", scheme != "https", scheme != "about" {
            Self.logger.notice("拦截外部 App 跳转：\(scheme, privacy: .public)")
            decisionHandler(.cancel, preferences)
            return
        }
        decisionHandler(.allow, preferences)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        navCommitted = true
        currentURL = webView.url?.absoluteString ?? currentURL
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        currentURL = webView.url?.absoluteString ?? currentURL
        finishNav(nil)
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finishNav(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finishNav(error) }

    // MARK: WKUIDelegate

    /// 处理 target="_blank" 之类要“开新标签页/新窗口”的链接（如 B 站搜索结果的帖子链接）。
    /// WKWebView 默认对这种请求返回 nil → 直接丢弃，表现为“点了没反应”。
    /// 这里把它在**当前 WebView** 里加载（等价于 Safari 单窗口打开），返回 nil 不新建 WebView。
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url {
            webView.load(URLRequest(url: url))
        }
        return nil
    }

    private func finishNav(_ error: Error?) {
        navTimeoutTask?.cancel(); navTimeoutTask = nil
        guard let cont = navContinuation else { return }
        navContinuation = nil
        if let error { cont.resume(throwing: error) } else { cont.resume() }
    }

    // MARK: 工具

    /// 把 JS 返回值转成字符串（对象 JSON 化）。
    static func stringify(_ value: Any?) -> String {
        guard let value else { return "" }
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        if let b = value as? Bool { return b ? "true" : "false" }
        if JSONSerialization.isValidJSONObject(value),
           let d = try? JSONSerialization.data(withJSONObject: value),
           let s = String(data: d, encoding: .utf8) {
            return s
        }
        return String(describing: value)
    }

    /// Swift 字符串 → 安全的 JS 字符串字面量。
    static func jsString(_ s: String) -> String {
        if let d = try? JSONEncoder().encode(s), let str = String(data: d, encoding: .utf8) { return str }
        return "\"\""
    }

    enum BrowserError: Error, LocalizedError {
        case timeout
        case superseded   // 被新的导航取代
        var errorDescription: String? {
            switch self {
            case .timeout: return "浏览器操作超时"
            case .superseded: return "已被新的导航取代"
            }
        }
    }

    // MARK: 引导流程辅助（“了解我”用）

    /// 打开地址并等就绪（load + waitFor 就绪）。失败静默返回。
    func openAndWait(_ urlString: String) async {
        guard let url = URL(string: urlString) else { return }
        lastURL = url
        currentURL = urlString
        try? await load(url)
        _ = await waitFor(selector: nil)
    }

    /// 抓当前页可见正文（去脚本/样式/导航，截断），供画像总结用。
    func dumpVisibleText(limit: Int = 6000) async -> String {
        let js = """
        var c = document.body ? document.body.cloneNode(true) : null;
        if (!c) return "";
        c.querySelectorAll('script,style,noscript,svg,iframe').forEach(function(n){n.remove();});
        var t = (c.innerText || c.textContent || "").replace(/\\n{3,}/g,"\\n\\n").trim();
        return t.slice(0, \(limit));
        """
        return (try? await evalAsync(js)) ?? ""
    }

    /// 滚动到底触发无限滚动加载更多（推荐流用）。返回滚动后的页面高度。
    @discardableResult
    func scrollToBottom() async -> String {
        let js = "window.scrollTo(0, document.body.scrollHeight); return String(document.body.scrollHeight);"
        let h = (try? await evalAsync(js)) ?? ""
        try? await Task.sleep(nanoseconds: 900_000_000)   // 等懒加载渲染
        return h
    }

    /// 等页面内容真正加载就绪：轮询可见文本长度，直到「达到最小长度」且「连续两次不再增长」
    /// （= 异步/懒加载内容已渲染完），或超时。返回最终可见文本长度。
    /// 解决“sleep 固定时间就抓 → 抓到空页/半截”的问题。
    @discardableResult
    func waitForContent(minLength: Int = 200, timeout: TimeInterval = 12) async -> Int {
        let deadline = Date().addingTimeInterval(timeout)
        var lastLen = -1
        var stableCount = 0
        while Date() < deadline {
            let len = await currentTextLength()
            if len >= minLength && len == lastLen {
                stableCount += 1
                if stableCount >= 2 { return len }   // 连续两次不变 = 稳定
            } else {
                stableCount = 0
            }
            lastLen = len
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        return lastLen
    }

    /// 当前页可见文本长度（供就绪判定，不返回全文，省开销）。
    private func currentTextLength() async -> Int {
        let js = "return (document.body ? (document.body.innerText||'').length : 0);"
        let s = (try? await evalAsync(js)) ?? "0"
        return Int(s) ?? 0
    }

    /// 刷新当前页并等就绪（推荐页“下拉刷新换一批”用）。
    func reloadAndWait() async {
        webView.reload()
        _ = await waitFor(selector: nil)
    }

    /// 往匹配 selector 的输入框填值并派发 input/change 事件（响应式框架才认）。
    /// 返回是否填成功（找到了元素）。
    @discardableResult
    func fillInput(selector: String, value: String) async -> Bool {
        let js = """
        var el = document.querySelector(\(Self.jsString(selector)));
        if (!el) return false;
        el.focus();
        el.value = \(Self.jsString(value));
        el.dispatchEvent(new Event('input', {bubbles:true}));
        el.dispatchEvent(new Event('change', {bubbles:true}));
        return true;
        """
        return ((try? await evalAsync(js)) ?? "false") == "true"
    }

    /// 点击匹配 selector 的元素。返回是否点到。
    @discardableResult
    func clickElement(selector: String) async -> Bool {
        let js = """
        var el = document.querySelector(\(Self.jsString(selector)));
        if (!el) return false;
        el.scrollIntoView({block:'center'});
        el.click();
        return true;
        """
        return ((try? await evalAsync(js)) ?? "false") == "true"
    }

    /// 用一组“登录态判定”选择器探测是否已登录（任一命中即视为已登录）。
    func isLoggedIn(anyOf selectors: [String]) async -> Bool {
        for sel in selectors {
            let js = "return !!document.querySelector(\(Self.jsString(sel)));"
            if ((try? await evalAsync(js)) ?? "false") == "true" { return true }
        }
        return false
    }

    /// 读取某域名下是否存在指定名字的 cookie（任一命中即算已登录）。
    /// 比 DOM 选择器稳得多——登录 cookie（B站 SESSDATA、知乎 z_c0 等）几乎不随改版变。
    func hasCookie(named names: [String], domainContains: String) async -> Bool {
        let store = webView.configuration.websiteDataStore.httpCookieStore
        let cookies = await store.allCookies()
        return cookies.contains { c in
            c.domain.contains(domainContains) && names.contains(c.name) && !c.value.isEmpty
        }
    }
}
#endif
