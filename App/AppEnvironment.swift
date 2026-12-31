import Observation
import SwiftUI
import WidgetKit

/// 全局依赖容器。视图通过 `.environment(_:)` 拿到它。
@MainActor
@Observable
final class AppEnvironment {
    let settings: AppSettings
    let store: QuotaStore
    let plans = PlanMonitor()
    private(set) var lastPreviewCheck: Date?
    @ObservationIgnored private var desktopRequests: DispatchSourceFileSystemObject?

    /// 窗口打开时的自动刷新节奏（1 分钟）。小组件仍由系统按预算调度，不受这里影响。
    static let autoRefreshInterval: TimeInterval = 60

    init() {
        let settings = AppSettings()
        self.settings = settings
        self.store = QuotaStore(settings: settings)

        store.onWidgetDataChanged = {
            WidgetCenter.shared.reloadAllTimelines()
        }
        // A pending plan query will reload widgets on completion. Avoid asking
        // the extension to start the same query at launch.
        if plans.fetching.isEmpty { WidgetCenter.shared.reloadAllTimelines() }

        startAutoRefresh()
        startNoticeRefresh()
        desktopRequests = DesktopRefresh.listen { [weak self] in
            guard let self else { return }
            self.checkPreviewNow()
            await self.plans.refreshForDesktop()
            self.store.adoptDesktopBalance()
        }
    }

    // MARK: - 刷新

    private func checkPreviewNow() {
        Task {
            await WidgetReloader.checkNotices(manual: true)
            lastPreviewCheck = ResetNoticeReader.Cache.read().lastSuccess
        }
    }

    func refresh() async {
        checkPreviewNow()
        plans.refresh(force: true)
        await store.refreshAll()
    }

    /// 数据缺失或超过一个刷新周期时补一轮，否则直接用本地缓存出界面。
    /// 应用启动、窗口重新出现、回到前台都走这里。
    func refreshIfStale() async {
        lastPreviewCheck = ResetNoticeReader.Cache.read().lastSuccess
        plans.refresh()
        guard !store.isRefreshing else { return }
        store.adoptDesktopBalance()
        if let last = store.lastRefreshAt,
           Date().timeIntervalSince(last) < Self.autoRefreshInterval {
            return
        }
        await store.refreshAll()
    }

    /// 启用列表变化后，先让小组件丢掉已关闭的来源，再补一轮数据。
    func providersDidChange() {
        store.alignWidgetWithSettings()
        // 小组件扩展可能自己抓过已关闭的来源，缓存内容没变也要重画时间线。
        WidgetCenter.shared.reloadAllTimelines()
        Task { await store.refreshAll() }
    }

    /// A slow CLI, balance query or hidden dashboard must not delay new previews.
    private func startNoticeRefresh() {
        Task { @MainActor [weak self] in
            while self != nil && !Task.isCancelled {
                await WidgetReloader.checkNotices()
                self?.lastPreviewCheck = ResetNoticeReader.Cache.read().lastSuccess
                await CodexAlerts.refresh()
                let delay = ResetNoticeReader.nextPollDelay
                try? await Task.sleep(for: .seconds(delay))
            }
        }
        Task { @MainActor [weak self] in
            for await _ in NSWorkspace.shared.notificationCenter.notifications(named: NSWorkspace.didWakeNotification) {
                guard let self else { return }
                self.plans.refresh()
                await WidgetReloader.checkNotices()
                self.lastPreviewCheck = ResetNoticeReader.Cache.read().lastSuccess
                WidgetCenter.shared.reloadAllTimelines()
            }
        }
    }

    /// 关闭窗口时只更新本机订阅和预告。退出后小组件按自己的时间线查询。
    private func startAutoRefresh() {
        Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.autoRefreshInterval))
                guard let self, !Task.isCancelled else { return }
                self.plans.refresh()
                guard NSApplication.shared.windows.contains(where: { $0.isVisible && !$0.isMiniaturized }) else { continue }
                self.lastPreviewCheck = ResetNoticeReader.Cache.read().lastSuccess
                guard !self.store.isRefreshing, !self.store.results.isEmpty else { continue }
                self.store.adoptDesktopBalance()
                if let last = self.store.lastRefreshAt,
                   Date().timeIntervalSince(last) < Self.autoRefreshInterval - 3 { continue }
                Task { await self.store.refreshAll() }
            }
        }
    }
}
