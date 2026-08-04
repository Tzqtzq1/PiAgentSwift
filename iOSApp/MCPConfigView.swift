import SwiftUI

/// MCP server 配置界面：添加/删除远程 MCP 端点。
/// 保存后回调 onSave，让 agent 重新加载工具。
struct MCPConfigView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    let onSave: ([AppState.MCPServerConfig]) -> Void

    @State private var newName = ""
    @State private var newURL = ""
    @State private var newAuth = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("已连接的 MCP Server") {
                    if app.mcpServers.isEmpty {
                        Text("还没有配置 MCP server").foregroundStyle(.secondary)
                    } else {
                        ForEach(app.mcpServers) { server in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(server.name).font(.headline)
                                Text(server.url).font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                        }
                        .onDelete { idx in
                            idx.map { app.mcpServers[$0].id }.forEach { app.removeMCPServer(id: $0) }
                            onSave(app.mcpServers)
                        }
                    }
                }

                Section("添加 MCP Server") {
                    TextField("名称（如 GitHub）", text: $newName)
                    TextField("URL（Streamable HTTP 端点）", text: $newURL)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                    TextField("Authorization（可选，如 Bearer xxx）", text: $newAuth)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    Button("添加") {
                        let name = newName.trimmingCharacters(in: .whitespaces)
                        let url = newURL.trimmingCharacters(in: .whitespaces)
                        guard !url.isEmpty, URL(string: url) != nil else { return }
                        app.addMCPServer(.init(
                            name: name.isEmpty ? url : name,
                            url: url,
                            authHeader: newAuth.trimmingCharacters(in: .whitespaces)
                        ))
                        onSave(app.mcpServers)
                        newName = ""; newURL = ""; newAuth = ""
                    }
                    .disabled(newURL.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                Section {
                    Text("MCP（Model Context Protocol）让 agent 接入外部工具。iOS 上仅支持远程 URL 型（Streamable HTTP）——本地进程型（stdio）被沙箱禁止。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("MCP 工具")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
