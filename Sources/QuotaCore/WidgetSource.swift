import AppIntents
import Foundation
import OSLog
import WidgetKit

/// 小组件里那个刷新按钮背后的意图。
///
/// WidgetKit 不提供「小组件被看到」的回调，所以没法做到「一被观察就自动刷新」。
/// 系统支持的做法是交互式小组件：放置一个按钮，用户点它时在扩展进程里执行这个
/// intent——正好就是「我看它的时候让它刷新」。
struct RefreshQuotaIntent: AppIntent {
    static let title: LocalizedStringResource = "刷新额度"
    /// 必须为 false：否则系统会为了跑 intent 激活/打开主应用，桌面小组件点刷新就会弹主界面。
    static var openAppWhenRun: Bool { false }

    #if compiler(>=6.4)
    @available(macOS 27.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .widgetKitExtension }
    #endif

    func perform() async throws -> some IntentResult {
        let start = ProcessInfo.processInfo.systemUptime
        let log = Logger(subsystem: SharedStore.widgetBundleIdentifier, category: "refresh")
        async let subscriptions: Bool = refreshSubscriptionsAndNotices()
        if await WidgetFetchCoordinator.shared.refresh() != nil {
            let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
            log.notice("Desktop balance saved ms=\(ms, privacy: .public)")
            // Only the extension-owned path waits for the slower subscriptions.
            if DesktopRefresh.read()?.state == .widget { WidgetReloader.reload() }
        }
        let accepted = await subscriptions
        await CodexAlerts.refresh(fromWidget: true)
        let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
        log.notice("Desktop button released background=\(accepted, privacy: .public) ms=\(ms, privacy: .public)")
        return .result()
    }

    private func refreshSubscriptionsAndNotices() async -> Bool {
        let plans = PlanSnapshot.load().visible
        if plans, await DesktopRefresh.offer() { return true }
        // Don't detach work here. The system may end this process after the intent.
        async let notice: Void = WidgetReloader.checkNotices(manual: true)
        if plans { await WidgetPlanRefresh.shared.refreshManually() }
        await notice
        return false
    }
}

/// WidgetKit 的 reload 只在本文件里用，单独包一层避免核心逻辑依赖 WidgetKit API 的细节。
enum WidgetReloader {
    static func checkNotices(manual: Bool = false) async {
        var enabled = CodexAlerts.settings.previewsSince != nil
        if !enabled {
            // The user can keep the banner while turning off system notifications.
            enabled = await withCheckedContinuation { done in
                WidgetCenter.shared.getCurrentConfigurations { result in
                    let widgets = (try? result.get()) ?? []
                    done.resume(returning: widgets.contains { info in
                        guard info.family == .systemMedium, info.kind == "QuotaWidget",
                              let intent = info.widgetConfigurationIntent(of: SelectSourcesIntent.self) else { return false }
                        return intent.showPlans && intent.showQuotaNotices
                    })
                }
            }
        }
        _ = await ResetNoticeReader.shared.load(enabled: enabled, manual: manual)
    }

    static func reload() {
        // WidgetCenter 在扩展进程里可用。
        WidgetKit.WidgetCenter.shared.reloadAllTimelines()
    }
}

/// 旧版的开关和快照可能还包含已移除的供应商。只识别 DeepSeek。
enum WidgetSource {
    static let id = DeepSeekProvider.metadata.id.rawValue

    static func balanceEnabled() -> Bool {
        if let enabled = SharedStore.loadEnabledProviderIDs() { return enabled.contains(id) }
        return CredentialStore.loadCredential(for: DeepSeekProvider.metadata.id)
            .isComplete(for: DeepSeekProvider.credentialFields)
    }

    static func balance(in snapshots: [WidgetSnapshot], enabled: Bool) -> WidgetSnapshot? {
        guard enabled else { return nil }
        return snapshots.filter { $0.id == id }.max { $0.updatedAt < $1.updatedAt }
    }

    static func needsRefresh(_ balance: WidgetSnapshot?, enabled: Bool, showsPlans: Bool, now: Date = Date()) -> Bool {
        guard enabled else { return false }
        guard let balance, balance.id == id else { return true }
        return now.timeIntervalSince(balance.updatedAt) >= (showsPlans ? 5 : 14) * 60
    }
}

/// 沿用原有三个配置键，让已添加的小组件继续使用用户的选择。
struct SelectSourcesIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "显示内容"
    static let description = IntentDescription("查看 Codex、Antigravity 的额度与重置时间，也可单独显示 DeepSeek 余额。")

    @Parameter(title: "订阅总览", default: true)
    var showPlans: Bool

    @Parameter(title: "Tibo 额度预告（中号）", default: true)
    var showQuotaNotices: Bool

    @Parameter(title: "DeepSeek", default: true)
    var showDeepSeek: Bool

    func perform() async throws -> some IntentResult { .result() }
}
