import Foundation
import OSLog
import PiAgentKit
#if canImport(WebKit)
import WebKit
#endif

/// 内嵌浏览器工具。
///
/// 原语：browser_eval / browser_wait。
/// 投递加速：browser_snapshot（弹层优先 + ref）/ browser_fill_form（一次填整表）/ browser_tabs（popup 新标签）。
/// 填申请表不要逐格 eval。

struct BrowserEvalTool: Tool {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "PiAgent",
        category: "BrowserEvalTool"
    )

    let name = "browser_eval"
    let description = """
    在内嵌浏览器（共享同一个带登录态的页面）里执行 JavaScript 并返回结果。
    JS body 可用 await（如 await fetch、等待渲染）。要打开网址就 eval `location.href='https://...'`。\
    window.open 会自动变成新标签，不要再在当前页 load。\
    填申请表请用 browser_snapshot + browser_fill_form，不要逐字段 eval。\
    读正文/点击/滚动，先 load_skill("web-browsing")。返回值请用 return，对象会自动 JSON 化。
    """
    var permission: ToolPermission { .ask }
    var exclusive: Bool { true }

    let maxChars: Int
    init(maxChars: Int = 8000) { self.maxChars = maxChars }

    var parametersSchema: JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object([
                "js": .object([
                    "type": .string("string"),
                    "description": .string("要执行的 JavaScript 函数体（可含 await 和 return）"),
                ]),
            ]),
            "required": .array([.string("js")]),
        ])
    }

    func execute(arguments: [String: JSONValue]) async throws -> ToolResult {
        guard let js = arguments["js"]?.stringValue, !js.isEmpty else {
            throw ToolError.missingArgument("js")
        }
        #if canImport(WebKit)
        Self.logger.info("browser_eval：\(js.count) 字符")
        let result = try await SharedBrowser.shared.evalAsync(js)
        let trimmed = result.count > maxChars ? String(result.prefix(maxChars)) + "\n…（已截断）" : result
        return ToolResult(text: trimmed.isEmpty ? "（无返回值）" : trimmed)
        #else
        throw NSError(domain: "BrowserEvalTool", code: -1,
            userInfo: [NSLocalizedDescriptionKey: "此平台无 WebKit。"])
        #endif
    }
}

struct BrowserWaitTool: Tool {
    let name = "browser_wait"
    let description = "等待内嵌浏览器页面就绪或某元素出现（轮询，就绪即返回）。传 selector 等该 CSS 元素出现；不传则等页面加载完成。操作页面后、读取前用它，避免读到还没渲染的内容。"
    var permission: ToolPermission { .allow }   // 只是等待，无副作用
    var exclusive: Bool { true }

    var parametersSchema: JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object([
                "selector": .object([
                    "type": .string("string"),
                    "description": .string("要等待出现的 CSS 选择器；省略则等页面 readyState=complete"),
                ]),
                "timeout": .object([
                    "type": .string("number"),
                    "description": .string("最长等待秒数，默认 15"),
                ]),
            ]),
        ])
    }

    func execute(arguments: [String: JSONValue]) async throws -> ToolResult {
        #if canImport(WebKit)
        let selector = arguments["selector"]?.stringValue
        let timeout = arguments["timeout"]?.doubleValue ?? 15
        let ok = await SharedBrowser.shared.waitFor(selector: selector, timeout: timeout)
        if ok {
            return ToolResult(text: selector == nil ? "页面已就绪。" : "元素已出现：\(selector!)")
        }
        return ToolResult(text: selector == nil ? "等待超时：页面未就绪。" : "等待超时：未等到元素 \(selector!)。")
        #else
        throw NSError(domain: "BrowserWaitTool", code: -1,
            userInfo: [NSLocalizedDescriptionKey: "此平台无 WebKit。"])
        #endif
    }
}

/// 结构化观察当前页：DOM/ARIA 为主，同时给每个元素返回屏幕方框和滚动容器。
struct BrowserObserveTool: Tool {
    let name = "browser_observe"
    let description = """
    观察当前浏览器页面的完整可操作状态。返回弹层 surface、stateId、可操作元素 elements（ref/role/label/text/bbox/inViewport/scrollRef）、表单字段 fields 和滚动容器 scrollContainers。\
    点击、选择、滚动后必须再观察；操作元素时使用 ref，不要自己猜 CSS。
    """
    var permission: ToolPermission { .allow }
    var exclusive: Bool { true }

