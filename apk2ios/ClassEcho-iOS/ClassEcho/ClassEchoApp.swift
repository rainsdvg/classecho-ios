import SwiftUI

/// 课堂回声 iOS 版入口。
///
/// 原 Android 版是 `MainActivity` + Compose 路由；iOS 用 SwiftUI App 生命周期，
/// 三个长生命周期对象通过环境注入：设置（API Key 存 Keychain）、知识库、课程会话。
@main
struct ClassEchoApp: App {

    @StateObject private var settings = AppSettings()
    @StateObject private var knowledge = KnowledgeStore()
    @StateObject private var store = SessionStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(settings)
                .environmentObject(knowledge)
                .environmentObject(store)
                .task {
                    knowledge.load()
                    store.load()
                }
        }
    }
}
