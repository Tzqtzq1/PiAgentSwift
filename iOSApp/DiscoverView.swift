import SwiftUI

/// “发现”页视图模型：加载新闻/论文/招聘，支持基于用户画像的个性化检索。
@MainActor
final class DiscoverModel: ObservableObject {
    enum Tab: String, CaseIterable {
        case news = "热点", cn = "中文", repos = "项目", papers = "论文", jobs = "招聘"
        var icon: String {
            switch self {
            case .news: return "flame.fill"
            case .cn: return "newspaper.fill"
            case .repos: return "star.fill"
            case .papers: return "doc.text.fill"
            case .jobs: return "briefcase.fill"
            }
        }
    }

    @Published var tab: Tab = .news
    @Published var news: [NewsItem] = []
    @Published var newsSort: DiscoverService.NewsSort = .hot
    @Published var cnNews: [CNNewsItem] = []
    /// 中文热榜是否按画像筛选（聚合多平台后默认开，只留相关；可关看全部）。
    @Published var cnFilterByProfile = true
    /// 画像中文兴趣词（用于中文热榜客户端筛选）。
    var zhInterests: [String] = []
    @Published var repos: [RepoItem] = []
    /// GitHub 项目排序维度：高星 / 最新。切换时重拉。
    @Published var repoSort: DiscoverService.RepoSort = .stars
    @Published var papers: [PaperItem] = []
    @Published var paperSort: DiscoverService.PaperSort = .latest
    @Published var jobs: [JobItem] = []
    @Published var loading = false
    @Published var error: String?
    /// 是否已按画像个性化。
    @Published var personalized = false
    /// 标题中文译文：原文 → 译文。翻译一次后缓存。
    @Published var translations: [String: String] = [:]
    @Published var translating = false

    /// 翻译当前 tab 里所有可见标题（新闻/论文）。translate 由外部注入（用 vm 的 LLM）。
    func translateCurrent(using translate: @escaping ([String]) async -> [String]) async {
        let titles: [String]
        switch tab {
        case .news:   titles = news.map(\.title)
        case .papers: titles = papers.map(\.title)
        case .cn, .repos, .jobs: return   // 中文源不用翻；项目名/招聘多为专有名
        }
        let todo = titles.filter { translations[$0] == nil }
        guard !todo.isEmpty else { return }
        translating = true
        defer { translating = false }
        let zh = await translate(todo)
        for (i, t) in todo.enumerated() where i < zh.count {
            let out = zh[i]
            // 只在译文确实含中文时才存，避免“英翻英”原样回显
            if out != t && out.contains(where: { $0.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) } }) {
                translations[t] = out
            }
        }
    }

    // 检索词：无画像时的通用默认（中性，不锚定某一领域）；拿到画像后按用户替换
    private var newsQuery = "technology"
    private var paperQuery = "artificial intelligence"
    private var repoQuery = "trending"
    private var jobQuery = "engineer"
    /// Boss 岗位中文关键词（个性化后填充，用于拼 Boss 搜索 URL）。
    private(set) var bossKeyword = "工程师"

    /// 用画像关键词个性化（由 DiscoverView 注入 vm 的推导结果）。
    func applyKeywords(en: String, zhJob: String, zhInterests: [String]) {
        // HN 默认把空格词当 AND，太窄易空；转成 OR 扩大命中。arXiv 用原始短语更精准。
        let orJoined = en.split(whereSeparator: { $0 == " " || $0 == "," })
            .map(String.init).filter { $0.uppercased() != "OR" }.joined(separator: " OR ")
        newsQuery = orJoined.isEmpty ? en : orJoined
        paperQuery = en
        repoQuery = en
        jobQuery = en
        bossKeyword = zhJob
        self.zhInterests = zhInterests
        personalized = true
    }

    /// 中文热榜展示列表：开启"为我筛选"且有兴趣词时，只留标题命中兴趣词的；
    /// 若一条都不命中则回退全部（避免空列表）。
    var displayedCNNews: [CNNewsItem] {
        guard cnFilterByProfile, !zhInterests.isEmpty else { return cnNews }
        let hit = cnNews.filter { item in
            zhInterests.contains { !$0.isEmpty && item.title.localizedCaseInsensitiveContains($0) }
        }
        return hit.isEmpty ? cnNews : hit
    }

    func load(_ t: Tab) async {
        loading = true; error = nil
        defer { loading = false }
        do {
            switch t {
            case .news:   if news.isEmpty { news = try await DiscoverService.fetchNews(query: newsQuery, sort: newsSort) }
            case .cn:     if cnNews.isEmpty { cnNews = try await DiscoverService.fetchCNNewsAll(platforms: HotPlatform.all.map(\.id)) }
            case .repos:  if repos.isEmpty { repos = try await DiscoverService.fetchRepos(query: repoQuery, sort: repoSort) }
            case .papers: if papers.isEmpty { papers = try await DiscoverService.fetchPapers(query: paperQuery, sort: paperSort) }
            case .jobs:   if jobs.isEmpty { jobs = try await DiscoverService.fetchJobs(search: jobQuery) }
            }
        } catch { self.error = "加载失败：\(error.localizedDescription)" }
    }

    func reload(_ t: Tab) async {
        switch t {
        case .news: news = []
        case .cn: cnNews = []
        case .repos: repos = []
        case .papers: papers = []
        case .jobs: jobs = []
        }
        await load(t)
    }
}