    var parametersSchema: JSONValue {
        .object(["type": .string("object"), "properties": .object([:])])
    }

    func execute(arguments: [String: JSONValue]) async throws -> ToolResult {
        #if canImport(WebKit)
        let tabs = await MainActor.run { SharedBrowser.shared.tabSummaryJSON() }
        let observation = try await SharedBrowser.shared.observePage()
        return ToolResult(text: "tabs: \(tabs)\n\(observation)")
        #else
        throw NSError(domain: "BrowserObserveTool", code: -1,
            userInfo: [NSLocalizedDescriptionKey: "此平台无 WebKit。"])
        #endif
    }
}

/// DOM 不足时的端侧视觉兜底：只返回 OCR/矩形框，原始截图不离开设备。
struct BrowserVisualObserveTool: Tool {
    let name = "browser_visual_observe"
    let description = """
    仅当 browser_observe 看不到自绘/canvas 控件、或 DOM 标签语义不足时使用。\
    在端侧截取当前 WebView，用 Apple Vision 返回 OCR 文字、矩形 bbox 和可能的 domRef。原始截图不传给模型。\
    有 domRef 时优先按 ref 操作；只有坐标时才用 browser_action click_point。
    """
    var permission: ToolPermission { .allow }
    var exclusive: Bool { true }

    var parametersSchema: JSONValue {
        .object(["type": .string("object"), "properties": .object([:])])
    }

    func execute(arguments: [String: JSONValue]) async throws -> ToolResult {
        #if canImport(WebKit)
        return ToolResult(text: try await SharedBrowser.shared.visualObserve())
        #else
        throw NSError(domain: "BrowserVisualObserveTool", code: -1,
            userInfo: [NSLocalizedDescriptionKey: "此平台无 WebKit。"])
        #endif
    }
}

/// 有限动作空间：模型选 ref，执行器生成稳定 JS，并返回操作前后是否变化。
struct BrowserActionTool: Tool {
    let name = "browser_action"
    let description = """
    对 browser_observe 返回的 ref 执行一个受控动作：click / type / select / scroll / focus。视觉兜底可用 click_point。\
    每次只做一个动作，然后再 browser_observe 验证。scroll 的 target 用 scrollContainers.ref，默认 viewport；direction 用 up/down。\
    会拦截提交、投递、Apply 类最终按钮。自绘下拉框先 select/click 打开，再 observe 新出现的 option。
    """
    var permission: ToolPermission { .ask }
    var exclusive: Bool { true }

    var parametersSchema: JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object([
                "action": .object(["type": .string("string"), "description": .string("click / type / select / scroll / focus")]),
                "target": .object(["type": .string("string"), "description": .string("元素 ref（e3）或滚动容器 ref（s1/viewport）")]),
                "value": .object(["type": .string("string"), "description": .string("type/select 要写入或选择的值")]),
                "direction": .object(["type": .string("string"), "description": .string("scroll 方向：up / down")]),
                "amount": .object(["type": .string("number"), "description": .string("滚动一屏的比例，默认 0.7")]),
                "x": .object(["type": .string("number"), "description": .string("click_point 的视口 x 坐标")]),
                "y": .object(["type": .string("number"), "description": .string("click_point 的视口 y 坐标")]),
            ]),
            "required": .array([.string("action")]),
        ])
    }

    func execute(arguments: [String: JSONValue]) async throws -> ToolResult {
        let action = arguments["action"]?.stringValue?.lowercased() ?? ""
        guard ["click", "click_point", "type", "select", "scroll", "focus"].contains(action) else {
            return ToolResult(text: "未知 action。用 click / click_point / type / select / scroll / focus。")
        }
        var payload: [String: Any] = ["action": action]
        if let target = arguments["target"]?.stringValue { payload["target"] = target }
        if let value = arguments["value"]?.stringValue { payload["value"] = value }
        if let direction = arguments["direction"]?.stringValue { payload["direction"] = direction }
        if let amount = arguments["amount"]?.doubleValue { payload["amount"] = amount }
        if let x = arguments["x"]?.doubleValue { payload["x"] = x }
        if let y = arguments["y"]?.doubleValue { payload["y"] = y }
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else {
            return ToolResult(text: "动作参数序列化失败。")
        }
        #if canImport(WebKit)
        let result = try await SharedBrowser.shared.performAction(actionJSON: json)
        return ToolResult(text: result)
        #else
        throw NSError(domain: "BrowserActionTool", code: -1,
            userInfo: [NSLocalizedDescriptionKey: "此平台无 WebKit。"])
        #endif
    }
}

