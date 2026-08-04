import Foundation
import PiAgentKit

/// 把 agent 从 Boss 页面抓到的岗位回填到招聘页（BossJobStore，累加、去重、上限 44）。
///
/// 配合流程：agent 用 browser_eval 读 Boss 职位卡片 → 整理成 JSON → 调 save_jobs 回填。
/// 这样招聘页展示的是不断累积的真实岗位，而不是每次清空。
struct SaveJobsTool: Tool {
    let name = "save_jobs"
    let description = """
    把从招聘网站（如 Boss直聘）页面抓取到的岗位保存到 App 的招聘页。\
    当你用 browser_eval 读取到职位列表后，用本工具回填。会自动去重、累加，最多保留 44 条。
    """
    var permission: ToolPermission { .allow }

    var parametersSchema: JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object([
                "jobs": .object([
                    "type": .string("array"),
                    "description": .string("岗位数组，每项含 title(岗位名), company(公司), salary(薪资), location(地点), url(详情链接,可选), tags(要求/标签,可选)"),
                    "items": .object([
                        "type": .string("object"),
                        "properties": .object([
                            "title": .object(["type": .string("string")]),
                            "company": .object(["type": .string("string")]),
                            "salary": .object(["type": .string("string")]),
                            "location": .object(["type": .string("string")]),
                            "url": .object(["type": .string("string")]),
                            "tags": .object(["type": .string("string")]),
                        ]),
                        "required": .array([.string("title")]),
                    ]),
                ]),
            ]),
            "required": .array([.string("jobs")]),
        ])
    }

    func execute(arguments: [String: JSONValue]) async throws -> ToolResult {
        guard case let .array(arr)? = arguments["jobs"], !arr.isEmpty else {
            throw ToolError.missingArgument("jobs")
        }
        var items: [JobItem] = []
        for v in arr {
            guard case let .object(obj) = v else { continue }
            let title = obj["title"]?.stringValue ?? ""
            guard !title.isEmpty else { continue }
            items.append(JobItem(
                id: obj["url"]?.stringValue ?? UUID().uuidString,
                title: title,
                company: obj["company"]?.stringValue ?? "",
                url: obj["url"]?.stringValue ?? "",
                location: obj["location"]?.stringValue ?? "",
                category: obj["tags"]?.stringValue ?? "",
                jobType: "",
                salary: obj["salary"]?.stringValue ?? "",
                descriptionHTML: obj["tags"]?.stringValue ?? "",
                publishedAt: nil,
                companyLogo: ""
            ))
        }
        guard !items.isEmpty else { return ToolResult(text: "没有可保存的有效岗位（缺少 title）。") }
        let saved = items
        await MainActor.run { BossJobStore.shared.merge(saved) }
        let total = await MainActor.run { BossJobStore.shared.jobs.count }
        return ToolResult(text: "已保存 \(items.count) 个岗位到招聘页，当前累计 \(total) 条（上限 44）。")
    }
}
