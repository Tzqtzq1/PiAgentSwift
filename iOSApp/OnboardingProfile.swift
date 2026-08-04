import SwiftUI
import Combine
#if canImport(WebKit)
import WebKit
#endif

/// “了解我”引导流程：让用户登录常用网站 → 抓主页 → LLM 总结画像写入记忆。
///
/// 设计（对齐用户需求，且留兜底）：
///  1. 点「了解我」→ 选站（B站/知乎）
///  2. 打开该站真实登录页；用户可用原生输入框代填手机号/验证码（走 fillInput），
///     也可直接在网页里自己登录（滑块/改版时的兜底，不会卡死）
///  3. 检测到登录态 → 自动刷新/跳转几个页面抓取内容
///  4. LLM 总结画像 → 写入长期记忆
///
/// 安全提示：手机号/验证码代填仅把值写进网页原生输入框，App 不存储、不上传。

/// 一个可做画像抓取的站点定义。
struct ProfileSite: Identifiable {
    let id: String
    let name: String
    let icon: String
    let loginURL: String
    /// 登录态判定选择器（任一命中 = 已登录）。
    let loggedInSelectors: [String]
    /// 登录 cookie 名（任一存在 = 已登录）。比选择器稳，几乎不随改版变。
    let loginCookies: [String]
    /// cookie 域名匹配（判断 cookie 属于本站）。
    let cookieDomain: String
    /// 推荐流页面（首页）：反复下拉刷新+滚动，累积多批推荐 → 反映兴趣。
    let recommendURL: String
    /// 浏览历史页面：抓一次，总结看过什么。
    let historyURL: String
    /// 登录页里“手机号输入框 / 验证码输入框 / 发送验证码按钮 / 登录按钮”的选择器。
    /// 供原生输入框代填。站点改版时这些可能失效——失效就让用户在网页里手动登录。
    let phoneSelector: String?
    let codeSelector: String?
    let sendCodeSelector: String?
    let submitSelector: String?

    static let bilibili = ProfileSite(
        id: "bilibili", name: "哔哩哔哩", icon: "play.tv",
        loginURL: "https://passport.bilibili.com/login",
        loggedInSelectors: [".header-avatar-wrap", ".bili-avatar", ".v-popover-wrap img.bili-avatar-img"],
        loginCookies: ["SESSDATA", "DedeUserID"],
        cookieDomain: "bilibili.com",
        recommendURL: "https://www.bilibili.com",
        historyURL: "https://www.bilibili.com/history",
        phoneSelector: "input[placeholder*='手机'], input[type='tel']",
        codeSelector: "input[placeholder*='验证码']",
        sendCodeSelector: ".btn-send, button:contains('获取验证码')",
        submitSelector: ".btn-login, .login-btn, button[type='submit']"
    )

    static let zhihu = ProfileSite(
        id: "zhihu", name: "知乎", icon: "text.bubble",
        loginURL: "https://www.zhihu.com/signin",
        loggedInSelectors: [".AppHeader-profileAvatar", ".Avatar.AppHeader-profileAvatar", "button[aria-label='用户']"],
        loginCookies: ["z_c0"],
        cookieDomain: "zhihu.com",
        recommendURL: "https://www.zhihu.com",
        historyURL: "https://www.zhihu.com/people/self/answers",
        phoneSelector: "input[name='username'], input[type='tel'], input[placeholder*='手机']",
        codeSelector: "input[name='digits'], input[placeholder*='验证码']",
        sendCodeSelector: "button:contains('获取'), .SignFlow-smsInputButton",
        submitSelector: "button[type='submit'], .SignFlow-submitButton"
    )

    static let all: [ProfileSite] = [.bilibili, .zhihu]
}

/// 引导流程状态机。
@MainActor
final class OnboardingModel: ObservableObject {
    enum Phase: Equatable {
        case pickSite
        case login          // 显示登录网页 + 代填输入框
        case harvesting     // 抓取 + 总结中
        case done(String)   // 完成，携带画像文本
        case failed(String)
    }

    @Published var phase: Phase = .pickSite
    @Published var site: ProfileSite?
    @Published var phone: String = ""
    @Published var code: String = ""
    @Published var statusText: String = ""

    private let browser = SharedBrowser.shared