/// 把页面字段映射到结构化求职档案，先用确定性规则给出可执行计划。
struct BrowserCareerFormPlanTool: Tool {
    private let store: CareerProfileStore

    init(store: CareerProfileStore) {
        self.store = store
    }

    let name = "browser_plan_career_form"
    let description = """
    读取当前页面字段和求职档案，生成明确的填表计划。返回 fillable（可批量填）、interactive（自绘控件，需单步 action）、missingRequired 和 unmapped。\
    填表时先调用它，直接用 fillable 调 browser_fill_form；不要凭聊天印象猜值。只有 unmapped 才需要模型辅助判断。
    """
    var permission: ToolPermission { .allow }
    var exclusive: Bool { true }

    var parametersSchema: JSONValue {
        .object(["type": .string("object"), "properties": .object([:])])
    }

    func execute(arguments: [String: JSONValue]) async throws -> ToolResult {
        #if canImport(WebKit)
        let observation = try await SharedBrowser.shared.observePage()
        guard let data = observation.data(using: .utf8),
              let page = try? JSONDecoder().decode(ObservedCareerPage.self, from: data) else {
            return ToolResult(text: "页面观察结果无法解析，请改用 browser_observe。")
        }
        let profile = store.load()
        let education = profile.education.first
        let work = profile.work.first
        let mappings: [(key: String, value: String, aliases: [String])] = [
            ("fullName", profile.fullName, ["姓名", "真实姓名", "full name", "name"]),
            ("phone", profile.phone, ["手机号", "手机号码", "联系电话", "电话", "mobile", "phone"]),
            ("email", profile.email, ["邮箱", "电子邮箱", "电子邮件", "email", "e-mail"]),
            ("city", profile.city, ["所在城市", "居住城市", "当前城市", "现居地", "location", "city"]),
            ("availableFrom", profile.availableFrom, ["到岗时间", "可到岗", "入职时间", "available from", "start date"]),
            ("github", profile.github, ["github", "github url", "github 地址"]),
            ("portfolio", profile.portfolio, ["作品集", "个人网站", "portfolio", "website"]),
            ("targetRoles", profile.targetRoles, ["意向岗位", "求职岗位", "应聘职位", "desired role", "position"]),
            ("expectedSalary", profile.expectedSalary, ["期望薪资", "期望薪酬", "期望年薪", "expected salary", "salary"]),
            ("willingToRelocate", profile.willingToRelocate, ["接受调动", "接受异地", "是否接受调动", "relocate", "relocation"]),
            ("selfIntro", profile.selfIntro, ["自我介绍", "个人简介", "个人总结", "summary", "about you"]),
            ("leavingReason", profile.leavingReason, ["离职原因", "离职理由", "reason for leaving"]),
            ("skills", profile.skills.joined(separator: "、"), ["技能", "专业技能", "skills", "skill set"]),
            ("education[0].school", education?.school ?? "", ["学校", "院校", "毕业院校", "school", "university"]),
            ("education[0].major", education?.major ?? "", ["专业", "所学专业", "major", "field of study"]),
            ("education[0].degree", education?.degree ?? "", ["学历", "学位", "最高学历", "degree", "education level"]),
            ("education[0].start", education?.start ?? "", ["入学时间", "教育开始时间", "education start"]),
            ("education[0].end", education?.end ?? "", ["毕业时间", "教育结束时间", "graduation date", "education end"]),
            ("work[0].company", work?.company ?? "", ["公司名称", "工作单位", "雇主", "company", "employer"]),
            ("work[0].title", work?.title ?? "", ["职位名称", "工作职位", "职务", "job title", "title"]),
            ("work[0].start", work?.start ?? "", ["工作开始时间", "employment start"]),
            ("work[0].end", work?.end ?? "", ["工作结束时间", "employment end"]),
        ]

        var fillable: [[String: Any]] = []
        var interactive: [[String: Any]] = []
        var missing: [[String: Any]] = []
        var unmapped: [[String: Any]] = []
        for field in page.fields where field.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            var best: (mapping: (key: String, value: String, aliases: [String]), score: Double)?
            for mapping in mappings {
                let score = Self.matchScore(field: field, aliases: mapping.aliases)
                if score > (best?.score ?? 0) { best = (mapping, score) }
            }
            guard let best, best.score >= 0.84 else {
                unmapped.append(["target": field.ref, "label": field.label, "context": field.context, "type": field.type, "required": field.required])
                continue
            }
            if best.mapping.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if field.required {
                    missing.append(["target": field.ref, "label": field.label, "profileKey": best.mapping.key])
                }
                continue
            }
            let planned: [String: Any] = [
                "target": field.ref,
                "value": best.mapping.value,
                "type": field.type,
                "profileKey": best.mapping.key,
                "confidence": best.score,
                "label": field.label,
            ]
            if field.type == "combobox" && field.tag != "select" {
                interactive.append(planned)
            } else {
                fillable.append(planned)
            }
        }
        let output: [String: Any] = [
            "surface": page.surface,
            "stateId": page.stateId,
            "fillable": Array(fillable.prefix(40)),
            "interactive": Array(interactive.prefix(20)),
            "missingRequired": Array(missing.prefix(20)),
            "unmapped": Array(unmapped.prefix(30)),
            "rule": "只自动填充 confidence>=0.84 且档案中有明确值的字段；其余需要判断或询问用户。",
        ]
        let encoded = try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys])
        return ToolResult(text: String(data: encoded, encoding: .utf8) ?? "{}")
        #else
        throw NSError(domain: "BrowserCareerFormPlanTool", code: -1,
            userInfo: [NSLocalizedDescriptionKey: "此平台无 WebKit。"])
        #endif
    }

    private static func normalized(_ value: String) -> String {
        value.lowercased().unicodeScalars.filter { scalar in
            CharacterSet.alphanumerics.contains(scalar) || (scalar.value >= 0x4E00 && scalar.value <= 0x9FFF)
        }.map(String.init).joined()
    }

    private static func matchScore(field: ObservedCareerField, aliases: [String]) -> Double {
        let label = normalized(field.label)
        let direct = [field.label, field.placeholder, field.name, field.id].map(normalized)
        let semantic = normalized([field.context, field.label, field.placeholder, field.name, field.id].joined(separator: " "))
        var best = 0.0
        for rawAlias in aliases {
            let alias = normalized(rawAlias)
            guard !alias.isEmpty else { continue }
            if label == alias { best = max(best, 0.99); continue }
            if direct.contains(alias) { best = max(best, 0.96); continue }
            let isShortASCII = alias.unicodeScalars.allSatisfy { $0.isASCII } && alias.count < 5
            if !isShortASCII && label.contains(alias) { best = max(best, 0.92); continue }
            if !isShortASCII && semantic.contains(alias) { best = max(best, 0.86) }
        }
        return best
    }
}

