import AppIntents
import SwiftUI
import WidgetKit

/// 只向 WidgetKit 交付本次显示的数据。渲染视图不再读取文件或凭据。
struct QuotaEntry: TimelineEntry {
    var date: Date
    var plans: PlanSnapshot
    var balance: WidgetSnapshot?
    var notice: ResetNotice?
    var refreshStarted: Date?
    var refreshingUntil: Date?

    static var placeholder: Self {
        let now = Date()
        let daily = PlanLimit(remaining: 0.72, reset: now.addingTimeInterval(7200))
        let week = PlanLimit(remaining: 0.63, reset: now.addingTimeInterval(172800))
        let rows = PlanGroup.allCases.map { PlanRow(id: $0, fiveHours: daily, week: week, updated: now) }
        return Self(date: now, plans: PlanSnapshot(rows: rows), balance: WidgetSnapshot(
            id: "deepseek", vendor: "DeepSeek", title: "DeepSeek API 余额", planName: nil,
            primaryTitle: nil, primaryRemainingRatio: nil, primaryResetsAt: nil,
            balanceRemaining: 110, balanceUnit: "CNY", secondaryWindows: [], remainingDays: nil, updatedAt: now))
    }
}

/// 两次常规刷新之间跨日或到点时，用同一份快照切换文案，不提前请求网络。
private func quotaTimeline(_ entry: QuotaEntry, monitoring: Bool) -> Timeline<QuotaEntry> {
    let regular = entry.date.addingTimeInterval((monitoring ? 5 : 15) * 60)
    let reload = min(regular, entry.refreshingUntil ?? regular)
    var changes = entry.plans.rows.flatMap { row in
        [row.fiveHours, row.week].compactMap { $0 }.flatMap { $0.resetTransitions(after: entry.date) }
    }
    if let expiry = entry.notice?.expires, expiry > entry.date { changes.append(expiry) }
    if let timeout = entry.refreshingUntil, timeout > entry.date { changes.append(timeout) }
    var entries = [entry]
    for date in Set(changes).sorted() where date <= reload {
        var next = entry
        next.date = date
        if let notice = next.notice, date >= notice.expires { next.notice = nil }
        entries.append(next)
    }
    return Timeline(entries: entries, policy: .after(reload))
}

struct QuotaTimelineProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> QuotaEntry { .placeholder }

    private func cached(_ configuration: SelectSourcesIntent) -> QuotaEntry {
        let plans = configuration.showPlans ? PlanSnapshot.load() : .init()
        let showBalance = configuration.showDeepSeek && WidgetSource.balanceEnabled()
        let balance = showBalance ? WidgetSource.balance(in: SharedStore.loadSnapshots(), enabled: true) : nil
        return QuotaEntry(date: Date(), plans: plans, balance: balance)
    }

    func snapshot(for configuration: SelectSourcesIntent, in context: Context) async -> QuotaEntry {
        var item = cached(configuration)
        if context.family == .systemMedium && configuration.showQuotaNotices && item.plans.visible {
            item.notice = ResetNoticeReader.cached(at: item.date)
        }
        return item
    }

    private func refreshPlans(_ enabled: Bool, request: DesktopRefresh?) async {
        if let request, request.needsRecovery(at: Date()) {
            await WidgetPlanRefresh.shared.recoverIfNeeded(request)
        } else if enabled && request?.pendingUntil(at: Date()) == nil {
            await WidgetPlanRefresh.shared.refresh(force: false)
        }
    }

    func timeline(for configuration: SelectSourcesIntent, in context: Context) async -> Timeline<QuotaEntry> {
        let alerts = CodexAlerts.settings
        let request = DesktopRefresh.read()
        let plans = configuration.showPlans ? PlanSnapshot.load() : .init()
        let wantsNotice = configuration.showQuotaNotices && context.family == .systemMedium && plans.visible
        async let subscriptions: Void = refreshPlans(configuration.showPlans || alerts.personalSince != nil,
                                                     request: request)
        async let notice = ResetNoticeReader.shared.load(enabled: wantsNotice || alerts.previewsSince != nil)
        let enabled = configuration.showDeepSeek && WidgetSource.balanceEnabled()
        var balance = enabled ? WidgetSource.balance(in: SharedStore.loadSnapshots(), enabled: true) : nil
        if WidgetSource.needsRefresh(balance, enabled: enabled, showsPlans: plans.visible) {
            balance = await WidgetFetchCoordinator.shared.refresh() ?? balance
            if !WidgetSource.balanceEnabled() { balance = nil }
        }
        await subscriptions
        let latest = await notice
        await CodexAlerts.refresh(fromWidget: true)
        let now = Date()
        var item = QuotaEntry(date: now, plans: configuration.showPlans ? PlanSnapshot.load() : .init(), balance: balance)
        if let current = DesktopRefresh.read(), let end = current.pendingUntil(at: now),
           !current.missingSources(in: item.plans).isEmpty {
            item.refreshStarted = current.started
            item.refreshingUntil = end
        }
        if wantsNotice, let latest, latest.expires > now { item.notice = latest }
        // Acknowledge only a publication visible before constructing this entry.
        if request?.state == .publishing { request?.finish() }
        return quotaTimeline(item, monitoring: item.plans.visible || alerts.previewsSince != nil || alerts.personalSince != nil)
    }
}

struct QuotaWidget: Widget {
    static let kind = "QuotaWidget"
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: Self.kind,
            intent: SelectSourcesIntent.self,
            provider: QuotaTimelineProvider()
        ) { entry in
            QuotaWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("QuotaGlance")
        .description("查看 Codex、Antigravity 额度与 DeepSeek 余额。中号总览还显示 Tibo 的额度与重置预告。")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
