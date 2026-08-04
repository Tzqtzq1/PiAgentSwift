import Foundation

/// 示例工具 1：当前时间。
/// iOS 沙箱内完全安全，无需任何权限，最适合做「工具调用能跑通」的验证。
public struct CurrentTimeTool: Tool {
    public init() {}
    public let name = "get_current_time"
    public let description = "获取当前的日期和时间。当用户询问现在几点、今天日期时使用。"
    public let parametersSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object([:]),
    ])

    public func execute(arguments: [String: JSONValue]) async throws -> ToolResult {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd HH:mm:ss EEEE"
        fmt.locale = Locale(identifier: "zh_CN")
        return ToolResult(text: "当前时间：\(fmt.string(from: Date()))")
    }
}

/// 示例工具 2：四则运算计算器。
/// 演示「带参数的工具」——模型要正确填 expression 参数。
public struct CalculatorTool: Tool {
    public init() {}
    public let name = "calculate"
    public let description = "计算一个数学表达式，支持 + - * / 和括号。用于任何需要精确算术的场景。"
    public let parametersSchema: JSONValue = .object([
        "type": .string("object"),
        "properties": .object([
            "expression": .object([
                "type": .string("string"),
                "description": .string("要计算的数学表达式，例如 (3 + 4) * 2"),
            ]),
        ]),
        "required": .array([.string("expression")]),
    ])

    public func execute(arguments: [String: JSONValue]) async throws -> ToolResult {
        guard let expr = arguments["expression"]?.stringValue else {
            throw ToolError.missingArgument("expression")
        }
        // NSExpression 只做纯数学求值，不碰系统，iOS 沙箱内安全。
        let sanitized = expr.replacingOccurrences(of: " ", with: "")
        let allowed = CharacterSet(charactersIn: "0123456789+-*/().")
        guard sanitized.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            throw ToolError.invalidExpression(expr)
        }
        let nsExpr = NSExpression(format: sanitized)
        guard let value = nsExpr.expressionValue(with: nil, context: nil) as? NSNumber else {
            throw ToolError.invalidExpression(expr)
        }
        return ToolResult(text: "\(expr) = \(value)")
    }
}

public enum ToolError: Error, LocalizedError {
    case missingArgument(String)
    case invalidExpression(String)
    public var errorDescription: String? {
        switch self {
        case .missingArgument(let a): return "缺少必需参数：\(a)"
        case .invalidExpression(let e): return "无法计算的表达式：\(e)"
        }
    }
}