private struct ObservedCareerPage: Decodable {
    let surface: String
    let stateId: String
    let fields: [ObservedCareerField]
}

private struct ObservedCareerField: Decodable {
    let ref: String
    let tag: String
    let type: String
    let label: String
    let context: String
    let name: String
    let id: String
    let placeholder: String
    let required: Bool
    let value: String
}

/// 抽出当前活动标签（优先可见弹层）的表单字段。给元素打 e1/e2… 供 fill_form 使用。
struct BrowserSnapshotTool: Tool {
    let name = "browser_snapshot"
    let description = """
    兼容旧流程的表单快照，现在也会返回 elements、bbox 和 scrollContainers。\
    新流程优先用 browser_observe；普通文本框仍可用 browser_fill_form 批量填写。
    """
    var permission: ToolPermission { .allow }
    var exclusive: Bool { true }

    var parametersSchema: JSONValue {
        .object(["type": .string("object"), "properties": .object([:])])
    }

    func execute(arguments: [String: JSONValue]) async throws -> ToolResult {
        #if canImport(WebKit)
        let tabs = await MainActor.run { SharedBrowser.shared.tabSummaryJSON() }
        let snap = try await SharedBrowser.shared.snapshotForms()
        return ToolResult(text: "tabs: \(tabs)\n\(snap)")
        #else
        throw NSError(domain: "BrowserSnapshotTool", code: -1,
            userInfo: [NSLocalizedDescriptionKey: "此平台无 WebKit。"])
        #endif
    }
}

