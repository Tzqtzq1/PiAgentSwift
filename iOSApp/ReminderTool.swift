import Foundation
import PiAgentKit
import EventKit

/// iOS 原生工具：创建提醒事项（Reminders / EventKit）。
///
/// 这类工具让 agent 从「只会聊天」变成「能在设备上办事」。
/// EventKit 需要用户授权，且创建提醒有副作用 —— 正好配合权限系统设为 .ask。
///
/// 注意：使用前需在 App 的 Info.plist 加入
///   NSRemindersFullAccessUsageDescription（iOS 17+）/ NSRemindersUsageDescription
/// 否则调用会崩溃或被系统拒绝。
struct ReminderTool: Tool {
    let name = "create_reminder"
    let description = "在系统「提醒事项」里创建一条提醒。当用户要记事、设待办、让你提醒他做某事时使用。"
    var permission: ToolPermission { .ask }   // 写系统数据，执行前询问

    var parametersSchema: JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object([
                "title": .object([
                    "type": .string("string"),
                    "description": .string("提醒内容"),
                ]),
                "notes": .object([
                    "type": .string("string"),
                    "description": .string("可选的备注详情"),
                ]),
            ]),
            "required": .array([.string("title")]),
        ])
    }

    func execute(arguments: [String: JSONValue]) async throws -> ToolResult {
        guard let title = arguments["title"]?.stringValue, !title.isEmpty else {
            throw ToolError.missingArgument("title")
        }
        let notes = arguments["notes"]?.stringValue

        let store = EKEventStore()
        // 请求授权（iOS 17+ 用 requestFullAccessToReminders）
        let granted: Bool
        if #available(iOS 17.0, *) {
            granted = (try? await store.requestFullAccessToReminders()) ?? false
        } else {
            granted = await withCheckedContinuation { cont in
                store.requestAccess(to: .reminder) { ok, _ in cont.resume(returning: ok) }
            }
        }
        guard granted else {
            return ToolResult(text: "没有「提醒事项」访问权限，无法创建。请在系统设置里授权。")
        }

        let reminder = EKReminder(eventStore: store)
        reminder.title = title
        reminder.notes = notes
        reminder.calendar = store.defaultCalendarForNewReminders()
        do {
            try store.save(reminder, commit: true)
            return ToolResult(text: "已创建提醒：「\(title)」")
        } catch {
            return ToolResult(text: "创建提醒失败：\(error.localizedDescription)")
        }
    }
}
