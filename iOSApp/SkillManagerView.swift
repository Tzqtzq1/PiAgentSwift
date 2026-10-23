import SwiftUI

/// Skill 管理界面：贴链接安装 skill，列表管理（开关/删除）。
///
/// 支持链接：单个 SKILL.md 直链、GitHub blob 链接（自动转 raw）、.zip 或 GitHub 仓库链接。
/// 装好的 skill 每个有开关，agent 只加载「开启」的（内置 skill 始终可用）。
struct SkillManagerView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = SkillStore.shared

    @State private var linkText = ""
    @State private var installing = false

    var body: some View {
        NavigationStack {
            Form {
                Section("安装新 Skill") {
                    TextField("贴 SKILL.md 链接 / GitHub 链接 / .zip", text: $linkText)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                    Button {
                        Task {
                            installing = true
                            await store.install(from: linkText)
                            installing = false
                            if store.status == "安装成功" { linkText = "" }
                        }
                    } label: {
                        HStack {
                            if installing { ProgressView().padding(.trailing, 4) }
                            Text(installing ? "安装中…" : "下载并安装")
                        }
                    }
                    .disabled(installing || linkText.trimmingCharacters(in: .whitespaces).isEmpty)
                    if !store.status.isEmpty {
                        Text(store.status)
                            .font(.footnote)
                            .foregroundStyle(store.status.contains("失败") || store.status.contains("无效") ? .red : .secondary)
                    }
                }

                Section("已安装的 Skill（\(store.installed.count)）") {
                    if store.installed.isEmpty {
                        Text("还没有安装 skill。贴个链接装一个试试。")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else {
                        ForEach(store.installed) { skill in
                            VStack(alignment: .leading, spacing: 4) {
                                Toggle(isOn: Binding(
                                    get: { store.isEnabled(skill.name) },
                                    set: { store.toggle(skill.name, on: $0) }
                                )) {
                                    Text(skill.name).font(.headline)
                                }
                                .tint(Theme.primary)
                                if !skill.description.isEmpty {
                                    Text(skill.description)
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .onDelete { idx in
                            idx.map { store.installed[$0] }.forEach { store.delete($0) }
                        }
                    }
                }

                Section {
                    Text("Skill 是给 agent 的「操作手册」。开启的 skill 会出现在 agent 的可用技能清单里，它按需加载使用。内置 skill（web-browsing / job-apply / career-intake）始终可用。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("管理 Skill")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .onAppear { store.refresh() }
            .sheet(isPresented: Binding(
                get: { !store.pendingChoices.isEmpty },
                set: { if !$0 { store.cancelChoices() } }
            )) {
                SkillChoiceSheet()
            }
        }
    }
}

/// 多 skill 选择弹窗：zip/仓库里发现多个 skill 时，勾选要安装的。
struct SkillChoiceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = SkillStore.shared
    @State private var selected: Set<UUID> = []

    var body: some View {
        NavigationStack {
            List {
                Section("这个包里有 \(store.pendingChoices.count) 个 skill，选择要安装的") {
                    ForEach(store.pendingChoices) { choice in
                        Button {
                            if selected.contains(choice.id) { selected.remove(choice.id) }
                            else { selected.insert(choice.id) }
                        } label: {
                            HStack {
                                Image(systemName: selected.contains(choice.id) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected.contains(choice.id) ? Theme.primary : .secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(choice.name).font(.headline).foregroundStyle(.primary)
                                    if !choice.description.isEmpty {
                                        Text(choice.description).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("选择 Skill")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { store.cancelChoices(); dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("安装(\(selected.count))") {
                        let picks = store.pendingChoices.filter { selected.contains($0.id) }
                        store.installChoices(picks)
                        dismiss()
                    }
                    .disabled(selected.isEmpty)
                }
            }
            .onAppear { selected = Set(store.pendingChoices.map { $0.id }) }  // 默认全选
        }
    }
}