/// 一次填多个字段，避免每个格子一轮模型。
struct BrowserFillFormTool: Tool {
    let name = "browser_fill_form"
    let description = """
    在当前标签一次填写多个表单字段（比逐个 browser_eval 快得多）。\
    target 用 browser_snapshot 返回的 ref（e3），或 CSS 选择器，或 label 原文。\
    支持 textbox / checkbox / radio / combobox。不要用它点提交。
    """
    var permission: ToolPermission { .ask }
    var exclusive: Bool { true }

    var parametersSchema: JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object([
                "fields": .object([
                    "type": .string("array"),
                    "description": .string("要填的字段数组"),
                    "items": .object([
                        "type": .string("object"),
                        "properties": .object([
                            "target": .object(["type": .string("string"), "description": .string("snapshot 的 ref（e3）或选择器或 label")]),
                            "value": .object(["type": .string("string"), "description": .string("要填的值；checkbox/radio 用 true/false")]),
                            "type": .object(["type": .string("string"), "description": .string("textbox / checkbox / radio / combobox，可省略")]),
                        ]),
                        "required": .array([.string("target"), .string("value")]),
                    ]),
                ]),
            ]),
            "required": .array([.string("fields")]),
        ])
    }

    func execute(arguments: [String: JSONValue]) async throws -> ToolResult {
        guard let arr = arguments["fields"]?.arrayValue, !arr.isEmpty else {
            throw ToolError.missingArgument("fields")
        }
        var payload: [[String: String]] = []
        for item in arr.prefix(40) {
            guard let obj = item.objectValue, let target = obj["target"]?.stringValue, !target.isEmpty else { continue }
            payload.append([
                "target": target,
                "value": obj["value"]?.stringValue ?? "",
                "type": obj["type"]?.stringValue ?? "textbox",
            ])
        }
        guard !payload.isEmpty else {
            return ToolResult(text: "没有可填的字段。")
        }
        #if canImport(WebKit)
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else {
            return ToolResult(text: "字段序列化失败。")
        }
        let result = try await SharedBrowser.shared.fillForm(fieldsJSON: json)
        return ToolResult(text: result)
        #else
        throw NSError(domain: "BrowserFillFormTool", code: -1,
            userInfo: [NSLocalizedDescriptionKey: "此平台无 WebKit。"])
        #endif
    }
}

/// 多标签：列表 / 切换 / 关闭。投递弹窗会自动变成新标签。
struct BrowserTabsTool: Tool {
    let name = "browser_tabs"
    let description = """
    管理内嵌浏览器标签。action=list 列出全部；switch 切到 id；close 关掉 id（通常是投递弹窗）。\
    点「投递」若打开新窗口，会自动出现 popup 标签，用 switch 切过去再 snapshot/fill_form。\
    也可以 action=wait_popup，等待新弹窗或本页 modal 出现（点投递之后用）。
    """
    var permission: ToolPermission { .allow }
    var exclusive: Bool { true }

    var parametersSchema: JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object([
                "action": .object([
                    "type": .string("string"),
                    "description": .string("list / switch / close / wait_popup"),
                ]),
                "id": .object([
                    "type": .string("string"),
                    "description": .string("switch/close 时的标签 id，如 t2"),
                ]),
            ]),
            "required": .array([.string("action")]),
        ])
    }

    func execute(arguments: [String: JSONValue]) async throws -> ToolResult {
        #if canImport(WebKit)
        let action = (arguments["action"]?.stringValue ?? "list").lowercased()
        let id = arguments["id"]?.stringValue
        switch action {
        case "list":
            let text = await MainActor.run {
                "活动标签 \(SharedBrowser.shared.activeTabId)\n\(SharedBrowser.shared.tabSummaryJSON())"
            }
            return ToolResult(text: text)
        case "switch":
            let text = await MainActor.run { () -> String in
                guard let id, SharedBrowser.shared.selectTab(id) else {
                    return "找不到标签 \(id ?? "")。当前：\(SharedBrowser.shared.tabSummaryJSON())"
                }
                return "已切换到 \(id)。url=\(SharedBrowser.shared.currentURL)"
            }
            return ToolResult(text: text)
        case "close":
            let text = await MainActor.run { () -> String in
                guard let id, SharedBrowser.shared.closeTab(id) else {
                    return "无法关闭 \(id ?? "")（至少保留一个标签）。"
                }
                return "已关闭 \(id)。现在：\(SharedBrowser.shared.tabSummaryJSON())"
            }
            return ToolResult(text: text)
        case "wait_popup":
            let surface = await SharedBrowser.shared.waitForApplySurface()
            let extra = await MainActor.run {
                "活动标签 \(SharedBrowser.shared.activeTabId)\n\(SharedBrowser.shared.tabSummaryJSON())"
            }
            return ToolResult(text: "surface=\(surface)\n\(extra)")
        default:
            return ToolResult(text: "未知 action。用 list / switch / close / wait_popup。")
        }
        #else
        throw NSError(domain: "BrowserTabsTool", code: -1,
            userInfo: [NSLocalizedDescriptionKey: "此平台无 WebKit。"])
        #endif
    }
}

