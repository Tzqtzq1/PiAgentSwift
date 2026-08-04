import SwiftUI
#if canImport(WebKit)
import WebKit
#endif

/// 新闻详情页：渐变 hero + 指标条固定在上方，下方 WebView 铺满读原文。
/// 注意：WKWebView 不能塞进 ScrollView（无固有高度会塌陷/白屏），
/// 这里用 VStack 让 WebView 占满剩余空间。
struct NewsDetailView: View {
    let item: NewsItem

    var body: some View {
        VStack(spacing: 0) {
            hero
            metricsBar
            ArticleWebView(urlString: item.url)   // 占满剩余空间，正常渲染
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("热点详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if let url = URL(string: item.url) {
                    ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                }
            }
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(item.title)
                .font(.title3.weight(.bold))
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                if !item.host.isEmpty { Label(item.host, systemImage: "globe").font(.caption) }
                if !item.author.isEmpty { Label(item.author, systemImage: "person.fill").font(.caption) }
            }
            .foregroundStyle(.white.opacity(0.9))
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.brandGradient)
    }

    private var metricsBar: some View {
        HStack(spacing: 0) {
            metric("热度", "\(item.points)", "flame.fill", .orange)
            Divider().frame(height: 30)
            metric("评论", "\(item.comments)", "bubble.right.fill", Theme.secondary)
            Divider().frame(height: 30)
            metric("时间", relativeTime, "clock.fill", Theme.primary)
        }
        .padding(.vertical, 12)
        .background(Color(.secondarySystemGroupedBackground))
    }

    private func metric(_ label: String, _ value: String, _ icon: String, _ color: Color) -> some View {
        VStack(spacing: 4) {
            Label(value, systemImage: icon).font(.subheadline.weight(.semibold))
                .foregroundStyle(color).labelStyle(.titleAndIcon)
            Text(label).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var relativeTime: String {
        guard let d = item.createdAt else { return "—" }
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "zh_CN"); f.unitsStyle = .abbreviated
        return f.localizedString(for: d, relativeTo: Date())
    }
}

/// 论文详情页：渐变 hero（标题+作者）+ 摘要卡 + 底部“阅读全文/PDF”。
struct PaperDetailView: View {
    let paper: PaperItem
    var vm: AgentViewModel? = nil
    @State private var showFull = false
    @State private var aiSummary = ""
    @State private var summarizing = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                hero
                aiSummaryCard
                VStack(alignment: .leading, spacing: 8) {
                    Text("摘要").font(.headline)
                    Text(paper.summary)
                        .font(.callout).foregroundStyle(.primary.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.horizontal)
                Color.clear.frame(height: 60)
            }
            .padding(.bottom)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .safeAreaInset(edge: .bottom) {
            Button { showFull = true } label: {
                Label("在 arXiv 阅读全文", systemImage: "doc.richtext")
                    .font(.headline).frame(maxWidth: .infinity).padding(.vertical, 14)
                    .background(Theme.brandGradient).foregroundStyle(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .padding(.horizontal).padding(.vertical, 10).background(.bar)
        }
        .navigationTitle("论文详情")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showFull) {
            NavigationStack {
                ArticleWebView(urlString: paper.url)
                    .ignoresSafeArea(edges: .bottom)
                    .navigationTitle("arXiv")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { showFull = false } } }
            }
        }
    }

    /// AI 中文总结卡：点按钮 → 调 LLM 用中文总结论文。
    @ViewBuilder
    private var aiSummaryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("AI 中文总结", systemImage: "sparkles").font(.headline).foregroundStyle(Theme.primary)
                Spacer()
                if aiSummary.isEmpty {
                    Button {
                        guard let vm else { return }
                        summarizing = true
                        Task {
                            aiSummary = await vm.summarizeInChinese(title: paper.title, body: paper.summary)
                            summarizing = false
                        }
                    } label: {
                        if summarizing { ProgressView() } else { Text("生成").font(.subheadline.weight(.medium)) }
                    }
                    .disabled(summarizing || vm == nil)
                }
            }
            if !aiSummary.isEmpty {
                Text(aiSummary).font(.callout).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !summarizing {
                Text("一键把这篇英文论文用中文讲清楚。").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.primary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.primary.opacity(0.2), lineWidth: 1))
        .padding(.horizontal)
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "doc.text.fill")
                Text("arXiv 论文").font(.caption.weight(.semibold))
            }
            .foregroundStyle(.white.opacity(0.9))
            Text(paper.title).font(.title3.weight(.bold)).foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            if !paper.authorLine.isEmpty {
                Text(paper.authorLine).font(.subheadline).foregroundStyle(.white.opacity(0.9))
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.brandGradient)
    }
}

