import SwiftUI

/// 本地模型管理界面：下载 GGUF 到沙箱、查看已装、删除、选默认。
///
/// 入口：主菜单「管理本地模型」。下载完成后，模型名（不含 .gguf）即 config.localModelId。
struct ModelManagerView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = ModelStore.shared

    @State private var customURL = ""
    @State private var customName = ""

    var body: some View {
        NavigationStack {
            Form {
                if let d = store.downloading {
                    downloadingSection(d)
                }

                installedSection

                presetSection

                customSection

                if !store.status.isEmpty {
                    Section { Text(store.status).font(.footnote).foregroundStyle(.secondary) }
                }

                Section {
                    Text("模型完全在 iPhone 本地运行（llama.cpp + Metal），下载后可离线使用。建议先用最小的 0.5B 试跑。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("本地模型")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    // MARK: 下载中

    private func downloadingSection(_ d: ModelStore.DownloadState) -> some View {
        Section("下载中") {
            VStack(alignment: .leading, spacing: 8) {
                Text(d.name).font(.subheadline.weight(.medium))
                ProgressView(value: d.total > 0 ? d.fraction : nil) {
                    HStack {
                        Text("\(d.receivedText) / \(d.totalText)")
                        Spacer()
                        if d.total > 0 { Text("\(Int(d.fraction * 100))%") }
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                .tint(Theme.primary)
                Button(role: .destructive) { store.cancelDownload() } label: {
                    Label("取消下载", systemImage: "xmark.circle")
                }
                .font(.footnote)
            }
        }
    }

    // MARK: 已安装

    private var installedSection: some View {
        Section("已安装") {
            if store.installed.isEmpty {
                Text("还没有本地模型。从下面选一个下载。")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                ForEach(store.installed) { m in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.name).font(.subheadline)
                            Text(m.sizeText).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if app.config.localModelId == m.name && app.config.useLocalMLX {
                            Label("默认", systemImage: "checkmark.circle.fill")
                                .labelStyle(.iconOnly).foregroundStyle(Theme.primary)
                        } else {
                            Button("设为默认") { setDefault(m.name) }
                                .font(.caption).buttonStyle(.borderless)
                        }
                    }
                    .swipeActions {
                        Button(role: .destructive) { store.delete(m) } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                }
            }
        }
    }

    // MARK: 推荐模型

    private var presetSection: some View {
        Section("推荐模型（一键下载）") {
            ForEach(store.presets) { p in
                let isInstalled = store.installed.contains { $0.name == p.name }
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.title).font(.subheadline)
                        Text(p.note).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if isInstalled {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Button {
                            store.startDownload(from: p.url, name: p.name)
                        } label: {
                            Image(systemName: "arrow.down.circle")
                        }
                        .buttonStyle(.borderless)
                        .disabled(store.downloading != nil)
                    }
                }
            }
        }
    }

    // MARK: 自定义链接

    private var customSection: some View {
        Section("自定义 GGUF 链接") {
            TextField("粘贴 .gguf 直链", text: $customURL)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
            TextField("保存名（可选，留空自动取文件名）", text: $customName)
                .autocorrectionDisabled().textInputAutocapitalization(.never)
            Button {
                let n = customName.trimmingCharacters(in: .whitespaces)
                store.startDownload(from: customURL, name: n.isEmpty ? nil : n)
                customURL = ""; customName = ""
            } label: {
                Label("下载", systemImage: "arrow.down.circle")
            }
            .disabled(customURL.trimmingCharacters(in: .whitespaces).isEmpty || store.downloading != nil)
        }
    }

    private func setDefault(_ name: String) {
        var cfg = app.config
        cfg.useLocalMLX = true
        cfg.localModelId = name
        app.config = cfg
        app.saveConfig()
    }
}
