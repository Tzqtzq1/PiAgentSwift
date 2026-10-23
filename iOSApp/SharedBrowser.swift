import Foundation
import OSLog
#if canImport(UIKit)
import UIKit
#endif
#if canImport(WebKit)
import WebKit
#endif
#if canImport(Vision)
import Vision
#endif

/// 浏览器标签（UI 用）。WKWebView 本身放在 SharedBrowser 的私有表里。
struct BrowserTabItem: Identifiable, Equatable {
    let id: String
    var title: String
    var url: String
    var isPopup: Bool
    var openerId: String?
}

/// 共享浏览器内核。
///
/// 多 tab：列表页和新弹出的投递窗各占一个 WKWebView，共享 Cookie。
/// 填表：observe 给可操作元素和滚动容器打 ref，受控 action 执行操作并验证页面变化。
#if canImport(WebKit)
@MainActor
final class SharedBrowser: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    static let shared = SharedBrowser()

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "PiAgent",
        category: "SharedBrowser"
    )

    /// 当前活动 tab 的 WebView（UI / eval 都打在这上面）。
    var webView: WKWebView { views[activeTabId] ?? views.values.first! }

    @Published private(set) var tabItems: [BrowserTabItem] = []
    @Published private(set) var activeTabId: String = ""
    @Published var currentURL: String = ""
    @Published var isLoading: Bool = false
    @Published var lastError: String?
    @Published var desktopMode: Bool = false
    private var lastURL: URL?

    private var views: [String: WKWebView] = [:]
    private var tabCounter = 0
    private static let maxTabs = 8

    private var bossKeyword: String?
    private var bossSearchedAt: Date?
    private static let bossFreshness: TimeInterval = 600

    @discardableResult
    func openBossSearch(url: String, keyword: String) -> Bool {
        let fresh = bossKeyword == keyword
        let recent = (bossSearchedAt.map { Date().timeIntervalSince($0) < Self.bossFreshness }) ?? false
        if fresh && recent { return false }
        bossKeyword = keyword
        bossSearchedAt = Date()
        openSmart(url)
        return true
    }

    private static let mobileUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
    private static let desktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    func toggleDesktopMode() { setDesktopMode(!desktopMode) }

    func setDesktopMode(_ on: Bool) {
        guard on != desktopMode else { return }
        desktopMode = on
        let ua = on ? Self.desktopUA : Self.mobileUA
        for wv in views.values { wv.customUserAgent = ua }
        webView.reloadFromOrigin()
    }

    private var navContinuation: CheckedContinuation<Void, Error>?
    private var navTimeoutTask: Task<Void, Never>?
    private var navCommitted = false
    private weak var loadingWebView: WKWebView?

    private override init() {
        super.init()
        let id = newTabId()
        let wv = Self.makeWebView(configuration: nil)
        views[id] = wv
        tabItems = [BrowserTabItem(id: id, title: "标签", url: "", isPopup: false)]
        activeTabId = id
        attach(wv)
    }

    private func newTabId() -> String {
        tabCounter += 1
        return "t\(tabCounter)"
    }

    private static func makeWebView(configuration: WKWebViewConfiguration?) -> WKWebView {
        let config: WKWebViewConfiguration
        if let configuration {
            config = configuration
        } else {
            config = WKWebViewConfiguration()
            config.websiteDataStore = .default()
            config.defaultWebpagePreferences.allowsContentJavaScript = true
        }
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: config)
        #if DEBUG
        if #available(iOS 16.4, macOS 13.3, *) { wv.isInspectable = true }
        #endif
        return wv
    }

    private func attach(_ wv: WKWebView) {
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.customUserAgent = desktopMode ? Self.desktopUA : Self.mobileUA
    }

    // MARK: - Tabs

    @discardableResult
    func selectTab(_ id: String) -> Bool {
        guard views[id] != nil else { return false }
        activeTabId = id
        syncChrome()
        return true
    }

    @discardableResult
    func closeTab(_ id: String) -> Bool {
        guard tabItems.count > 1, let idx = tabItems.firstIndex(where: { $0.id == id }) else { return false }
        let closing = tabItems[idx]
        tabItems.remove(at: idx)
        let doomed = views.removeValue(forKey: id)
        doomed?.navigationDelegate = nil
        doomed?.uiDelegate = nil
        doomed?.stopLoading()
        if activeTabId == id {
            let fallback = closing.openerId.flatMap { oid in tabItems.contains(where: { $0.id == oid }) ? oid : nil }
                ?? tabItems.last?.id
            if let fallback { _ = selectTab(fallback) }
        }
        return true
    }

    func tabSummaryJSON() -> String {
        let rows: [[String: Any]] = tabItems.map {
            [
                "id": $0.id,
                "title": $0.title,
                "url": $0.url,
                "popup": $0.isPopup,
                "active": $0.id == activeTabId,
            ]
        }
        guard JSONSerialization.isValidJSONObject(rows),
              let data = try? JSONSerialization.data(withJSONObject: rows),
              let s = String(data: data, encoding: .utf8) else { return "[]" }
        return s
    }

    private func addTab(_ wv: WKWebView, isPopup: Bool, openerId: String?) -> String {
        if tabItems.count >= Self.maxTabs {
            if let oldestPopup = tabItems.first(where: { $0.isPopup && $0.id != activeTabId }) {
                _ = closeTab(oldestPopup.id)
            }
        }
        let id = newTabId()
        attach(wv)
        views[id] = wv
        tabItems.append(BrowserTabItem(
            id: id,
            title: isPopup ? "投递" : "标签",
            url: wv.url?.absoluteString ?? "",
            isPopup: isPopup,
            openerId: openerId
        ))
        return id
    }

    private func tabId(of webView: WKWebView) -> String? {
        views.first(where: { $0.value === webView })?.key
    }

    private func refreshTabMeta(_ wv: WKWebView) {
        guard let id = tabId(of: wv), let idx = tabItems.firstIndex(where: { $0.id == id }) else { return }
        let title = wv.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        tabItems[idx].url = wv.url?.absoluteString ?? tabItems[idx].url
        if !title.isEmpty { tabItems[idx].title = title }
        if id == activeTabId {
            currentURL = tabItems[idx].url
        }
    }

    private func syncChrome() {
        currentURL = webView.url?.absoluteString ?? currentURL
        isLoading = webView.isLoading
    }

    // MARK: 导航

    func load(_ url: URL, timeout: TimeInterval = 25) async throws {
        Self.logger.info("load：\(url.absoluteString, privacy: .public)")
        if navContinuation != nil {
            webView.stopLoading()
            finishNav(BrowserError.superseded)
        }
        do {
            try await loadOnce(url, timeout: timeout)
        } catch let e as NSError where e.code == NSURLErrorNetworkConnectionLost || e.code == NSURLErrorNotConnectedToInternet {
            Self.logger.notice("load 遇到 \(e.code)，重试一次")
            try await Task.sleep(nanoseconds: 400_000_000)
            try await loadOnce(url, timeout: timeout)
        }
    }

    private func loadOnce(_ url: URL, timeout: TimeInterval) async throws {
        isLoading = true
        defer { isLoading = false }
        navCommitted = false
        loadingWebView = webView
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            navContinuation = cont
            navTimeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                if self?.navCommitted == true { self?.finishNav(nil) }
                else { self?.finishNav(BrowserError.timeout) }
            }
            webView.load(URLRequest(url: url))
        }
    }

    func openSmart(_ input: String) {
        let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return }
        let url: URL?
        if Self.looksLikeURL(s) {
            url = URL(string: s.contains("://") ? s : "https://\(s)")
        } else {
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

    func retryLast() {
        guard let url = lastURL else { return }
        Task {
            do { lastError = nil; try await load(url) }
            catch { lastError = error.localizedDescription }
        }
    }

    static func looksLikeURL(_ s: String) -> Bool {
        if s.hasPrefix("http://") || s.hasPrefix("https://") { return true }
        if s.contains(" ") { return false }
        if let dot = s.firstIndex(of: "."), s.index(after: dot) != s.endIndex { return true }
        return false
    }

    func goBack() { if webView.canGoBack { webView.goBack() } }
    func goForward() { if webView.canGoForward { webView.goForward() } }
    func reload() { webView.reload() }
    var canGoBack: Bool { webView.canGoBack }
    var canGoForward: Bool { webView.canGoForward }

    // MARK: eval / wait

    func evalAsync(_ js: String, timeout: TimeInterval = 20) async throws -> String {
        let wrapped = "\(js)"
        let target = webView
        let result = try await withThrowingTaskGroup(of: Any?.self) { group -> Any? in
            group.addTask { @MainActor in
                try await target.callAsyncJavaScript(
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

    func waitFor(selector: String?, timeout: TimeInterval = 15, interval: TimeInterval = 0.4) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        let condition: String
        if let selector, !selector.isEmpty {
            condition = "!!document.querySelector(\(Self.jsString(selector)))"
        } else {
            condition = "document.readyState === 'complete'"
        }
        let target = webView
        while Date() < deadline {
            if let v = try? await target.evaluateJavaScript(condition), (v as? Bool) == true {
                return true
            }
            try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
        }
        return false
    }

    // MARK: observe / action / fill_form（对标 browser computer-use）

    /// 抽出当前页的可操作元素、方框、弹层与滚动容器。
    func observePage() async throws -> String {
        try await evalAsync(Self.observeJS)
    }

    /// 旧工具兼容：返回的 JSON 仍然包含 fields。
    func snapshotForms() async throws -> String {
        try await observePage()
    }

    /// 执行一个受控浏览器动作，不允许点击提交/投递类按钮。
    func performAction(actionJSON: String) async throws -> String {
        let js = """
        const command = \(actionJSON);
        \(Self.actionJS)
        """
        return try await evalAsync(js)
    }

    /// 端侧视觉观察：WKWebView 截图只在设备上做 OCR/矩形检测，不把原图传给模型。
    func visualObserve() async throws -> String {
        #if canImport(Vision)
        _ = try await observePage() // 先为 DOM 元素绑定 eN，便于视觉点位反查。
        let config = WKSnapshotConfiguration()
        config.rect = webView.bounds
        let image: UIImage = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<UIImage, Error>) in
            webView.takeSnapshot(with: config) { image, error in
                if let error { continuation.resume(throwing: error) }
                else if let image { continuation.resume(returning: image) }
                else { continuation.resume(throwing: BrowserError.snapshotFailed) }
            }
        }
        guard let cgImage = image.cgImage else { throw BrowserError.snapshotFailed }
        let width = CGFloat(cgImage.width) / image.scale
        let height = CGFloat(cgImage.height) / image.scale
        let visualJSON: String = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let textRequest = VNRecognizeTextRequest()
                    textRequest.recognitionLevel = .fast
                    textRequest.usesLanguageCorrection = false
                    textRequest.recognitionLanguages = ["zh-Hans", "en-US"]

                    let rectangleRequest = VNDetectRectanglesRequest()
                    rectangleRequest.maximumObservations = 40
                    rectangleRequest.minimumConfidence = 0.6
                    rectangleRequest.minimumAspectRatio = 0.05

                    let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                    try handler.perform([textRequest, rectangleRequest])

                    func redacted(_ text: String) -> String {
                        var value = text
                        let patterns = [
                            #"[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}"#,
                            #"(?<!\d)1[3-9]\d{9}(?!\d)"#,
                            #"(?<!\d)\d{17}[0-9Xx](?!\d)"#,
                        ]
                        for pattern in patterns {
                            value = value.replacingOccurrences(of: pattern, with: "<redacted>", options: [.regularExpression, .caseInsensitive])
                        }
                        return value
                    }
                    func box(_ normalized: CGRect) -> [String: Int] {
                        [
                            "x": Int(normalized.minX * width),
                            "y": Int((1 - normalized.maxY) * height),
                            "width": Int(normalized.width * width),
                            "height": Int(normalized.height * height),
                        ]
                    }
                    let texts: [[String: Any]] = (textRequest.results ?? []).prefix(100).compactMap { item in
                        guard let candidate = item.topCandidates(1).first else { return nil }
                        return ["text": redacted(candidate.string), "confidence": Double(candidate.confidence), "bbox": box(item.boundingBox)]
                    }
                    let rectangles: [[String: Any]] = (rectangleRequest.results ?? []).prefix(40).map { item in
                        ["confidence": Double(item.confidence), "bbox": box(item.boundingBox)]
                    }
                    let payload: [String: Any] = [
                        "viewport": ["width": Int(width), "height": Int(height)],
                        "ocr": texts,
                        "rectangles": rectangles,
                        "privacy": "raw screenshot stayed on device; only OCR text and boxes are returned",
                    ]
                    let data = try JSONSerialization.data(withJSONObject: payload)
                    continuation.resume(returning: String(data: data, encoding: .utf8) ?? "{}")
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        let bindJS = """
        const visual = \(visualJSON);
        for (const group of [visual.ocr || [], visual.rectangles || []]) {
          for (const item of group) {
            const b=item.bbox||{}, x=b.x+b.width/2, y=b.y+b.height/2;
            const el=document.elementFromPoint(x,y);
            if(el){ item.domRef=el.closest('[data-pi-ref]')?.getAttribute('data-pi-ref')||null; }
          }
        }
        return JSON.stringify(visual);
        """
        return try await evalAsync(bindJS)
        #else
        throw BrowserError.visionUnavailable
        #endif
    }

    /// 按 snapshot 的 eN / CSS / label 一次填多个字段。
    func fillForm(fieldsJSON: String) async throws -> String {
        let js = """
        const fields = \(fieldsJSON);
        \(Self.fillFormJS)
        """
        return try await evalAsync(js)
    }

    /// 点完「投递」后：等新 popup tab 或当前页出现弹层。
    func waitForApplySurface(timeout: TimeInterval = 8) async -> String {
        let deadline = Date().addingTimeInterval(timeout)
        let origin = activeTabId
        while Date() < deadline {
            if let popup = tabItems.last(where: { $0.isPopup && $0.id != origin }) {
                _ = selectTab(popup.id)
                _ = await waitFor(selector: nil, timeout: 4)
                return "popup:\(popup.id)"
            }
            if let hit = try? await evalAsync(Self.dialogPresentJS), hit == "true" {
                return "modal"
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return "none"
    }

    // MARK: WKNavigationDelegate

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
        if webView === loadingWebView { navCommitted = true }
        refreshTabMeta(webView)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        refreshTabMeta(webView)
        if webView === loadingWebView { finishNav(nil) }
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        refreshTabMeta(webView)
        if webView === loadingWebView { finishNav(error) }
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if webView === loadingWebView { finishNav(error) }
    }

    // MARK: WKUIDelegate — 新窗口变成新 tab，不覆盖列表页

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        let opener = tabId(of: webView)
        let popup = WKWebView(frame: webView.bounds, configuration: configuration)
        #if DEBUG
        if #available(iOS 16.4, macOS 13.3, *) { popup.isInspectable = true }
        #endif
        let id = addTab(popup, isPopup: true, openerId: opener)
        _ = selectTab(id)
        if let url = navigationAction.request.url,
           url.absoluteString != "about:blank",
           url.scheme == "http" || url.scheme == "https" {
            popup.load(URLRequest(url: url))
        }
        Self.logger.info("新窗口 → tab \(id, privacy: .public)")
        return popup
    }

    private func finishNav(_ error: Error?) {
        navTimeoutTask?.cancel(); navTimeoutTask = nil
        loadingWebView = nil
        guard let cont = navContinuation else { return }
        navContinuation = nil
        if let error { cont.resume(throwing: error) } else { cont.resume() }
    }

    // MARK: 工具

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

    static func jsString(_ s: String) -> String {
        if let d = try? JSONEncoder().encode(s), let str = String(data: d, encoding: .utf8) { return str }
        return "\"\""
    }

    enum BrowserError: Error, LocalizedError {
        case timeout
        case superseded
        case snapshotFailed
        case visionUnavailable
        var errorDescription: String? {
            switch self {
            case .timeout: return "浏览器操作超时"
            case .superseded: return "已被新的导航取代"
            case .snapshotFailed: return "浏览器截图失败"
            case .visionUnavailable: return "当前设备不支持端侧视觉识别"
            }
        }
    }

    // MARK: 引导流程辅助

    func openAndWait(_ urlString: String) async {
        guard let url = URL(string: urlString) else { return }
        lastURL = url
        currentURL = urlString
        try? await load(url)
        _ = await waitFor(selector: nil)
    }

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

    @discardableResult
    func scrollToBottom() async -> String {
        let js = "window.scrollTo(0, document.body.scrollHeight); return String(document.body.scrollHeight);"
        let h = (try? await evalAsync(js)) ?? ""
        try? await Task.sleep(nanoseconds: 900_000_000)
        return h
    }

    @discardableResult
    func waitForContent(minLength: Int = 200, timeout: TimeInterval = 12) async -> Int {
        let deadline = Date().addingTimeInterval(timeout)
        var lastLen = -1
        var stableCount = 0
        while Date() < deadline {
            let len = await currentTextLength()
            if len >= minLength && len == lastLen {
                stableCount += 1
                if stableCount >= 2 { return len }
            } else {
                stableCount = 0
            }
            lastLen = len
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        return lastLen
    }

    private func currentTextLength() async -> Int {
        let js = "return (document.body ? (document.body.innerText||'').length : 0);"
        let s = (try? await evalAsync(js)) ?? "0"
        return Int(s) ?? 0
    }

    func reloadAndWait() async {
        webView.reload()
        _ = await waitFor(selector: nil)
    }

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

    func isLoggedIn(anyOf selectors: [String]) async -> Bool {
        for sel in selectors {
            let js = "return !!document.querySelector(\(Self.jsString(sel)));"
            if ((try? await evalAsync(js)) ?? "false") == "true" { return true }
        }
        return false
    }

    func hasCookie(named names: [String], domainContains: String) async -> Bool {
        let store = webView.configuration.websiteDataStore.httpCookieStore
        let cookies = await store.allCookies()
        return cookies.contains { c in
            c.domain.contains(domainContains) && names.contains(c.name) && !c.value.isEmpty
        }
    }

    // MARK: 注入用 JS

    private static let dialogPresentJS = """
    return (function(){
      function vis(el){
        if(!el) return false;
        var r=el.getBoundingClientRect();
        if(r.width<8||r.height<8) return false;
        var s=getComputedStyle(el);
        return s.display!=='none' && s.visibility!=='hidden' && Number(s.opacity)!==0;
      }
      var sels=['dialog[open]','[role="dialog"]','[aria-modal="true"]'];
      for(var i=0;i<sels.length;i++){
        var nodes=document.querySelectorAll(sels[i]);
        for(var j=0;j<nodes.length;j++){ if(vis(nodes[j])) return true; }
      }
      return false;
    })();
    """

    private static let observeJS = #"""
    return (function(){
      var interactiveSelector = [
        'input','textarea','select','button','a[href]','[contenteditable="true"]',
        '[role="button"]','[role="link"]','[role="combobox"]','[role="checkbox"]',
        '[role="radio"]','[role="option"]','[role="menuitem"]','[tabindex]:not([tabindex="-1"])'
      ].join(',');
      function rect(el){
        var r=el.getBoundingClientRect();
        return {x:Math.round(r.x),y:Math.round(r.y),width:Math.round(r.width),height:Math.round(r.height)};
      }
      function rendered(el){
        if(!el) return false;
        var r=el.getBoundingClientRect(), s=getComputedStyle(el);
        return r.width>=2 && r.height>=2 && s.display!=='none' && s.visibility!=='hidden' && Number(s.opacity)!==0;
      }
      function inViewport(el){
        var r=el.getBoundingClientRect();
        return r.bottom>0 && r.right>0 && r.top<innerHeight && r.left<innerWidth;
      }
      function text(el){
        return ((el.innerText||el.textContent||'')+'').replace(/\s+/g,' ').trim().slice(0,120);
      }
      function labelFor(el){
        var aria=el.getAttribute('aria-label')||el.getAttribute('aria-labelledby');
        if(aria){
          if(el.getAttribute('aria-labelledby')){
            var labelled=[].slice.call(document.querySelectorAll(String(aria).split(/\s+/).map(function(id){return '#'+CSS.escape(id);}).join(',')))
              .map(text).filter(Boolean).join(' ');
            if(labelled) return labelled;
          }
          return String(aria).trim();
        }
        if(el.id){
          var l=document.querySelector('label[for="'+String(el.id).replace(/"/g,'')+'"]');
          if(l) return text(l);
        }
        var wrap=el.closest('label');
        if(wrap) return text(wrap);
        var p=el.getAttribute('placeholder')||el.getAttribute('title')||'';
        if(p) return p.trim();
        var prev=el.previousElementSibling;
        if(prev && text(prev)) return text(prev).slice(0,80);
        return (el.getAttribute('name')||el.id||text(el)).trim();
      }
      function contextFor(el){
        var fieldset=el.closest('fieldset');
        if(fieldset){ var legend=fieldset.querySelector('legend'); if(legend && text(legend)) return text(legend); }
        var section=el.closest('section,[role="group"],.form-item,.form-group');
        if(section){
          var heading=section.querySelector('h1,h2,h3,h4,h5,h6,legend,.title,.label');
          if(heading && heading!==el && text(heading)) return text(heading).slice(0,100);
        }
        return '';
      }
      function z(el){ var n=Number(getComputedStyle(el).zIndex); return Number.isFinite(n)?n:0; }
      function findSurface(){
        var sels=['dialog[open]','[role="dialog"]','[aria-modal="true"]','.ant-modal','.ant-drawer-content','.el-dialog','.semi-modal'];
        var found=[];
        sels.forEach(function(sel){ document.querySelectorAll(sel).forEach(function(n){if(rendered(n)) found.push(n);}); });
        if(!found.length){
          [].slice.call(document.querySelectorAll('div')).slice(0,400).forEach(function(el){
            var s=getComputedStyle(el), r=el.getBoundingClientRect();
            if((s.position==='fixed'||s.position==='absolute') && rendered(el) && r.width>=240 && r.height>=160 && el.querySelectorAll(interactiveSelector).length>=2) found.push(el);
          });
        }
        found.sort(function(a,b){ return z(a)-z(b); });
        return found.length?found[found.length-1]:null;
      }
      function overlayRoots(){
        var sels=['[role="listbox"]','[role="menu"]','.ant-select-dropdown','.el-select-dropdown','.semi-select-option-list','.dropdown-menu'];
        var out=[];
        sels.forEach(function(sel){ document.querySelectorAll(sel).forEach(function(n){if(rendered(n)) out.push(n);}); });
        return out;
      }
      function roleFor(el){
        var explicit=(el.getAttribute('role')||'').toLowerCase();
        if(explicit) return explicit;
        var tag=el.tagName.toLowerCase(), t=(el.getAttribute('type')||'').toLowerCase();
        if(tag==='textarea'||el.isContentEditable) return 'textbox';
        if(tag==='select') return 'combobox';
        if(tag==='button'||['button','submit','reset'].indexOf(t)>=0) return 'button';
        if(tag==='a') return 'link';
        if(t==='checkbox'||t==='radio') return t;
        if(tag==='input') return 'textbox';
        return 'interactive';
      }
      function fieldType(el,role){
        var tag=el.tagName.toLowerCase(), t=(el.getAttribute('type')||'').toLowerCase();
        if(role==='checkbox'||role==='radio') return role;
        if(role==='combobox'||tag==='select') return 'combobox';
        if(t==='file') return 'file';
        if(role==='textbox'||tag==='input'||tag==='textarea'||el.isContentEditable) return 'textbox';
        return null;
      }
      function occluded(el){
        if(!inViewport(el)) return false;
        var r=el.getBoundingClientRect(), x=Math.max(0,Math.min(innerWidth-1,r.left+r.width/2)), y=Math.max(0,Math.min(innerHeight-1,r.top+r.height/2));
        var hit=document.elementFromPoint(x,y);
        return !!hit && hit!==el && !el.contains(hit) && !hit.contains(el);
      }
      document.querySelectorAll('[data-pi-ref],[data-pi-scroll-ref]').forEach(function(n){
        n.removeAttribute('data-pi-ref'); n.removeAttribute('data-pi-scroll-ref');
      });
      var surface=findSurface(), roots=surface?[surface]:[document];
      overlayRoots().forEach(function(root){if(roots.indexOf(root)<0) roots.push(root);});
      var nodes=[], seen=new Set();
      roots.forEach(function(root){
        if(root!==document && root.matches && root.matches(interactiveSelector) && !seen.has(root)){seen.add(root);nodes.push(root);}
        root.querySelectorAll(interactiveSelector).forEach(function(el){if(!seen.has(el)){seen.add(el);nodes.push(el);}});
      });
      function viewportDistance(el){
        var r=el.getBoundingClientRect();
        if(r.bottom<0) return -r.bottom;
        if(r.top>innerHeight) return r.top-innerHeight;
        return 0;
      }
      nodes.sort(function(a,b){return viewportDistance(a)-viewportDistance(b);});
      var scrolls=[], scrollMap=new Map(), scrollIndex=1;
      function registerScroll(el){
        if(!el || el===document.body || el===document.documentElement) return 'viewport';
        if(scrollMap.has(el)) return scrollMap.get(el);
        var ref='s'+scrollIndex++, r=rect(el);
        el.setAttribute('data-pi-scroll-ref',ref); scrollMap.set(el,ref);
        scrolls.push({ref:ref,bbox:r,scrollTop:Math.round(el.scrollTop),scrollHeight:Math.round(el.scrollHeight),clientHeight:Math.round(el.clientHeight),canScrollUp:el.scrollTop>1,canScrollDown:el.scrollTop+el.clientHeight<el.scrollHeight-1});
        return ref;
      }
      function scrollParent(el){
        for(var p=el.parentElement;p&&p!==document.body;p=p.parentElement){
          var s=getComputedStyle(p), oy=s.overflowY;
          if((oy==='auto'||oy==='scroll'||oy==='overlay') && p.scrollHeight>p.clientHeight+4) return registerScroll(p);
        }
        return 'viewport';
      }
      roots.forEach(function(root){
        var candidates=root===document?document.querySelectorAll('body *'):root.querySelectorAll('*');
        [].slice.call(candidates).slice(0,800).forEach(function(el){
          var s=getComputedStyle(el);
          if((s.overflowY==='auto'||s.overflowY==='scroll'||s.overflowY==='overlay') && el.scrollHeight>el.clientHeight+4 && rendered(el)) registerScroll(el);
        });
      });
      var elements=[], fields=[], elementIndex=1;
      nodes.slice(0,180).forEach(function(el){
        var inputType=(el.getAttribute('type')||'').toLowerCase();
        if(inputType==='hidden'||!rendered(el)) return;
        var ref='e'+elementIndex++, role=roleFor(el), kind=fieldType(el,role), tag=el.tagName.toLowerCase();
        el.setAttribute('data-pi-ref',ref);
        var item={ref:ref,role:role,tag:tag,type:kind||role,label:labelFor(el).slice(0,100),text:text(el),context:contextFor(el),name:el.getAttribute('name')||'',id:el.id||'',placeholder:el.getAttribute('placeholder')||'',required:!!(el.required||el.getAttribute('aria-required')==='true'),disabled:!!(el.disabled||el.getAttribute('aria-disabled')==='true'),readOnly:!!el.readOnly,value:tag==='select'?(el.value||''):((el.value||el.innerText||'')+'').slice(0,120),bbox:rect(el),inViewport:inViewport(el),occluded:occluded(el),scrollRef:scrollParent(el)};
        if(tag==='select') item.options=[].slice.call(el.options).slice(0,40).map(function(o){return {text:(o.text||'').trim(),value:o.value,selected:o.selected};});
        elements.push(item);
        if(kind) fields.push(item);
      });
      var doc=document.scrollingElement||document.documentElement;
      scrolls.unshift({ref:'viewport',bbox:{x:0,y:0,width:innerWidth,height:innerHeight},scrollTop:Math.round(scrollY||doc.scrollTop||0),scrollHeight:Math.round(doc.scrollHeight),clientHeight:Math.round(innerHeight),canScrollUp:(scrollY||doc.scrollTop||0)>1,canScrollDown:(scrollY||doc.scrollTop||0)+innerHeight<doc.scrollHeight-1});
      var stateSeed=[location.href,surface?'modal':'page',elements.map(function(e){return [e.role,e.label,e.text,e.value,e.inViewport].join(':');}).join('|'),scrolls.map(function(s){return s.ref+':'+s.scrollTop;}).join('|')].join('||');
      var hash=0; for(var i=0;i<stateSeed.length;i++) hash=((hash<<5)-hash+stateSeed.charCodeAt(i))|0;
      return JSON.stringify({url:location.href,title:document.title,surface:surface?'modal':'page',viewport:{width:innerWidth,height:innerHeight,deviceScaleFactor:devicePixelRatio||1},stateId:String(hash),scrollContainers:scrolls,elements:elements.slice(0,120),fields:fields.slice(0,80)});
    })();
    """#

    private static let actionJS = #"""
    return await (async function(){
      function resolve(ref){
        if(!ref) return null;
        var value=String(ref).trim();
        var hit=document.querySelector('[data-pi-ref="'+value.replace(/"/g,'')+'"]');
        if(hit) return hit;
        try { return document.querySelector(value); } catch(e) { return null; }
      }
      function nativeSet(el,value){
        el.focus();
        if(el.isContentEditable){ el.innerText=value; el.dispatchEvent(new InputEvent('input',{bubbles:true,data:value,inputType:'insertText'})); return; }
        var proto=el.tagName==='TEXTAREA'?HTMLTextAreaElement.prototype:HTMLInputElement.prototype;
        var desc=Object.getOwnPropertyDescriptor(proto,'value');
        if(desc&&desc.set) desc.set.call(el,value); else el.value=value;
        el.dispatchEvent(new InputEvent('input',{bubbles:true,data:value,inputType:'insertText'}));
        el.dispatchEvent(new Event('change',{bubbles:true}));
      }
      function fingerprint(){
        var controls=[].slice.call(document.querySelectorAll('input,textarea,select,[contenteditable="true"]')).slice(0,100).map(function(el){return (el.value||el.innerText||'')+':'+!!el.checked;}).join('|');
        var dialogs=document.querySelectorAll('dialog[open],[role="dialog"],[aria-modal="true"],[role="listbox"],[role="menu"]').length;
        return [location.href,document.title,document.body?document.body.innerText.slice(-1000):'',controls,dialogs,Math.round(scrollY)].join('||');
      }
      var before=fingerprint(), action=String(command.action||'').toLowerCase(), target=command.target||command.ref||'', el=resolve(target), result={ok:false,action:action,target:target};
      if(action==='click_point'){
        var x=Number(command.x), y=Number(command.y);
        if(!Number.isFinite(x)||!Number.isFinite(y)||x<0||y<0||x>innerWidth||y>innerHeight) result.error='INVALID_POINT';
        else {
          el=document.elementFromPoint(x,y);
          if(el) el=el.closest('button,a[href],input,textarea,select,[role="button"],[role="option"],[role="checkbox"],[role="radio"],[tabindex]')||el;
          if(!el) result.error='NOT_FOUND';
          else {
            var pointText=((el.innerText||el.value||el.getAttribute('aria-label')||'')+'').replace(/\s+/g,' ').trim();
            if(/(提交|投递|立即申请|发送申请|确认投递|^submit$|^apply( now)?$|send application)/i.test(pointText)) result.error='BLOCKED_RISKY_ACTION';
            else { el.focus(); el.click(); result.ok=true; result.domRef=el.getAttribute('data-pi-ref')||el.closest('[data-pi-ref]')?.getAttribute('data-pi-ref')||null; }
          }
        }
      } else if(action==='click'){
        if(!el) result.error='NOT_FOUND';
        else if(el.disabled||el.getAttribute('aria-disabled')==='true') result.error='DISABLED';
        else {
          var risky=((el.innerText||el.value||el.getAttribute('aria-label')||'')+'').replace(/\s+/g,' ').trim();
          if(/(提交|投递|立即申请|发送申请|确认投递|^submit$|^apply( now)?$|send application)/i.test(risky)) result.error='BLOCKED_RISKY_ACTION';
          else { el.scrollIntoView({block:'center',inline:'nearest'}); el.focus(); el.click(); result.ok=true; }
        }
      } else if(action==='type'){
        if(!el) result.error='NOT_FOUND';
        else { el.scrollIntoView({block:'center',inline:'nearest'}); nativeSet(el,String(command.value==null?'':command.value)); result.ok=true; result.actual=(el.value||el.innerText||'').slice(0,160); }
      } else if(action==='select'){
        if(!el) result.error='NOT_FOUND';
        else if(el.tagName==='SELECT'){
          var wanted=String(command.value==null?'':command.value), options=[].slice.call(el.options);
          var option=options.find(function(o){return o.value===wanted||(o.text||'').trim()===wanted;})||options.find(function(o){return (o.text||'').indexOf(wanted)>=0;});
          if(!option) result.error='NO_OPTION';
          else { el.value=option.value; el.dispatchEvent(new Event('input',{bubbles:true})); el.dispatchEvent(new Event('change',{bubbles:true})); result.ok=true; result.actual=(option.text||'').trim(); }
        } else { el.scrollIntoView({block:'center',inline:'nearest'}); el.click(); result.ok=true; result.needsObserve=true; }
      } else if(action==='scroll'){
        var scroller=target&&target!=='viewport'?document.querySelector('[data-pi-scroll-ref="'+String(target).replace(/"/g,'')+'"]'):null;
        var dir=String(command.direction||'down').toLowerCase(), sign=dir==='up'?-1:1, amount=Number(command.amount||0.7);
        if(!Number.isFinite(amount)) amount=0.7; amount=Math.max(0.1,Math.min(1.5,amount));
        if(scroller){ var old=scroller.scrollTop; scroller.scrollBy({top:sign*scroller.clientHeight*amount,left:0,behavior:'auto'}); result.ok=true; result.beforeScroll=Math.round(old); result.afterScroll=Math.round(scroller.scrollTop); result.atBoundary=Math.abs(scroller.scrollTop-old)<2; }
        else { var oldY=scrollY; window.scrollBy({top:sign*innerHeight*amount,left:0,behavior:'auto'}); result.ok=true; result.beforeScroll=Math.round(oldY); result.afterScroll=Math.round(scrollY); result.atBoundary=Math.abs(scrollY-oldY)<2; }
      } else if(action==='focus'){
        if(!el) result.error='NOT_FOUND'; else { el.scrollIntoView({block:'center',inline:'nearest'}); el.focus(); result.ok=true; }
      } else result.error='UNKNOWN_ACTION';
      await new Promise(function(done){setTimeout(done,300);});
      var after=fingerprint(); result.changed=before!==after; result.url=location.href;
      return JSON.stringify(result);
    })();
    """#

    private static let fillFormJS = #"""
    function vis(el){
      if(!el) return false;
      var r=el.getBoundingClientRect();
      if(r.width<1||r.height<1) return false;
      var s=getComputedStyle(el);
      return s.display!=='none' && s.visibility!=='hidden';
    }
    function resolve(target){
      if(!target) return null;
      var t=String(target).trim();
      var byRef=document.querySelector('[data-pi-ref="'+t+'"]');
      if(byRef) return byRef;
      try { var css=document.querySelector(t); if(css && vis(css)) return css; } catch(e) {}
      var byId=document.getElementById(t); if(byId && vis(byId)) return byId;
      var byName=document.querySelector('[name="'+t.replace(/"/g,'')+'"]');
      if(byName && vis(byName)) return byName;
      var low=t.toLowerCase();
      var nodes=document.querySelectorAll('input,textarea,select,[contenteditable="true"]');
      for(var i=0;i<nodes.length;i++){
        var el=nodes[i];
        if(!vis(el)) continue;
        var lab=(el.getAttribute('aria-label')||el.getAttribute('placeholder')||el.name||el.id||'').toLowerCase();
        if(el.id){
          var l=document.querySelector('label[for="'+el.id+'"]');
          if(l) lab += ' '+(l.innerText||'').toLowerCase();
        }
        var wrap=el.closest('label');
        if(wrap) lab += ' '+(wrap.innerText||'').toLowerCase();
        if(lab.indexOf(low)>=0) return el;
      }
      return null;
    }
    function setNative(el, value){
      el.focus();
      if(el.isContentEditable){
        el.innerText=value;
        el.dispatchEvent(new Event('input',{bubbles:true}));
        return;
      }
      var proto = el.tagName==='TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
      var desc = Object.getOwnPropertyDescriptor(proto, 'value');
      if(desc && desc.set) desc.set.call(el, value); else el.value = value;
      el.dispatchEvent(new InputEvent('input',{bubbles:true, data:value, inputType:'insertText'}));
      el.dispatchEvent(new Event('change',{bubbles:true}));
    }
    function fillOne(field){
      var el=resolve(field.target || field.ref);
      if(!el) return {target: field.target||field.ref, ok:false, error:'NOT_FOUND'};
      var kind=(field.type||'').toLowerCase();
      var value=field.value==null?'':String(field.value);
      var t=(el.getAttribute('type')||'').toLowerCase();
      if(kind==='checkbox' || t==='checkbox'){
        var on = value==='true'||value==='1'||value==='yes'||value==='on';
        if(el.checked!==on) el.click();
        return {target: field.target||field.ref, ok:true};
      }
      if(kind==='radio' || t==='radio'){
        if(!el.checked) el.click();
        return {target: field.target||field.ref, ok:true};
      }
      if(el.tagName==='SELECT'){
        var opts=[].slice.call(el.options);
        var hit=opts.find(function(o){ return (o.text||'').trim()===value || o.value===value; });
        if(!hit) hit=opts.find(function(o){ return (o.text||'').indexOf(value)>=0; });
        if(!hit) return {target: field.target||field.ref, ok:false, error:'NO_OPTION'};
        el.value=hit.value;
        el.dispatchEvent(new Event('input',{bubbles:true}));
        el.dispatchEvent(new Event('change',{bubbles:true}));
        return {target: field.target||field.ref, ok:true};
      }
      el.scrollIntoView({block:'center'});
      setNative(el, value);
      return {target: field.target||field.ref, ok:true};
    }
    if(!Array.isArray(fields)) return JSON.stringify({ok:false, error:'fields 不是数组'});
    var results=fields.map(fillOne);
    return JSON.stringify({ok:true, filled: results.filter(function(r){return r.ok;}).length, total: results.length, results: results});
    """#
}
#endif
