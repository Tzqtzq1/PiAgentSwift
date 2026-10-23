import SwiftUI

/// 登录页：设定你的身份 + 你的 agent 的人设 + 模型配置。
/// 「登录」= 唤醒你的专属 agent。
struct LoginView: View {
    @EnvironmentObject var app: AppState

    @State private var userName = ""
    @State private var agentName = "Pi"
    @State private var persona = "一个专属的私人助理，简洁、可靠、会用工具办事。"
    @State private var baseURL = "https://api.deepseek.com/v1"
    @State private var apiKey = ""
    @State private var model = "deepseek-chat"

    @State private var showAdvanced = false

    private var canLogin: Bool {
        let hasName = !userName.trimmingCharacters(in: .whitespaces).isEmpty
        return hasName && !apiKey.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        ZStack {
            AnimatedBlueGradient()

            ScrollView {
                VStack(spacing: 24) {
                    // Logo 区
                    VStack(spacing: 8) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 56))
                            .foregroundStyle(.white)
                        Text("唤醒你的 Agent")
                            .font(.largeTitle.bold())
                            .foregroundStyle(.white)
                        Text("登录后，整个 App 就是你的专属助理")
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .padding(.top, 60)

                    // 表单卡片
                    VStack(spacing: 16) {
                        field("你的名字", text: $userName, placeholder: "例如：Tao")
                        field("Agent 名字", text: $agentName, placeholder: "给你的助理起个名")

                        VStack(alignment: .leading, spacing: 6) {
                            Text("人设 / 职责").font(.caption).foregroundStyle(.secondary)
                            TextField("这个 agent 该是什么样", text: $persona, axis: .vertical)
                                .textFieldStyle(.roundedBorder)
                                .lineLimit(2...4)
                        }

                        DisclosureGroup("模型配置", isExpanded: $showAdvanced) {
                            VStack(spacing: 12) {
                                field("Base URL", text: $baseURL, placeholder: "如 https://api.deepseek.com/v1", autoLower: true)
                                secureField("API Key", text: $apiKey)
                                field("Model", text: $model, placeholder: "如 deepseek-chat", autoLower: true)
                                Text("默认走 DeepSeek。也可改成 Qwen / Kimi / 本地 Ollama 等任意 OpenAI 兼容端点。登录后可在会话面板切换端侧本地模型。")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            .padding(.top, 8)
                        }
                        .tint(Theme.primary)
                    }
                    .padding()
                    .background(.regularMaterial)
                    .clipShape(RoundedRectangle(cornerRadius: 20))
                    .padding(.horizontal)

                    // 登录按钮
                    Button {
                        app.login(
                            identity: .init(userName: userName.trimmingCharacters(in: .whitespaces),
                                            agentName: agentName.isEmpty ? "Pi" : agentName,
                                            persona: persona),
                            config: .init(baseURL: baseURL, apiKey: apiKey, model: model)
                        )
                    } label: {
                        Text("进入")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding()
                            .background(canLogin ? Color.white : Color.white.opacity(0.4))
                            .foregroundStyle(canLogin ? Theme.primary : .white.opacity(0.6))
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                    }
                    .disabled(!canLogin)
                    .padding(.horizontal)

                    if !canLogin {
                        Text("请至少填写「你的名字」和「API Key」")
                            .font(.caption).foregroundStyle(.white.opacity(0.85))
                    }
                    Spacer(minLength: 40)
                }
            }
        }
        .onAppear {
            // 若之前登录过，预填上次身份，方便重新进入
            userName = app.identity.userName
            agentName = app.identity.agentName
            persona = app.identity.persona
            baseURL = app.config.baseURL
            apiKey = app.config.apiKey
            model = app.config.model
        }
    }

    // MARK: 小组件

    private func field(_ label: String, text: Binding<String>, placeholder: String = "", autoLower: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            TextField(placeholder, text: text)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled(autoLower)
                .textInputAutocapitalization(autoLower ? .never : .sentences)
        }
    }

    private func secureField(_ label: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            SecureField(label, text: text)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
        }
    }
}
