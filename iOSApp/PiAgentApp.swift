import SwiftUI

// iOS App 入口：登录即 agent。
// 未登录 → 登录页；登录后 → 你的专属 agent 主界面。
@main
struct PiAgentApp: App {
    @StateObject private var app = AppState()

    var body: some Scene {
        WindowGroup {
            if app.isLoggedIn {
                AgentView()
                    .environmentObject(app)
            } else {
                LoginView()
                    .environmentObject(app)
            }
        }
    }
}
