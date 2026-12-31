import AppKit
import Darwin
import ServiceManagement
import SwiftUI
import UserNotifications

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current().delegate = self
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 旧版本用 SMAppService 注册过「开机自启」。删代码不会自动注销，
        // 残留项会一直挂在「系统设置 → 通用 → 登录项与扩展」里，这里顺手清掉。
        if SMAppService.mainApp.status == .enabled {
            try? SMAppService.mainApp.unregister()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Keep the faster in-app schedule until explicitly quit.
        guard !PlanMonitor.activeSources().isEmpty || CodexAlerts.settings.previewsSince != nil else { return true }
        // Let AppKit finish releasing the window before trimming unused pages.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            guard !NSApplication.shared.windows.contains(where: { $0.isVisible }) else { return }
            _ = malloc_zone_pressure_relief(nil, 0)
        }
        return false
    }
}

@main
enum QuotaEntryPoint {
    @MainActor static func main() {
        let args = CommandLine.arguments
        guard args.dropFirst().first == "--desktop-refresh-once" else {
            QuotaGlanceApp.main()
            return
        }
        guard args.count == 3, let id = UUID(uuidString: args[2]),
              let request = DesktopRefresh.claim(id) else { exit(0) }
        // No SwiftUI app, dashboard, periodic timers or settings initialization.
        DispatchQueue.global().asyncAfter(deadline: .now() + 15) { exit(1) }
        Task(priority: .userInitiated) {
            async let notice: Void = WidgetReloader.checkNotices(manual: true)
            await WidgetPlanRefresh.shared.refresh(force: true, request: request)
            await request.publishAndWait()
            await notice
            exit(0)
        }
        dispatchMain()
    }
}

struct QuotaGlanceApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var environment = AppEnvironment()

    init() {
        // Provider snapshots already carry a timestamp and are cached separately.
        URLCache.shared = URLCache(memoryCapacity: 0, diskCapacity: 0, diskPath: nil)
    }

    var body: some Scene {
        WindowGroup("QuotaGlance") {
            DashboardView()
                .environment(environment)
                .onOpenURL { url in
                    // 某些系统版本将小组件链接转给宿主，只转发公开数据源及 Tibo 原帖。
                    if ResetNotice.isNoticeLink(url) { NSWorkspace.shared.open(url) }
                }
        }
        .windowResizability(.contentSize)
        .defaultSize(width: 520, height: 620)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}
