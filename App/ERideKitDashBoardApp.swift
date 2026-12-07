import AppIntents
import Darwin
import SwiftUI

/// iOS 快捷指令动作：允许用户创建自动化（例如「当连上车载蓝牙时 → 自动打开 ERideDash」），
/// 配合 App 内通电自动投屏实现手机放兜里全程零操作。
struct OpenERideKitDashIntent: AppIntent {
    static var title: LocalizedStringResource = "打开 ERideDash"
    static var description = IntentDescription("打开 ERideDash 并回到前台，配合系统「快捷指令」实现上车连蓝牙自动拉起投屏与记录。")
    static var openAppWhenRun: Bool = true
#if compiler(>=6.2)
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes = .foreground(.immediate)
#endif

    func perform() async throws -> some IntentResult {
        .result()
    }
}

struct ERideKitDashShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenERideKitDashIntent(),
            phrases: [
                "打开 \(.applicationName)",
                "启动 \(.applicationName) 仪表"
            ],
            shortTitle: "打开 ERideDash",
            systemImageName: "gauge.with.dots.needle.67percent"
        )
    }
}

@main
struct ERideKitDashBoardApp: App {
    @StateObject private var container = AppContainer()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // 防止本地 HTTP 预览或仪表连接中途对端 reset socket 触发 SIGPIPE 导致 iOS 进程闪退
        signal(SIGPIPE, SIG_IGN)
    }

    var body: some Scene {
        WindowGroup {
            RootTabView(container: container)
                .onChange(of: scenePhase) { newPhase in
                    container.handleScenePhase(newPhase)
                }
        }
    }
}