    /// 选站 → 打开登录页。用 PC 版（桌面内容更全、DOM 更稳，画像抓得更准）。
    func choose(_ site: ProfileSite) {
        self.site = site
        phase = .login
        browser.setDesktopMode(true)   // 抓取前强制桌面版
        Task { await browser.openAndWait(site.loginURL) }
    }

    /// 代填手机号 → 页面输入框。
    func fillPhone() async {
        guard let s = site, let sel = s.phoneSelector else { return }
        let ok = await browser.fillInput(selector: sel, value: phone)
        statusText = ok ? "已填入手机号" : "没找到手机号输入框，请在网页里手动填"
    }

    /// 点“获取验证码”。
    func requestCode() async {
        guard let s = site, let sel = s.sendCodeSelector else { return }
        let ok = await browser.clickElement(selector: sel)
        statusText = ok ? "已请求验证码，请查收短信" : "没找到发送按钮，请在网页里手动操作"
    }

    /// 代填验证码。
    func fillCode() async {
        guard let s = site, let sel = s.codeSelector else { return }
        let ok = await browser.fillInput(selector: sel, value: code)
        statusText = ok ? "已填入验证码" : "没找到验证码输入框，请在网页里手动填"
    }

    /// 点登录提交。
    func submit() async {
        guard let s = site, let sel = s.submitSelector else { return }
        _ = await browser.clickElement(selector: sel)
        statusText = "已提交登录…"
    }

    /// 我已登录好了 → 检测登录态，然后分两方面抓取 + 总结：
    ///  ① 推荐流：反复刷新+滚动累积多批推荐（反映兴趣偏好）
    ///  ② 浏览历史：抓一次看过什么
    /// summarize 由外部（AgentViewModel）注入，避免本模型依赖 LLM 细节。
    func confirmLoggedInAndHarvest(summarize: @escaping ([String], String) async -> String) {
        guard let s = site else { return }
        phase = .harvesting
        Task {
            statusText = "检测登录状态…"
            await browser.openAndWait(s.recommendURL)
            // cookie 判定（稳）优先，DOM 选择器判定（脆）兜底，任一命中即算登录
            let byCookie = await browser.hasCookie(named: s.loginCookies, domainContains: s.cookieDomain)
            let bySelector = await browser.isLoggedIn(anyOf: s.loggedInSelectors)
            if !byCookie && !bySelector {
                phase = .failed("没检测到登录状态。请确认已在网页里登录成功（能看到自己的头像），再点一次。")
                return
            }

            var dumps: [String] = []

            // ① 推荐流：刷新 3 轮，每轮滚动 2 次加载更多，累积不同批次的推荐
            let refreshRounds = 3
            for r in 0..<refreshRounds {
                statusText = "分析推荐内容 第 \(r + 1)/\(refreshRounds) 批（等待加载…）"
                if r == 0 {
                    await browser.openAndWait(s.recommendURL)
                } else {
                    await browser.reloadAndWait()   // 下拉刷新 = 换一批推荐
                }
                // 等首屏内容真正就绪，再滚动加载更多
                _ = await browser.waitForContent(minLength: 300)
                await browser.scrollToBottom()
                await browser.scrollToBottom()      // 再滚一次，触发无限加载
                _ = await browser.waitForContent(minLength: 500)  // 等新内容渲染完
                statusText = "分析推荐内容 第 \(r + 1)/\(refreshRounds) 批"
                let text = await browser.dumpVisibleText(limit: 4000)
                if !text.isEmpty { dumps.append("【推荐流·第\(r + 1)批】\n\(text)") }
            }

            // ② 浏览历史
            statusText = "分析浏览历史（等待加载…）"
            await browser.openAndWait(s.historyURL)
            _ = await browser.waitForContent(minLength: 200)
            await browser.scrollToBottom()
            _ = await browser.waitForContent(minLength: 300)
            statusText = "分析浏览历史"
            let history = await browser.dumpVisibleText(limit: 5000)
            if !history.isEmpty { dumps.append("【浏览历史】\n\(history)") }

            guard !dumps.isEmpty else {
                phase = .failed("没抓到页面内容，可能被反爬拦截。")
                return
            }
            statusText = "AI 正在总结你的画像…"
            let profile = await summarize(dumps, s.name)
            if profile.isEmpty {
                phase = .failed("画像总结失败（检查云端模型配置）。")
            } else {
                phase = .done(profile)
            }
        }
    }
}

// MARK: - 引导流程界面