/// “发现”主页：3 个 tab（热点/论文/招聘），基于用户画像个性化，点进美观详情页。
struct DiscoverView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var vm: AgentViewModel
    @StateObject private var model = DiscoverModel()
    @ObservedObject private var bossStore = BossJobStore.shared
    var openBossInBrowser: (_ url: String, _ keyword: String) -> Void = { _, _ in }

    var body: some View {
        NavigationStack {
            ZStack {
                // 炫酷动态渐变背景（顶部流光，下方渐隐到系统背景）
                DiscoverBackdrop()
                VStack(spacing: 0) {
                    segmented
                    if model.personalized { personalizedBadge }
                    content
                }
            }
            .navigationTitle("发现")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    if model.tab != .jobs {
                        Button {
                            Task { await model.translateCurrent { await vm.translateToChinese($0) } }
                        } label: {
                            if model.translating { ProgressView() }
                            else { Label("翻译", systemImage: "character.bubble") }
                        }
                        .disabled(model.translating)
                    }
                }
            }
        }
        .task {
            if let kw = await vm.discoveryKeywords() { model.applyKeywords(en: kw.en, zhJob: kw.zhJob, zhInterests: kw.zhInterests) }
            await model.load(model.tab)
        }
    }

    /// 等宽分段控件：胶囊底 + 滑动高亮指示器（选中态不再改变尺寸，不会跳动/居中）。
    private var segmented: some View {
        HStack(spacing: 4) {
            ForEach(DiscoverModel.Tab.allCases, id: \.self) { t in
                let selected = model.tab == t
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { model.tab = t }
                    Task { await model.load(t) }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: t.icon).font(.system(size: 14, weight: .semibold))
                        Text(t.rawValue).font(.caption2.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)          // 等宽，尺寸固定
                    .padding(.vertical, 7)
                    .foregroundStyle(selected ? .white : .secondary)
                    .background {
                        if selected {
                            Capsule().fill(Theme.orbGradient)
                                .shadow(color: Theme.primary.opacity(0.5), radius: 8, y: 2)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(.ultraThinMaterial, in: Capsule())
        .padding(.horizontal).padding(.top, 6).padding(.bottom, 4)
    }

    private var personalizedBadge: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles").font(.caption2)
            Text("已根据你的画像个性化推荐").font(.caption2)
            Spacer()
        }
        .foregroundStyle(Theme.secondary)
        .padding(.horizontal).padding(.bottom, 4)
    }

    @ViewBuilder
    private var content: some View {
        switch model.tab {
        case .news:   listOrLoading { newsList }
        case .cn:     listOrLoading { cnList }
        case .repos:  listOrLoading { repoList }
        case .papers: listOrLoading { paperList }
        case .jobs:   jobsList   // 招聘永远先显示 Boss 卡
        }
    }

    @ViewBuilder
    private func listOrLoading<V: View>(@ViewBuilder _ list: () -> V) -> some View {
        if model.loading && currentEmpty {
            loadingHint
        } else if let e = model.error, currentEmpty {
            errorHint(e)
        } else {
            list()
        }
    }

    private var currentEmpty: Bool {
        switch model.tab {
        case .news: return model.news.isEmpty
        case .cn: return model.cnNews.isEmpty
        case .repos: return model.repos.isEmpty
        case .papers: return model.papers.isEmpty
        case .jobs: return model.jobs.isEmpty
        }
    }

    // MARK: 热点

    private var newsList: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                newsSortToggle
                ForEach(Array(model.news.enumerated()), id: \.element.id) { idx, item in
                    NavigationLink { NewsDetailView(item: item) } label: {
                        NewsCard(item: item, rank: idx + 1, translated: model.translations[item.title])
                    }
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal).padding(.bottom, 20)
        }
        .refreshable { await model.reload(.news) }
    }

    private var newsSortToggle: some View {
        HStack(spacing: 8) {
            pill("热门", "flame.fill", on: model.newsSort == .hot) {
                model.newsSort = .hot; Task { await model.reload(.news) }
            }
            pill("最新", "clock.fill", on: model.newsSort == .latest) {
                model.newsSort = .latest; Task { await model.reload(.news) }
            }
            Spacer()
        }
    }

    /// 通用胶囊小切换（高星/最新、热门/最新等复用）。
    private func pill(_ title: String, _ icon: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.caption.weight(.medium))
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(on ? AnyShapeStyle(Theme.primary.opacity(0.15)) : AnyShapeStyle(Color(.secondarySystemGroupedBackground)))
                .foregroundStyle(on ? Theme.primary : .secondary)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: 论文

    private var paperList: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                HStack(spacing: 8) {
                    pill("最新", "clock.fill", on: model.paperSort == .latest) {
                        model.paperSort = .latest; Task { await model.reload(.papers) }
                    }
                    pill("最热", "flame.fill", on: model.paperSort == .hot) {
                        model.paperSort = .hot; Task { await model.reload(.papers) }
                    }
                    Spacer()
                }
                ForEach(model.papers) { p in
                    NavigationLink { PaperDetailView(paper: p, vm: vm) } label: {
                        PaperCard(paper: p, translated: model.translations[p.title])
                    }
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal).padding(.bottom, 20)
        }
        .refreshable { await model.reload(.papers) }
    }

    // MARK: 中文资讯（IT之家）

    private var cnList: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                if model.personalized && !model.zhInterests.isEmpty {
                    Toggle(isOn: $model.cnFilterByProfile) {
                        Label("只看和我相关的", systemImage: "line.3.horizontal.decrease.circle")
                            .font(.caption.weight(.medium))
                    }
                    .tint(Theme.primary)
                    .padding(.horizontal, 4)
                }
                ForEach(model.displayedCNNews) { item in
                    NavigationLink {
                        NewsDetailView(item: NewsItem(id: item.id, title: item.title, url: item.url,
                            points: 0, author: item.source, comments: 0, createdAt: item.published))
                    } label: { CNNewsCard(item: item) }
                        .buttonStyle(.plain)
                }
                if model.displayedCNNews.isEmpty && !model.loading {
                    Text("多平台热榜里暂时没有和你相关的内容，可关掉筛选看全部。")
                        .font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.top, 40)
                }
            }
            .padding(.horizontal).padding(.bottom, 20)
        }
        .refreshable { await model.reload(.cn) }
    }

    // MARK: GitHub 高星项目

    private var repoList: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                repoSortToggle
                ForEach(model.repos) { r in
                    NavigationLink {
                        NewsDetailView(item: NewsItem(id: r.id, title: r.name, url: r.url,
                            points: r.stars, author: r.language, comments: 0, createdAt: nil))
                    } label: { RepoCard(repo: r) }
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal).padding(.bottom, 20)
        }
        .refreshable { await model.reload(.repos) }
    }

    /// 高星 / 最新 切换。
    private var repoSortToggle: some View {
        HStack(spacing: 8) {
            ForEach([("高星", DiscoverService.RepoSort.stars, "star.fill"),
                     ("最新", DiscoverService.RepoSort.recent, "clock.fill")], id: \.0) { title, sort, icon in
                let on = model.repoSort == sort
                Button {
                    guard model.repoSort != sort else { return }
                    model.repoSort = sort
                    Task { await model.reload(.repos) }
                } label: {
                    Label(title, systemImage: icon).font(.caption.weight(.medium))
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .background(on ? AnyShapeStyle(Theme.primary.opacity(0.15)) : AnyShapeStyle(Color(.secondarySystemGroupedBackground)))
                        .foregroundStyle(on ? Theme.primary : .secondary)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
    }

    // MARK: 招聘（Boss 优先，海外岗补充）

    private var jobsList: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                bossCard
                // Boss 累积岗位（agent 抓取回填，上限 44）
                if !bossStore.jobs.isEmpty {
                    HStack {
                        sectionHeader("Boss 岗位 · \(bossStore.jobs.count)/44")
                        Spacer()
                        Button { bossStore.clear() } label: {
                            Text("清空").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    ForEach(bossStore.jobs) { job in
                        NavigationLink { JobDetailView(job: job) } label: { JobCard(job: job) }
                            .buttonStyle(.plain)
                    }
                }
                // 海外/远程岗（Remotive API）
                if model.loading && model.jobs.isEmpty {
                    loadingHint.padding(.top, 30)
                } else if !model.jobs.isEmpty {
                    sectionHeader("海外 / 远程岗位")
                    ForEach(model.jobs) { job in
                        NavigationLink { JobDetailView(job: job) } label: { JobCard(job: job) }
                            .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal).padding(.bottom, 20)
        }
        .refreshable { await model.reload(.jobs) }
    }

    private func sectionHeader(_ t: String) -> some View {
        HStack { Text(t).font(.footnote.weight(.semibold)).foregroundStyle(.secondary); Spacer() }
            .padding(.top, 6)
    }

    private var bossCard: some View {
        Button {
            let kw = model.bossKeyword.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "AI"
            openBossInBrowser("https://www.zhipin.com/web/geek/job?query=\(kw)", model.bossKeyword)
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    Image(systemName: "briefcase.fill").font(.title2).foregroundStyle(.white)
                        .frame(width: 46, height: 46).background(Theme.orbGradient)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Boss直聘 · 国内岗位").font(.subheadline.weight(.semibold))
                        Text(model.personalized ? "为你搜索「\(model.bossKeyword)」" : "用内置浏览器打开，登录后 agent 可帮你读职位")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer()
                    Image(systemName: "arrow.up.right").foregroundStyle(Theme.primary)
                }
            }
            .padding(14)
            .background(Theme.primary.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.primary.opacity(0.3), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private var loadingHint: some View {
        VStack(spacing: 12) {
            ProgressView().scaleEffect(1.2)
            Text("正在加载…").font(.footnote).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity).padding(.top, 80)
    }

    private func errorHint(_ msg: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "wifi.exclamationmark").font(.largeTitle).foregroundStyle(.orange)
            Text(msg).font(.footnote).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).padding(.horizontal, 40)
        }
        .frame(maxWidth: .infinity).padding(.top, 80)
    }
}

// MARK: - 卡片

struct NewsCard: View {
    let item: NewsItem
    let rank: Int
    var translated: String? = nil
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(rank)")
                .font(.headline.weight(.bold)).foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(rank <= 3 ? AnyShapeStyle(Theme.orbGradient) : AnyShapeStyle(Color.secondary.opacity(0.5)))
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: 6) {
                Text(item.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    .lineLimit(3).multilineTextAlignment(.leading)
                if let zh = translated {
                    Text(zh).font(.footnote).foregroundStyle(Theme.secondary)
                        .lineLimit(3).multilineTextAlignment(.leading)
                }
                HStack(spacing: 12) {
                    Label("\(item.points)", systemImage: "flame.fill").foregroundStyle(.orange)
                    Label("\(item.comments)", systemImage: "bubble.right.fill").foregroundStyle(Theme.secondary)
                    if !item.host.isEmpty { Text(item.host).lineLimit(1).foregroundStyle(.secondary) }
                    Spacer()
                }
                .font(.caption2)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.04), radius: 4, y: 2)
    }
}

