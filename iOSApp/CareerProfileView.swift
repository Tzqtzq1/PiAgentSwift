import SwiftUI
import UniformTypeIdentifiers
import PiAgentKit

/// 求职档案编辑页。结构化字段给 agent 填招聘表用，和「记忆」里的散文画像分开。
struct CareerProfileView: View {
    @Environment(\.dismiss) private var dismiss
    let vm: AgentViewModel
    var onKickoff: () -> Void = {}

    @State private var profile = CareerProfile()
    @State private var skillsText = ""
    @State private var certsText = ""
    @State private var dirty = false
    @State private var confirmClear = false
    @State private var showResumePicker = false
    @State private var importError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("填招聘网站申请表时，agent 会读这份档案。缺的字段会先问你，再记住。提交按钮永远由你自己点。")
                        .font(.footnote).foregroundStyle(.secondary)
                    ProgressView(value: profile.completeness)
                    Text("完整度 \(Int(profile.completeness * 100))% · 当前模型 \(vm.cloudModelName)")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section("让 Agent 帮你填") {
                    Button {
                        persist()
                        showResumePicker = true
                    } label: {
                        Label("上传简历，提取并补全", systemImage: "doc.badge.arrow.up")
                    }
                    Button {
                        kickoff(AgentViewModel.careerIntakePrompt(hasResume: false))
                    } label: {
                        Label("问答补全空缺字段", systemImage: "text.bubble")
                    }
                    Text("会用你登录配置的云端模型提问；简历里没有的、表单上又要的，会问你并写入档案。")
                        .font(.caption2).foregroundStyle(.secondary)
                    if let importError {
                        Text(importError).font(.caption).foregroundStyle(.red)
                    }
                }

                Section("身份") {
                    field("姓名", $profile.fullName)
                    field("手机", $profile.phone)
                    field("邮箱", $profile.email)
                    field("城市", $profile.city)
                    field("到岗时间", $profile.availableFrom)
                    field("GitHub", $profile.github)
                    field("作品集", $profile.portfolio)
                }

                Section("教育") {
                    ForEach($profile.education) { $item in
                        VStack(alignment: .leading, spacing: 6) {
                            field("学校", $item.school)
                            field("专业", $item.major)
                            field("学历", $item.degree)
                            HStack {
                                field("开始", $item.start)
                                field("结束", $item.end)
                            }
                            field("亮点", $item.highlights)
                        }
                    }
                    .onDelete { profile.education.remove(atOffsets: $0); markDirty() }
                    Button("添加学历") {
                        profile.education.append(EducationEntry())
                        markDirty()
                    }
                }

                Section("工作经历") {
                    ForEach($profile.work) { $item in
                        VStack(alignment: .leading, spacing: 6) {
                            field("公司", $item.company)
                            field("职位", $item.title)
                            HStack {
                                field("开始", $item.start)
                                field("结束", $item.end)
                            }
                            field("业绩/职责", $item.highlights)
                        }
                    }
                    .onDelete { profile.work.remove(atOffsets: $0); markDirty() }
                    Button("添加工作") {
                        profile.work.append(WorkEntry())
                        markDirty()
                    }
                }

                Section("项目") {
                    ForEach($profile.projects) { $item in
                        VStack(alignment: .leading, spacing: 6) {
                            field("名称", $item.name)
                            field("角色", $item.role)
                            field("链接", $item.link)
                            field("说明", $item.highlights)
                        }
                    }
                    .onDelete { profile.projects.remove(atOffsets: $0); markDirty() }
                    Button("添加项目") {
                        profile.projects.append(ProjectEntry())
                        markDirty()
                    }
                }

                Section("技能与证书") {
                    TextField("技能（逗号或顿号分隔）", text: $skillsText)
                    TextField("证书（逗号或顿号分隔）", text: $certsText)
                }

                Section("求职偏好") {
                    field("意向岗位", $profile.targetRoles)
                    field("期望薪资", $profile.expectedSalary)
                    field("是否接受调动/出差", $profile.willingToRelocate)
                }

                Section("常用回答") {
                    Text("自我介绍").font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $profile.selfIntro).frame(minHeight: 88)
                    Text("离职原因").font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $profile.leavingReason).frame(minHeight: 64)
                }

                Section {
                    Button("清空求职档案", role: .destructive) { confirmClear = true }
                }
            }
            .navigationTitle("求职档案")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { persist(); dismiss() }
                }
            }
            .onAppear(perform: reload)
            .onDisappear { if dirty { persist() } }
            .onChange(of: profile) { _ in dirty = true }
            .onChange(of: skillsText) { _ in dirty = true }
            .onChange(of: certsText) { _ in dirty = true }
            .fileImporter(
                isPresented: $showResumePicker,
                allowedContentTypes: Self.resumeTypes,
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    persist()
                    if vm.importDocument(from: url) == nil {
                        importError = "无法读取这份文件，请换 PDF / Word / 文本再试。"
                        return
                    }
                    importError = nil
                    kickoff(AgentViewModel.careerIntakePrompt(hasResume: true))
                case .failure(let err):
                    importError = err.localizedDescription
                }
            }
            .alert("清空求职档案？", isPresented: $confirmClear) {
                Button("清空", role: .destructive) {
                    vm.clearCareerProfile()
                    reload()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("长期记忆不会被删，只清空这份结构化档案。")
            }
        }
    }

    private func field(_ title: String, _ text: Binding<String>) -> some View {
        TextField(title, text: text)
    }

    private func markDirty() { dirty = true }

    private func reload() {
        profile = vm.careerProfile()
        skillsText = profile.skills.joined(separator: "、")
        certsText = profile.certificates.joined(separator: "、")
        dirty = false
    }

    private func persist() {
        profile.skills = Self.splitList(skillsText)
        profile.certificates = Self.splitList(certsText)
        vm.saveCareerProfile(profile)
        dirty = false
    }

    private func kickoff(_ prompt: String) {
        persist()
        vm.input = prompt
        dismiss()
        onKickoff()
    }

    private static func splitList(_ raw: String) -> [String] {
        raw.split { $0 == "、" || $0 == "," || $0 == "，" || $0 == ";" || $0 == "；" }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static var resumeTypes: [UTType] {
        var types: [UTType] = [.pdf, .plainText, .rtf, .image]
        for ext in ["docx", "doc", "pages", "txt", "md"] {
            if let t = UTType(filenameExtension: ext) { types.append(t) }
        }
        return types
    }
}