/// 网页正文抽取 JS（供 web-browsing skill 引用；也是 read 动作的标准片段）。
enum WebExtractJS {
    static let js = """
    (function () {
      try {
        function extract(node) {
          if (!node) return '';
          var clone = node.cloneNode(true);
          var kill = clone.querySelectorAll('script,style,noscript,nav,footer,header,aside,svg,iframe');
          for (var i = 0; i < kill.length; i++) {
            if (kill[i].parentNode) kill[i].parentNode.removeChild(kill[i]);
          }
          var text = clone.textContent || '';
          return text
            .replace(/\\r/g, '')
            .replace(/[ \\t]+\\n/g, '\\n')
            .replace(/\\n[ \\t]+/g, '\\n')
            .replace(/\\n{3,}/g, '\\n\\n')
            .trim();
        }

        var candidates = [
          { name: 'article', node: document.querySelector('article') },
          { name: 'main', node: document.querySelector('main') },
          { name: 'body', node: document.body }
        ];
        var best = { name: 'none', text: '' };
        for (var i = 0; i < candidates.length; i++) {
          var text = extract(candidates[i].node);
          if (text.length > best.text.length) best = { name: candidates[i].name, text: text };
          if (text.length >= 100) {
            return JSON.stringify({ ok: true, text: text, source: candidates[i].name });
          }
        }
        return JSON.stringify({ ok: true, text: best.text, source: best.name });
      } catch (e) {
        return JSON.stringify({
          ok: false,
          text: '',
          error: String(e && e.stack ? e.stack : e)
        });
      }
    })();
    """
}

#if canImport(WebKit)
/// 串行化隐藏 WebView 加载：并行 web_search 落到兜底时排队，而不是直接 busy 失败。
private actor WebPageLoadGate {
    func run<T: Sendable>(_ body: @Sendable () async throws -> T) async throws -> T {
        try await body()
    }
}

