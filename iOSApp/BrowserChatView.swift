import SwiftUI
#if canImport(WebKit)
import WebKit
#endif

/// 浏览器 + 悬浮卡通 agent 精灵（苹果设计风格）。
///
/// 整屏是浏览器；右下角一个卡通 agent 悬浮球——点它弹出输入框问问题，
/// agent 的回复以文字气泡浮现在悬浮球上方（只显示最新一条，流式更新）。
/// 复用同一个 AgentViewModel → 你说“打开知乎”它就在上面浏览器操作。
#if canImport(WebKit)
struct BrowserChatView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var vm: AgentViewModel
    @ObservedObject private var browser = SharedBrowser.shared

    @State private var addressText = ""
    @State private var showInput = false
    @State private var draft = ""
    @State private var dismissedReply: String?   // 被手动关掉的那条回复
    @State private var orbPulse = false           // 精灵球待机脉冲
    @FocusState private var inputFocused: Bool

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            // 底层：浏览器
            VStack(spacing: 0) {
                addressBar
                if browser.tabItems.count > 1 { tabStrip }
                Divider()
                if let err = browser.lastError { errorBar(err) }
                WebViewContainer(webView: browser.webView)
            }

            // 悬浮层：回复气泡 + 卡通 agent 精灵
            VStack(alignment: .trailing, spacing: 10) {
                if let reply = latestReply, !reply.isEmpty, reply != dismissedReply {
                    replyBubble(reply)
                }
                agentOrb
            }
            .padding(.trailing, 16)
            .padding(.bottom, 28)

            // 输入弹层
            if showInput { inputOverlay }
        }
        .onAppear {
            addressText = browser.currentURL
            // 告诉 agent：现在处于浏览器模式，它看到的就是用户屏幕上这个页面
            vm.extraContext = Self.browserContext(browser)
            // 若有待自动发送的指令（如从“发现·Boss”进来），页面就绪后自动发给 agent
            if let auto = vm.pendingAutoPrompt {
                vm.pendingAutoPrompt = nil
                Task {
                    // 等页面加载得差不多再发，让 agent 读到的是已渲染的职位列表
                    _ = await browser.waitFor(selector: nil)
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    vm.input = auto
                    vm.send()
                }
            }
        }
        .onDisappear { vm.extraContext = "" }
        .onChange(of: browser.currentURL) { newValue in addressText = newValue }
        .onChange(of: browser.activeTabId) { _ in
            addressText = browser.currentURL
            vm.extraContext = Self.browserContext(browser)
        }
    }

    private static func browserContext(_ browser: SharedBrowser) -> String {
        """

        【浏览器模式】用户正在内嵌浏览器里。当前标签 \(browser.activeTabId) 地址：\(browser.currentURL)
        标签：\(browser.tabSummaryJSON())
        点投递若弹出新窗口，会自动变成 popup 标签，用 browser_tabs wait_popup / switch，不要在列表页 load。
        填申请表：browser_plan_career_form → 批量填普通字段 → browser_observe 验证；自绘控件用 browser_action 单步操作。禁止点提交。
        """
    }

    /// 最新一条 agent 回复（最后一个 assistant 气泡）。
    private var latestReply: String? {
        vm.bubbles.last(where: { $0.role == .assistant })?.text
    }

    // MARK: 浏览器地址栏

    private var addressBar: some View {
        HStack(spacing: 8) {
            Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
            Button { browser.goBack() } label: { Image(systemName: "chevron.left") }.disabled(!browser.canGoBack)
            TextField("搜索或输入网址", text: $addressText)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                .keyboardType(.webSearch).submitLabel(.go)
                .onSubmit { browser.openSmart(addressText) }
            if browser.isLoading { ProgressView() }
            else { Button { browser.reload() } label: { Image(systemName: "arrow.clockwise") } }
            Button {
                guard !vm.isRunning else { return }
                vm.input = AgentViewModel.applyCurrentPagePrompt
                vm.send()
            } label: {
                Image(systemName: "square.and.pencil")
            }
            .disabled(vm.isRunning)
            .accessibilityLabel("按求职档案填写当前页")
            // 桌面/移动模式切换（对标 Safari 的“请求桌面网站”）
            Button { browser.toggleDesktopMode() } label: {
                Image(systemName: browser.desktopMode ? "desktopcomputer" : "iphone")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
    }

    private var tabStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(browser.tabItems) { tab in
                    HStack(spacing: 4) {
                        Button {
                            _ = browser.selectTab(tab.id)
                        } label: {
                            Text(tabTitle(tab))
                                .font(.caption.weight(tab.id == browser.activeTabId ? .semibold : .regular))
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        if browser.tabItems.count > 1 {
                            Button {
                                _ = browser.closeTab(tab.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        tab.id == browser.activeTabId
                            ? Theme.primary.opacity(0.16)
                            : Color(.systemGray6)
                    )
                    .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
        }
    }

    private func tabTitle(_ tab: BrowserTabItem) -> String {
        let raw = tab.title.isEmpty ? (tab.isPopup ? "投递" : "标签") : tab.title
        return String(raw.prefix(12))
    }

    private func errorBar(_ err: String) -> some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text("加载失败：\(err)").font(.footnote).lineLimit(2)
            Spacer()
            Button("重试") { browser.retryLast() }
        }
        .padding(8).background(Color(.systemGray6))
    }

    // MARK: 卡通 agent 精灵

    private var agentOrb: some View {
        Button {
            showInput = true
            inputFocused = true
        } label: {
            ZStack {
                // 外层光晕（待机时脉动放大+淡出，科技呼吸感）
                Circle()
                    .fill(Theme.primary.opacity(0.35))
                    .frame(width: 60, height: 60)
                    .scaleEffect(orbPulse ? 1.6 : 1.0)
                    .opacity(orbPulse ? 0 : 0.6)
                Circle()
                    .fill(Theme.orbGradient)
                    .frame(width: 60, height: 60)
                    .shadow(color: Theme.primary.opacity(0.5), radius: 10, y: 3)
                    .scaleEffect(orbPulse ? 1.05 : 1.0)
                if vm.isRunning {
                    // 干活时显示 typing 脉动（比转圈更有“对话中”感）
                    TypingIndicator(color: .white)
                } else {
                    Image(systemName: "sparkles")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
        }
        .buttonStyle(.plain)
        .onAppear {
            withAnimation(.easeInOut(duration: 1.8).repeatForever(autoreverses: false)) {
                orbPulse = true
            }
        }
    }

    /// 回复气泡（浮在精灵上方，最新一条，毛玻璃）。
    /// 尺寸固定上限：宽 280、高 220，超出可滚动；右上角可关闭。
    private func replyBubble(_ text: String) -> some View {
        VStack(alignment: .trailing, spacing: 4) {
            // 关闭按钮
            Button {
                withAnimation { dismissedReply = latestReply }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.secondary)
            }
            .padding(.trailing, 2)

            ScrollView {
                Text(text)
                    .font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: 280, maxHeight: 220)   // 固定上限，超出滚动
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: 280)
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
        .transition(.scale(scale: 0.9).combined(with: .opacity))
    }

    // MARK: 输入弹层

    private var inputOverlay: some View {
        VStack {
            Spacer()
            HStack(spacing: 8) {
                TextField("问 agent……（它会在上面浏览器操作）", text: $draft, axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(1...4)
                    .focused($inputFocused)
                    .submitLabel(.send)
                    .onSubmit(sendDraft)
                Button(action: sendDraft) {
                    Image(systemName: "arrow.up.circle.fill").font(.title2)
                }
                .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("收起") { showInput = false; inputFocused = false }
                    .font(.footnote)
            }
            .padding(12)
            .background(.regularMaterial)
        }
        .background(
            // 点空白处收起
            Color.black.opacity(0.001).ignoresSafeArea()
                .onTapGesture { showInput = false; inputFocused = false }
        )
        .ignoresSafeArea(.container, edges: .bottom)
    }

    private func sendDraft() {
        let t = draft.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, !vm.isRunning else { return }
        draft = ""
        showInput = false
        inputFocused = false

        // 斜杠命令（全英文）
        if t.hasPrefix("/") {
            handleCommand(t)
            return
        }
        vm.input = t
        vm.send()
    }

    /// 处理 / 命令。本地类直接执行；agent 类转成 prompt 发给 agent。
    private func handleCommand(_ cmd: String) {
        let name = cmd.dropFirst().split(separator: " ").first.map(String.init)?.lowercased() ?? ""
        switch name {
        case "clear", "new":
            vm.clearHistory()                                   // 清空当前对话
        case "summary":
            vm.input = "请简要总结我们刚才这段对话的要点。"; vm.send()
        case "read":
            vm.input = "用 browser_eval 读取我当前正在看的这个网页的正文，并简要概括。"; vm.send()
        case "apply":
            vm.input = AgentViewModel.applyCurrentPagePrompt; vm.send()
        case "help":
            vm.appendAssistantNote("""
            可用命令：
            /clear — 清空当前对话
            /new — 开始新对话
            /summary — 总结当前对话
            /read — 读取并概括当前网页
            /apply — 按求职档案填写当前申请页（弹窗/新标签一次填完，不提交）
            /help — 显示本帮助
            """)
        default:
            vm.appendAssistantNote("未知命令：\(cmd)。输入 /help 查看可用命令。")
        }
    }
}

/// 把 SharedBrowser 的 WKWebView 桥接进 SwiftUI。切换标签时只换子视图，不销毁 WebView。
struct WebViewContainer: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> BrowserHostView {
        let host = BrowserHostView()
        host.show(webView)
        return host
    }

    func updateUIView(_ host: BrowserHostView, context: Context) {
        host.show(webView)
    }
}

final class BrowserHostView: UIView {
    private weak var shown: WKWebView?

    func show(_ webView: WKWebView) {
        if shown === webView { return }
        shown?.removeFromSuperview()
        shown = webView
        webView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: topAnchor),
            webView.bottomAnchor.constraint(equalTo: bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }
}
#endif
