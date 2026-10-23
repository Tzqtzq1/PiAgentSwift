import SwiftUI
import PiAgentKit
#if canImport(UIKit)
import UIKit
#endif

// MARK: - 聊天气泡行

struct BubbleRow: View {
    let bubble: AgentViewModel.Bubble
    @State private var expanded = false
    @State private var mdHeight: CGFloat = 20
    @State private var copied = false

    var body: some View {
        HStack {
            if bubble.role == .user { Spacer(minLength: 40) }
            content
                // 长按复制这条消息的文字（用户/助手/工具结果都可复制）
                .contextMenu {
                    Button {
                        copyText(bubble.text)
                    } label: { Label("复制", systemImage: "doc.on.doc") }
                }
            if bubble.role != .user { Spacer(minLength: 40) }
        }
        .overlay(alignment: .top) {
            if copied {
                Text("已复制").font(.caption2).padding(.horizontal, 10).padding(.vertical, 4)
                    .background(.ultraThinMaterial, in: Capsule())
                    .transition(.opacity)
            }
        }
    }

    private func copyText(_ text: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #endif
        withAnimation { copied = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            withAnimation { copied = false }
        }
    }

    @ViewBuilder
    private var content: some View {
        if bubble.role == .toolResult {
            // 工具结果：默认折叠成一行摘要，点击展开全文（避免原始 JSON 铺满屏幕）
            Button { withAnimation { expanded.toggle() } } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: "wrench.and.screwdriver")
                            .font(.caption2)
                        Text(expanded ? "工具结果（点击收起）" : summaryLine)
                            .font(.footnote)
                            .lineLimit(expanded ? nil : 1)
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption2)
                    }
                    if expanded {
                        Text(bubble.text)
                            .font(.footnote.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                }
                .padding(10)
                .background(Color(.systemGray5))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        } else if bubble.role == .assistant && !bubble.text.isEmpty {
            // assistant：Markdown 富文本渲染（表格/标题/链接可点）
            MarkdownView(markdown: bubble.text, height: $mdHeight)
                .frame(height: mdHeight)
                .padding(10)
                .background(background)
                .clipShape(RoundedRectangle(cornerRadius: 12))
        } else {
            VStack(alignment: bubble.role == .user ? .trailing : .leading, spacing: 6) {
                if !bubble.imagePaths.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(bubble.imagePaths, id: \.self) { path in
                                ChatImageThumb(path: path)
                                    .frame(width: 96, height: 96)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                        }
                    }
                }
                if !bubble.text.isEmpty || bubble.imagePaths.isEmpty {
                    Text(bubble.text.isEmpty ? "…" : bubble.text)
                        .padding(10)
                        .background(background)
                        .foregroundStyle(bubble.role == .user ? .white : .primary)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .font(.body)
                }
            }
        }
    }

    /// 折叠时显示的摘要：去掉换行、截断，只给一眼概览。
    private var summaryLine: String {
        let oneLine = bubble.text.replacingOccurrences(of: "\n", with: " ")
        let prefix = String(oneLine.prefix(40))
        return prefix + (oneLine.count > 40 ? "…" : "")
    }

    private var background: Color {
        switch bubble.role {
        case .user: return Theme.primary
        default: return Color(.systemGray6)
        }
    }
}