/// 招聘详情页：公司/岗位 hero + 标签墙 + 职位描述 + 底部“网页申请”按钮。
struct JobDetailView: View {
    let job: JobItem
    @State private var showApply = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                hero
                tagWall
                if !job.salary.isEmpty { salaryBanner }
                descriptionSection
                Color.clear.frame(height: 80)   // 给底部按钮留白
            }
            .padding(.bottom)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .safeAreaInset(edge: .bottom) { applyBar }
        .navigationTitle("职位详情")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showApply) {
            NavigationStack {
                ArticleWebView(urlString: job.url)
                    .ignoresSafeArea(edges: .bottom)
                    .navigationTitle(job.company)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) {
                        Button("关闭") { showApply = false } } }
            }
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: "briefcase.fill")
                .font(.title).foregroundStyle(.white)
                .frame(width: 54, height: 54)
                .background(.white.opacity(0.2))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            Text(job.title).font(.title2.weight(.bold)).foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
            Text(job.company).font(.headline).foregroundStyle(.white.opacity(0.9))
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.brandGradient)
    }

    private var tagWall: some View {
        FlowTags(tags: [job.category, job.jobType, job.location].filter { !$0.isEmpty })
            .padding(.horizontal)
    }

    private var salaryBanner: some View {
        HStack {
            Image(systemName: "yensign.circle.fill").foregroundStyle(Theme.secondary)
            Text(job.salary).font(.subheadline.weight(.semibold))
            Spacer()
        }
        .padding()
        .background(Theme.secondary.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal)
    }

    private var descriptionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("职位描述").font(.headline)
            Text(job.descriptionText)
                .font(.callout).foregroundStyle(.primary.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal)
    }

    private var applyBar: some View {
        Button { showApply = true } label: {
            Text("查看并申请").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 14)
                .background(Theme.brandGradient).foregroundStyle(.white)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .padding(.horizontal).padding(.vertical, 10)
        .background(.bar)
    }
}

/// 自动换行的标签墙。
struct FlowTags: View {
    let tags: [String]
    var body: some View {
        FlexWrap(tags, spacing: 8) { t in
            Text(t).font(.caption.weight(.medium))
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Theme.primary.opacity(0.12))
                .foregroundStyle(Theme.primary)
                .clipShape(Capsule())
        }
    }
}

/// 极简 flow 布局（自动换行）。iOS 16 无原生 Flow Layout，这里用 Layout 协议实现。
struct FlexWrap<Data: RandomAccessCollection, Content: View>: View where Data.Element: Hashable {
    let data: Data
    let spacing: CGFloat
    let content: (Data.Element) -> Content

    init(_ data: Data, spacing: CGFloat = 8, @ViewBuilder content: @escaping (Data.Element) -> Content) {
        self.data = data; self.spacing = spacing; self.content = content
    }

    var body: some View {
        FlowLayout(spacing: spacing) {
            ForEach(Array(data), id: \.self) { content($0) }
        }
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > maxW { x = 0; y += rowH + spacing; rowH = 0 }
            x += s.width + spacing; rowH = max(rowH, s.height)
        }
        return CGSize(width: maxW == .infinity ? x : maxW, height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxW = bounds.width
        var x: CGFloat = bounds.minX, y: CGFloat = bounds.minY, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x - bounds.minX + s.width > maxW { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing; rowH = max(rowH, s.height)
        }
    }
}

// MARK: - 内嵌网页阅读（独立 WebView，不影响 SharedBrowser）

#if canImport(WebKit)
struct ArticleWebView: UIViewRepresentable {
    let urlString: String
    func makeUIView(context: Context) -> WKWebView {
        let wv = WKWebView()
        wv.allowsBackForwardNavigationGestures = true
        return wv
    }
    func updateUIView(_ webView: WKWebView, context: Context) {
        guard let url = URL(string: urlString), webView.url == nil else { return }
        webView.load(URLRequest(url: url))
    }
}
#else
struct ArticleWebView: View {
    let urlString: String
    var body: some View { Text(urlString) }
}
#endif
