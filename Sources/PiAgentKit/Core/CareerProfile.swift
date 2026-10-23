import Foundation

/// 结构化求职档案。和 MemoryStore 的散文画像分开：填招聘表需要字段级数据，不能靠聊天摘要碰运气。
public struct CareerProfile: Codable, Equatable, Sendable {
    public var fullName: String
    public var phone: String
    public var email: String
    public var city: String
    public var availableFrom: String
    public var github: String
    public var portfolio: String
    public var education: [EducationEntry]
    public var work: [WorkEntry]
    public var projects: [ProjectEntry]
    public var skills: [String]
    public var certificates: [String]
    public var targetRoles: String
    public var expectedSalary: String
    public var willingToRelocate: String
    public var selfIntro: String
    public var leavingReason: String

    public init(
        fullName: String = "",
        phone: String = "",
        email: String = "",
        city: String = "",
        availableFrom: String = "",
        github: String = "",
        portfolio: String = "",
        education: [EducationEntry] = [],
        work: [WorkEntry] = [],
        projects: [ProjectEntry] = [],
        skills: [String] = [],
        certificates: [String] = [],
        targetRoles: String = "",
        expectedSalary: String = "",
        willingToRelocate: String = "",
        selfIntro: String = "",
        leavingReason: String = ""
    ) {
        self.fullName = fullName
        self.phone = phone
        self.email = email
        self.city = city
        self.availableFrom = availableFrom
        self.github = github
        self.portfolio = portfolio
        self.education = education
        self.work = work
        self.projects = projects
        self.skills = skills
        self.certificates = certificates
        self.targetRoles = targetRoles
        self.expectedSalary = expectedSalary
        self.willingToRelocate = willingToRelocate
        self.selfIntro = selfIntro
        self.leavingReason = leavingReason
    }

    public var isEmpty: Bool {
        fullName.trimmed.isEmpty && phone.trimmed.isEmpty && email.trimmed.isEmpty
            && education.isEmpty && work.isEmpty && skills.isEmpty && selfIntro.trimmed.isEmpty
    }

    /// 0...1，供设置页显示完整度。姓名/联系方式/一段教育或工作算核心。
    public var completeness: Double {
        var score = 0.0
        if !fullName.trimmed.isEmpty { score += 1 }
        if !phone.trimmed.isEmpty { score += 1 }
        if !email.trimmed.isEmpty { score += 1 }
        if !city.trimmed.isEmpty { score += 0.5 }
        if !education.isEmpty { score += 1 }
        if !work.isEmpty { score += 1 }
        if !skills.isEmpty { score += 0.5 }
        if !selfIntro.trimmed.isEmpty { score += 0.5 }
        if !targetRoles.trimmed.isEmpty { score += 0.5 }
        return min(1, score / 7.0)
    }