#if canImport(WebKit)
/// “了解我”整屏引导。上半是真实登录网页，下半是代填输入框 + 步骤控制。
struct ProfileOnboardingView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var vm: AgentViewModel
    @StateObject private var model = OnboardingModel()
    @ObservedObject private var browser = SharedBrowser.shared
    @State private var glow = false

    var body: some View {
        NavigationStack {
            Group {
                switch model.phase {
                case .pickSite:    pickSite
                case .login:       loginStep
                case .harvesting:  harvesting
                case .done(let p): doneStep(p)
                case .failed(let m): failedStep(m)
                }
            }
            .navigationTitle("让 Agent 了解我")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    // 选站
    private var pickSite: some View {
        VStack(spacing: 20) {
            Image(systemName: "person.text.rectangle")
                .font(.system(size: 48)).foregroundStyle(Theme.primary)
            Text("登录你常用的网站，Agent 会读你的主页、关注和历史，为你生成专属画像。")
                .font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).padding(.horizontal)
            ForEach(ProfileSite.all) { site in
                Button { model.choose(site) } label: {
                    HStack {
                        Image(systemName: site.icon).font(.title3).foregroundStyle(Theme.primary)
                            .frame(width: 32)
                        Text("登录 \(site.name)").font(.headline).foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }
                    .padding()
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal)
            Spacer()
            Text("提示：手机号/验证码在真实网页里完成，App 不会存储。")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.top, 30)
        .frame(maxWidth: .infinity)
        .background(Color(.systemGroupedBackground))
    }

    // 登录：网页 + 代填
    private var loginStep: some View {
        VStack(spacing: 0) {
            WebViewContainer(webView: browser.webView)
                .frame(maxHeight: .infinity)
            Divider()
            VStack(spacing: 10) {
                if !model.statusText.isEmpty {
                    Text(model.statusText).font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    TextField("手机号", text: $model.phone)
                        .textFieldStyle(.roundedBorder).keyboardType(.phonePad)
                    Button("填入") { Task { await model.fillPhone() } }
                        .buttonStyle(.bordered)
                    Button("发码") { Task { await model.requestCode() } }
                        .buttonStyle(.bordered)
                }
                HStack(spacing: 8) {
                    TextField("验证码", text: $model.code)
                        .textFieldStyle(.roundedBorder).keyboardType(.numberPad)
                    Button("填入") { Task { await model.fillCode() } }
                        .buttonStyle(.bordered)
                    Button("登录") { Task { await model.submit() } }
                        .buttonStyle(.bordered)
                }
                Button {
                    model.confirmLoggedInAndHarvest { dumps, site in
                        await vm.summarizeProfile(from: dumps, site: site)
                    }
                } label: {
                    Text("我已登录好，开始分析")
                        .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 10)
                        .background(Theme.primary).foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }
            .padding(12)
            .background(.bar)
        }
    }

    private var harvesting: some View {
        VStack(spacing: 0) {
            // 顶部提示：正在分析哪个页面
            HStack(spacing: 8) {
                ProgressView().scaleEffect(0.8)
                Text(model.statusText).font(.footnote).foregroundStyle(Theme.primary)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(Theme.primary.opacity(0.08))

            // 实时显示正在被分析的网页，套一圈蓝色微光边框
            WebViewContainer(webView: browser.webView)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Theme.primary, lineWidth: 2)
                        .shadow(color: Theme.primary.opacity(0.7), radius: glow ? 14 : 4)
                        .shadow(color: Theme.primary.opacity(0.5), radius: glow ? 22 : 8)
                )
                .padding(10)
                .animation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true), value: glow)
                .onAppear { glow = true }
        }
        .background(Color(.systemGroupedBackground))
    }

    private func doneStep(_ profile: String) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Label("画像已生成并写入记忆", systemImage: "checkmark.seal.fill")
                    .font(.headline).foregroundStyle(.green)
                Text(profile)
                    .font(.body)
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                Button {
                    dismiss()
                } label: {
                    Text("完成").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 10)
                        .background(Theme.primary).foregroundStyle(.white)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
    }

    private func failedStep(_ msg: String) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 40)).foregroundStyle(.orange)
            Text(msg).font(.subheadline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).padding(.horizontal)
            Button("重新登录") { model.phase = .login }
                .buttonStyle(.bordered)
            Button("重新选站") { model.phase = .pickSite }
                .buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
    }
}
#endif