struct PaperCard: View {
    let paper: PaperItem
    var translated: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text.fill").foregroundStyle(Theme.accent)
                Text("arXiv").font(.caption2.weight(.bold)).foregroundStyle(Theme.accent)
                Spacer()
                if let d = paper.published { Text(Self.rel(d)).font(.caption2).foregroundStyle(.secondary) }
            }
            Text(paper.title).font(.subheadline.weight(.semibold)).lineLimit(3)
            if let zh = translated {
                Text(zh).font(.footnote).foregroundStyle(Theme.secondary).lineLimit(3)
            }
            Text(paper.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            if !paper.authorLine.isEmpty {
                Text(paper.authorLine).font(.caption2).foregroundStyle(Theme.primary).lineLimit(1)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.04), radius: 4, y: 2)
    }
    static func rel(_ d: Date) -> String {
        let f = RelativeDateTimeFormatter(); f.locale = Locale(identifier: "zh_CN"); f.unitsStyle = .abbreviated
        return f.localizedString(for: d, relativeTo: Date())
    }
}

struct JobCard: View {
    let job: JobItem
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "building.2.crop.circle.fill").font(.title2).foregroundStyle(Theme.primary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(job.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                    Text(job.company).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            HStack(spacing: 8) {
                if !job.category.isEmpty { tag(job.category, Theme.primary) }
                if !job.jobType.isEmpty { tag(job.jobType, Theme.secondary) }
                if !job.location.isEmpty { tag(job.location, Theme.accent) }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.04), radius: 4, y: 2)
    }
    private func tag(_ text: String, _ color: Color) -> some View {
        Text(text).font(.caption2.weight(.medium)).lineLimit(1)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(color.opacity(0.14)).foregroundStyle(color).clipShape(Capsule())
    }
}

