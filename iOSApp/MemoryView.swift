import SwiftUI

/// 记忆查看 / 编辑界面。
///
/// 让 agent 的长期记忆「透明可控」——你能看到它记住了你什么、能手动改画像、删事实。
/// 这对应 Hermes 把记忆存成用户可读可改的 USER.md / MEMORY.md 文件的设计，
/// 也是隐私与信任的关键：记忆不是黑盒。
struct MemoryView: View {
    @Environment(\.dismiss) private var dismiss
    let vm: AgentViewModel

    @State private var profile: String = ""
    @State private var facts: [String] = []
    @State private var profileDirty = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("这是 \(agentKnowsYou) 对你的长期了解。它会随对话自动积累，你也可以在这里修改或删除。")
                        .font(.footnote).foregroundStyle(.secondary)
                }

                Section("用户画像") {
                    TextEditor(text: $profile)
                        .frame(minHeight: 120)
                        .onChange(of: profile) { _ in profileDirty = true }
                    if profileDirty {
                        Button("保存画像") {
                            vm.saveMemoryProfile(profile)
                            profileDirty = false
                        }
                    }
                    if profile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !profileDirty {
                        Text("还没有形成画像。多聊几轮，agent 会自动归纳。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                Section("记住的事实（\(facts.count)）") {
                    if facts.isEmpty {
                        Text("暂无。对话中提到关于你的稳定信息时，会被自动记下。")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        ForEach(facts, id: \.self) { fact in
                            Text(fact)
                        }
                        .onDelete { idx in
                            idx.map { facts[$0] }.forEach { vm.removeMemoryFact($0) }
                            reload()
                        }
                    }
                }
            }
            .navigationTitle("Agent 的记忆")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        if profileDirty { vm.saveMemoryProfile(profile) }
                        dismiss()
                    }
                }
            }
            .onAppear(perform: reload)
        }
    }

    private var agentKnowsYou: String { "这个 agent" }

    private func reload() {
        profile = vm.memoryProfile()
        facts = vm.memoryFacts()
        profileDirty = false
    }
}
