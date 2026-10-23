import Foundation

/// 读取结构化求职档案。填招聘网站申请表前应先调它，不要靠聊天印象编造联系方式。
public struct GetCareerProfileTool: Tool {
    private let store: CareerProfileStore

    public init(store: CareerProfileStore) {
        self.store = store
    }

    public let name = "get_career_profile"
    public let description = """
    读取用户的结构化求职档案（姓名、联系方式、教育、工作、项目、技能、求职偏好、自我介绍）。\
    在招聘网站填申请表、写求职信、或核对「我是谁」时使用。返回 Markdown + JSON。
    """
    public let parametersSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object([:]),
    ])

    public func execute(arguments: [String: JSONValue]) async throws -> ToolResult {
        let profile = store.load()
        if profile.isEmpty {
            let gaps = CareerProfile().gapLabels().joined(separator: "、")
            return ToolResult(text: "求职档案是空的。【待补全】\(gaps)。请 read_document 读简历，或向用户提问；每得到一项就立刻 update_career_profile。不要编造。")
        }
        return ToolResult(text: """
        \(profile.asMarkdown())

        ```json
        \(profile.asJSON())
        ```
        """)
    }
}

/// 把简历提取结果或用户刚回答的字段写入求职档案。只写用户明确给出的内容。
public struct UpdateCareerProfileTool: Tool {
    private let store: CareerProfileStore

    public init(store: CareerProfileStore) {
        self.store = store
    }

    public let name = "update_career_profile"
    public let description = """
    把字段写入用户的结构化求职档案并立即记住。用户刚回答的空缺、或简历里明确出现的字段，答完就调用，不要攒着不问。\
    传入一段 JSON（只需包含要改的字段；education/work/projects/skills 一旦出现则整段替换）。禁止写入猜测。
    """

    public var parametersSchema: JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object([
                "patch": .object([
                    "type": .string("string"),
                    "description": .string("""
                    局部更新 JSON。可用字段：fullName, phone, email, city, availableFrom, github, portfolio, \
                    targetRoles, expectedSalary, willingToRelocate, selfIntro, leavingReason, \
                    skills[], certificates[], education[{school,major,degree,start,end,highlights}], \
                    work[{company,title,start,end,highlights}], projects[{name,role,link,highlights}]。\
                    空字符串表示不改该项。
                    """),
                ]),
            ]),
            "required": .array([.string("patch")]),
        ])
    }

    public func execute(arguments: [String: JSONValue]) async throws -> ToolResult {
        guard let patch = arguments["patch"]?.stringValue else {
            throw ToolError.missingArgument("patch")
        }
        do {
            let profile = try store.update(patchJSON: patch)
            return ToolResult(text: "已更新求职档案。当前内容：\n\(profile.asMarkdown())")
        } catch {
            return ToolResult(text: "更新失败：\(error.localizedDescription)。请传入合法 JSON，例如 {\"fullName\":\"张三\",\"phone\":\"13800000000\"}。")
        }
    }
}