struct CNNewsCard: View {
    let item: CNNewsItem
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "flame.fill").font(.callout).foregroundStyle(.orange)
                .frame(width: 26, height: 26)
                .background(Color.orange.opacity(0.14)).clipShape(Circle())
            VStack(alignment: .leading, spacing: 6) {
                Text(item.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    .lineLimit(3).multilineTextAlignment(.leading)
                Text(item.source).font(.caption2)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(Theme.secondary.opacity(0.14)).foregroundStyle(Theme.secondary)
                    .clipShape(Capsule())
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.04), radius: 4, y: 2)
    }
}

struct RepoCard: View {
    let repo: RepoItem
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "star.fill").foregroundStyle(.yellow)
                Text(repo.starsText).font(.caption.weight(.bold)).foregroundStyle(.primary)
                if !repo.language.isEmpty {
                    Text(repo.language).font(.caption2)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Theme.accent.opacity(0.14)).foregroundStyle(Theme.accent)
                        .clipShape(Capsule())
                }
                Spacer()
            }
            Text(repo.name).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.primary).lineLimit(1)
            if !repo.description.isEmpty {
                Text(repo.description).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.04), radius: 4, y: 2)
    }
}

/// “发现”页炫酷背景：顶部科技蓝流光光晕，缓慢移动，下方渐隐到系统分组背景。
struct DiscoverBackdrop: View {
    @State private var animate = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        ZStack {
            Color(.systemGroupedBackground)
            // 两团模糊的渐变光晕，缓慢漂移
            Circle()
                .fill(Theme.primary.opacity(0.35))
                .frame(width: 320, height: 320)
                .blur(radius: 90)
                .offset(x: animate ? -120 : -80, y: animate ? -260 : -300)
            Circle()
                .fill(Theme.secondary.opacity(0.30))
                .frame(width: 260, height: 260)
                .blur(radius: 90)
                .offset(x: animate ? 130 : 90, y: animate ? -300 : -250)
        }
        .ignoresSafeArea()
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 7).repeatForever(autoreverses: true)) { animate = true }
        }
    }
}