    public mutating func merge(_ patch: CareerProfilePatch) {
        func take(_ value: String?) -> String? {
            guard let value else { return nil }
            let t = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        if let v = take(patch.fullName) { fullName = v }
        if let v = take(patch.phone) { phone = v }
        if let v = take(patch.email) { email = v }
        if let v = take(patch.city) { city = v }
        if let v = take(patch.availableFrom) { availableFrom = v }
        if let v = take(patch.github) { github = v }
        if let v = take(patch.portfolio) { portfolio = v }
        if let v = take(patch.targetRoles) { targetRoles = v }
        if let v = take(patch.expectedSalary) { expectedSalary = v }
        if let v = take(patch.willingToRelocate) { willingToRelocate = v }
        if let v = take(patch.selfIntro) { selfIntro = v }
        if let v = take(patch.leavingReason) { leavingReason = v }
        if let education = patch.education { self.education = education }
        if let work = patch.work { self.work = work }
        if let projects = patch.projects { self.projects = projects }
        if let skills = patch.skills {
            self.skills = skills.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        if let certificates = patch.certificates {
            self.certificates = certificates.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
    }

    public func asJSON() -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(self), let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }

    /// 注入 system prompt / 工具返回的可读块。空字段不输出。
    public func asMarkdown() -> String {
        var lines: [String] = []
        func row(_ label: String, _ value: String) {
            let t = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty { lines.append("- \(label)：\(t)") }
        }
        row("姓名", fullName)
        row("手机", phone)
        row("邮箱", email)
        row("城市", city)
        row("到岗时间", availableFrom)
        row("GitHub", github)
        row("作品集", portfolio)
        row("意向岗位", targetRoles)
        row("期望薪资", expectedSalary)
        row("是否接受调动", willingToRelocate)
        if !education.isEmpty {
            lines.append("【教育】")
            for e in education {
                let bits = [e.school, e.degree, e.major, [e.start, e.end].filter { !$0.isEmpty }.joined(separator: "–")]
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                var line = "- " + bits.joined(separator: " · ")
                if !e.highlights.trimmed.isEmpty { line += "。\(e.highlights.trimmed)" }
                lines.append(line)
            }
        }
        if !work.isEmpty {
            lines.append("【工作经历】")
            for w in work {
                let bits = [w.company, w.title, [w.start, w.end].filter { !$0.isEmpty }.joined(separator: "–")]
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                var line = "- " + bits.joined(separator: " · ")
                if !w.highlights.trimmed.isEmpty { line += "。\(w.highlights.trimmed)" }
                lines.append(line)
            }
        }
        if !projects.isEmpty {
            lines.append("【项目】")
            for p in projects {
                let bits = [p.name, p.role, p.link]
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                var line = "- " + bits.joined(separator: " · ")
                if !p.highlights.trimmed.isEmpty { line += "。\(p.highlights.trimmed)" }
                lines.append(line)
            }
        }
        if !skills.isEmpty { lines.append("- 技能：" + skills.joined(separator: "、")) }
        if !certificates.isEmpty { lines.append("- 证书：" + certificates.joined(separator: "、")) }
        row("自我介绍", selfIntro)
        row("离职原因", leavingReason)
        let gaps = gapLabels()
        if !gaps.isEmpty {
            lines.append("【待补全】" + gaps.joined(separator: "、"))
        }
        return lines.joined(separator: "\n")
    }

    /// 填表或问答时优先问这些空缺。只列对投递有用的核心项。
    public func gapLabels() -> [String] {
        var gaps: [String] = []
        if fullName.trimmed.isEmpty { gaps.append("姓名") }
        if phone.trimmed.isEmpty { gaps.append("手机") }
        if email.trimmed.isEmpty { gaps.append("邮箱") }
        if city.trimmed.isEmpty { gaps.append("城市") }
        if availableFrom.trimmed.isEmpty { gaps.append("到岗时间") }
        if education.isEmpty { gaps.append("教育经历") }
        if work.isEmpty { gaps.append("工作经历") }
        if skills.isEmpty { gaps.append("技能") }
        if targetRoles.trimmed.isEmpty { gaps.append("意向岗位") }
        if expectedSalary.trimmed.isEmpty { gaps.append("期望薪资") }
        if selfIntro.trimmed.isEmpty { gaps.append("自我介绍") }
        if leavingReason.trimmed.isEmpty { gaps.append("离职原因") }
        return gaps
    }
}

public struct EducationEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var school: String
    public var major: String
    public var degree: String
    public var start: String
    public var end: String
    public var highlights: String

    public init(id: UUID = UUID(), school: String = "", major: String = "", degree: String = "",
                start: String = "", end: String = "", highlights: String = "") {
        self.id = id
        self.school = school
        self.major = major
        self.degree = degree
        self.start = start
        self.end = end
        self.highlights = highlights
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        school = try c.decodeIfPresent(String.self, forKey: .school) ?? ""
        major = try c.decodeIfPresent(String.self, forKey: .major) ?? ""
        degree = try c.decodeIfPresent(String.self, forKey: .degree) ?? ""
        start = try c.decodeIfPresent(String.self, forKey: .start) ?? ""
        end = try c.decodeIfPresent(String.self, forKey: .end) ?? ""
        highlights = try c.decodeIfPresent(String.self, forKey: .highlights) ?? ""
    }
}

public struct WorkEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var company: String
    public var title: String
    public var start: String
    public var end: String
    public var highlights: String

    public init(id: UUID = UUID(), company: String = "", title: String = "",
                start: String = "", end: String = "", highlights: String = "") {
        self.id = id
        self.company = company
        self.title = title
        self.start = start
        self.end = end
        self.highlights = highlights
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        company = try c.decodeIfPresent(String.self, forKey: .company) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        start = try c.decodeIfPresent(String.self, forKey: .start) ?? ""
        end = try c.decodeIfPresent(String.self, forKey: .end) ?? ""
        highlights = try c.decodeIfPresent(String.self, forKey: .highlights) ?? ""
    }
}

public struct ProjectEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var role: String
    public var link: String
    public var highlights: String

    public init(id: UUID = UUID(), name: String = "", role: String = "",
                link: String = "", highlights: String = "") {
        self.id = id
        self.name = name
        self.role = role
        self.link = link
        self.highlights = highlights
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        role = try c.decodeIfPresent(String.self, forKey: .role) ?? ""
        link = try c.decodeIfPresent(String.self, forKey: .link) ?? ""
        highlights = try c.decodeIfPresent(String.self, forKey: .highlights) ?? ""
    }
}

