import SwiftUI
import PiAgentKit

// MARK: - 会话 / 菜单面板（替换原 confirmationDialog）

/// 底部滑出的面板：顶部功能入口卡片 + 下方“过往会话”列表 + 危险操作。
/// 比系统 confirmationDialog 更有层次、可看历史会话、可点进/删除。
struct SessionMenuSheet: View {
    @ObservedObject var vm: AgentViewModel
    @Environment(\.dismiss) private var dismiss

    let onMemory: () -> Void
    let onCareer: () -> Void
    let onBrowser: () -> Void
    let onMCP: () -> Void
    let onSkills: () -> Void
    let onModels: () -> Void
    let onOnboard: () -> Void
    let onDiscover: () -> Void
    let onLogout: () -> Void

    @State private var sessions: [SessionStore.SessionInfo] = []
    @State private var confirmClearMemory = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    backendPicker
                    quickActions
                    sessionsCard
                    dangerZone
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("会话与设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .onAppear { reload() }
    }

    private func reload() { sessions = vm.sessionList() }

    // MARK: 推理后端切换（云 / 端）

    private var backendPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: vm.useLocalBackend ? "iphone" : "cloud")
                    .foregroundStyle(Theme.primary)
                Text("推理后端").font(.headline)
                Spacer()
            }
            Picker("推理后端", selection: Binding(
                get: { vm.useLocalBackend },
                set: { vm.setLocalBackend($0) }
            )) {
                Text("云端 · \(vm.cloudModelName)").tag(false)
                Text("端侧 · \(vm.localModelName)").tag(true)
            }
            .pickerStyle(.segmented)
            .disabled(vm.isRunning)

            Text(vm.useLocalBackend
                 ? "完全在 iPhone 本地运行，离线可用。端侧小模型暂不调用工具，只做对话。"
                 : "走云端 API，支持记忆检索、联网、浏览器等全部工具。")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: 功能入口（宫格卡片）

    private var quickActions: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
            actionCard("查看记忆", "brain.head.profile", Theme.primary, onMemory)
            actionCard("求职档案", "briefcase.fill", Theme.accent, onCareer)
            actionCard("发现热点", "sparkles.tv", Theme.secondary, onDiscover)
            actionCard("了解我", "person.text.rectangle", Theme.accent, onOnboard)
            actionCard("浏览器模式", "safari", Theme.secondary, onBrowser)
            actionCard("管理 MCP", "point.3.connected.trianglepath.dotted", Theme.accent, onMCP)
            actionCard("管理 Skill", "wand.and.stars", Theme.primary, onSkills)
            actionCard("本地模型", "cpu", Theme.secondary, onModels)
        }
    }

    private func actionCard(_ title: String, _ icon: String, _ tint: Color, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(tint)
                    .frame(width: 34, height: 34)
                    .background(tint.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: 过往会话

    private var sessionsCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("过往会话").font(.headline)
                Spacer()
                Button {
                    withAnimation { vm.startNewSession() }
                    reload()
                    dismiss()
                } label: {
                    Label("新会话", systemImage: "plus.circle.fill")
                        .font(.subheadline.weight(.medium))
                }
                .disabled(vm.isRunning)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)

            Divider().padding(.leading, 14)

            if sessions.isEmpty {
                Text("还没有历史会话")
                    .font(.footnote).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            } else {
                ForEach(sessions) { s in
                    sessionRow(s)
                    if s.id != sessions.last?.id { Divider().padding(.leading, 14) }
                }
            }
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func sessionRow(_ s: SessionStore.SessionInfo) -> some View {
        let isCurrent = s.id == vm.sessionId
        return Button {
            vm.switchSession(to: s.id)
            dismiss()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isCurrent ? "bubble.left.fill" : "bubble.left")
                    .foregroundStyle(isCurrent ? Theme.primary : .secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(s.title).font(.subheadline).foregroundStyle(.primary).lineLimit(1)
                    Text("\(s.messageCount) 条 · \(Self.relative(s.updatedAt))")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if isCurrent {
                    Text("当前").font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.primary)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Theme.primary.opacity(0.14))
                        .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions {
            Button(role: .destructive) {
                withAnimation { vm.deleteSession(s.id) }
                reload()
            } label: { Label("删除", systemImage: "trash") }
        }
    }

    // MARK: 危险操作

    private var dangerZone: some View {
        VStack(spacing: 0) {
            rowButton("清空当前对话", "eraser", .orange) {
                vm.clearHistory(); reload(); dismiss()
            }
            Divider().padding(.leading, 44)
            rowButton("清空长期记忆", "trash.slash", .red) {
                confirmClearMemory = true
            }
            Divider().padding(.leading, 44)
            rowButton("退出登录", "rectangle.portrait.and.arrow.right", .red, action: onLogout)
        }
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .confirmationDialog("确定清空长期记忆？", isPresented: $confirmClearMemory, titleVisibility: .visible) {
            Button("清空", role: .destructive) { vm.clearMemory(); dismiss() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会删除 agent 记住的关于你的所有事实与画像，不可恢复。")
        }
    }

    private func rowButton(_ title: String, _ icon: String, _ tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).foregroundStyle(tint).frame(width: 24)
                Text(title).foregroundStyle(tint)
                Spacer()
            }
            .padding(.horizontal, 14).padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private static func relative(_ date: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.unitsStyle = .short
        return f.localizedString(for: date, relativeTo: Date())
    }
}