/// 后台无界面地加载网页并抽取文本。WKWebView 必须在主线程使用。
@MainActor
final class WebPageLoader: NSObject, WKNavigationDelegate {
    static let shared = WebPageLoader()
    private static let loadGate = WebPageLoadGate()

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "PiAgent",
        category: "WebPageLoader"
    )

    private var webView: WKWebView?
    private var continuation: CheckedContinuation<Void, Error>?
    private var timeoutTask: Task<Void, Never>?
    private var activeRequestID: String?

    func loadText(url: URL, js: String, timeout: TimeInterval = 25) async throws -> String {
        try await Self.loadGate.run { [url, js, timeout] in
            try await WebPageLoader.shared.performLoad(url: url, js: js, timeout: timeout)
        }
    }

    private func performLoad(url: URL, js: String, timeout: TimeInterval) async throws -> String {
        let requestID = String(UUID().uuidString.prefix(8))
        if let activeRequestID {
            Self.logger.error("[\(requestID, privacy: .public)] 拒绝并发加载；当前请求 [\(activeRequestID, privacy: .public)] 尚未结束")
            throw BrowseError.busy
        }
        activeRequestID = requestID
        defer { cleanup() }
        Self.logger.info("[\(requestID, privacy: .public)] 开始加载：\(url.absoluteString, privacy: .public)，超时 \(timeout) 秒")

        // 等页面加载完成
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    let config = WKWebViewConfiguration()
                    // innerText 依赖布局；给隐藏 WebView 一个接近 iPhone 的真实 viewport。
                    let viewport = CGRect(x: 0, y: 0, width: 390, height: 844)
                    let wv = WKWebView(frame: viewport, configuration: config)
                    #if DEBUG
                    if #available(iOS 16.4, macOS 13.3, *) { wv.isInspectable = true }
                    #endif
                    wv.navigationDelegate = self
                    self.webView = wv
                    self.continuation = cont
                    self.timeoutTask = Task { [weak self] in
                        do {
                            try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                        } catch {
                            return
                        }
                        Self.logger.error("[\(requestID, privacy: .public)] 页面加载超时")
                        self?.failIfPending(BrowseError.timeout, requestID: requestID)
                    }
                    wv.load(URLRequest(url: url))
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.cancelIfActive(requestID: requestID)
                }
            }
        } catch {
            Self.logger.error("[\(requestID, privacy: .public)] 导航阶段失败：\(error.localizedDescription, privacy: .public)")
            throw error
        }

        // didFinish 表示主导航完成，但 SPA/响应式页面仍可能继续更新 DOM。
        try await Task.sleep(nanoseconds: 350_000_000)
        try Task.checkCancellation()

        // 加载完成后再抽正文
        Self.logger.debug("[\(requestID, privacy: .public)] 开始执行正文抽取 JS")
        let result: Any?
        do {
            result = try await webView?.evaluateJavaScript(js)
        } catch {
            Self.logger.error("[\(requestID, privacy: .public)] JS 执行失败：\(error.localizedDescription, privacy: .public)")
            throw error
        }
        let text = (result as? String) ?? ""
        Self.logger.info("[\(requestID, privacy: .public)] JS 抽取完成：\(text.count) 字符")
        return text
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Self.logger.info("[\(self.requestLabel, privacy: .public)] 导航完成：\(self.urlLabel(webView), privacy: .public)")
        resume(nil)
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Self.logger.error("[\(self.requestLabel, privacy: .public)] 页面导航失败：\(error.localizedDescription, privacy: .public)，URL：\(self.urlLabel(webView), privacy: .public)")
        resume(error)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Self.logger.error("[\(self.requestLabel, privacy: .public)] 初始导航失败：\(error.localizedDescription, privacy: .public)，URL：\(self.urlLabel(webView), privacy: .public)")
        resume(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Self.logger.fault("[\(self.requestLabel, privacy: .public)] WebContent 进程退出，URL：\(self.urlLabel(webView), privacy: .public)")
        resume(BrowseError.webContentProcessTerminated)
    }

    private func resume(_ error: Error?) {
        timeoutTask?.cancel(); timeoutTask = nil
        guard let cont = continuation else {
            Self.logger.debug("[\(self.requestLabel, privacy: .public)] 收到重复或过期的导航回调")
            return
        }
        continuation = nil
        if let error { cont.resume(throwing: error) } else { cont.resume() }
    }
    private func failIfPending(_ error: Error, requestID: String) {
        guard activeRequestID == requestID else { return }
        resume(error)
    }
    private func cancelIfActive(requestID: String) {
        guard activeRequestID == requestID else { return }
        Self.logger.notice("[\(requestID, privacy: .public)] 收到任务取消，停止网页加载")
        webView?.stopLoading()
        resume(CancellationError())
    }
    private func cleanup() {
        Self.logger.debug("[\(self.requestLabel, privacy: .public)] 清理 WKWebView")
        timeoutTask?.cancel()
        timeoutTask = nil
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView = nil
        continuation = nil
        activeRequestID = nil
    }

    private var requestLabel: String { activeRequestID ?? "无活动请求" }
    private func urlLabel(_ webView: WKWebView) -> String {
        webView.url?.absoluteString ?? "<nil>"
    }

    enum BrowseError: Error, LocalizedError {
        case timeout
        case busy
        case webContentProcessTerminated

        var errorDescription: String? {
            switch self {
            case .timeout: return "页面加载超时"
            case .busy: return "已有网页正在加载，请稍后再试"
            case .webContentProcessTerminated: return "网页内容进程意外退出"
            }
        }
    }
}
#endif