/// 局部更新。空字符串表示「这项不改」；数组一旦出现则整段替换。
public struct CareerProfilePatch: Codable, Equatable, Sendable {
    public var fullName: String?
    public var phone: String?
    public var email: String?
    public var city: String?
    public var availableFrom: String?
    public var github: String?
    public var portfolio: String?
    public var education: [EducationEntry]?
    public var work: [WorkEntry]?
    public var projects: [ProjectEntry]?
    public var skills: [String]?
    public var certificates: [String]?
    public var targetRoles: String?
    public var expectedSalary: String?
    public var willingToRelocate: String?
    public var selfIntro: String?
    public var leavingReason: String?

    public init(
        fullName: String? = nil, phone: String? = nil, email: String? = nil, city: String? = nil,
        availableFrom: String? = nil, github: String? = nil, portfolio: String? = nil,
        education: [EducationEntry]? = nil, work: [WorkEntry]? = nil, projects: [ProjectEntry]? = nil,
        skills: [String]? = nil, certificates: [String]? = nil, targetRoles: String? = nil,
        expectedSalary: String? = nil, willingToRelocate: String? = nil,
        selfIntro: String? = nil, leavingReason: String? = nil
    ) {
        self.fullName = fullName
        self.phone = phone
        self.email = email
        self.city = city
        self.availableFrom = availableFrom
        self.github = github
        self.portfolio = portfolio
        self.education = education
        self.work = work
        self.projects = projects
        self.skills = skills
        self.certificates = certificates
        self.targetRoles = targetRoles
        self.expectedSalary = expectedSalary
        self.willingToRelocate = willingToRelocate
        self.selfIntro = selfIntro
        self.leavingReason = leavingReason
    }
}

/// 每用户一份 JSON。填表时由 get_career_profile 读取，设置页可手改。
public struct CareerProfileStore: Sendable {
    private let directory: URL
    private let userId: String

    public init(userId: String, directory: URL? = nil) {
        self.userId = userId.isEmpty ? "guest" : userId.replacingOccurrences(of: "/", with: "_")
        if let directory {
            self.directory = directory
        } else {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            self.directory = docs.appendingPathComponent("PiAgentCareer", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    private var fileURL: URL {
        directory.appendingPathComponent("\(userId).career.json")
    }

    public func load() -> CareerProfile {
        guard let data = try? Data(contentsOf: fileURL) else { return CareerProfile() }
        return (try? JSONDecoder().decode(CareerProfile.self, from: data)) ?? CareerProfile()
    }

    public func save(_ profile: CareerProfile) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(profile) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    public func update(patchJSON: String) throws -> CareerProfile {
        let trimmed = patchJSON.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CareerProfileError.emptyPatch }
        guard let data = trimmed.data(using: .utf8) else { throw CareerProfileError.invalidJSON }
        let patch: CareerProfilePatch
        do {
            patch = try JSONDecoder().decode(CareerProfilePatch.self, from: data)
        } catch {
            throw CareerProfileError.invalidJSON
        }
        var profile = load()
        profile.merge(patch)
        save(profile)
        return profile
    }

    public func clear() {
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// 注入 system prompt。空档案给一句提示，避免模型瞎编联系方式。
    public func buildPromptBlock() -> String {
        let profile = load()
        if profile.isEmpty {
            return """


            <career_profile>
            求职档案目前是空的。请用 read_document 读用户上传的简历，或 load_skill("career-intake") 向用户提问补全；用户每答一项就立刻 update_career_profile。不要编造姓名、手机、邮箱、学历或工作经历。
            </career_profile>
            """
        }
        return """


        <career_profile>
        用户的结构化求职档案（填申请表时以此为准，缺的字段留空并告知用户，禁止编造）：
        \(profile.asMarkdown())
        填申请表时：档案里有的直接填；没有的先问用户（每次最多 3 项），用户回答后立刻 update_career_profile 记住，再继续填。禁止编造，禁止点击「提交 / 投递 / 发送」。
        </career_profile>
        """
    }
}

public enum CareerProfileError: Error, LocalizedError {
    case emptyPatch
    case invalidJSON
    public var errorDescription: String? {
        switch self {
        case .emptyPatch: return "patch 不能为空"
        case .invalidJSON: return "patch 不是合法的求职档案 JSON"
        }
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
