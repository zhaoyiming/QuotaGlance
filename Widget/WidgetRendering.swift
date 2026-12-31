import AppIntents
import SwiftUI
import WidgetKit

struct QuotaWidgetEntryView: View {
    @Environment(\.widgetFamily) private var environmentFamily
    let entry: QuotaEntry
    var familyOverride: WidgetFamily? = nil

    var body: some View {
        let compact = (familyOverride ?? environmentFamily) == .systemSmall
        if entry.plans.visible {
            PlanWidget(snapshot: entry.plans, deepSeek: entry.balance,
                       compact: compact, date: entry.date, notice: entry.notice,
                       refreshStarted: (entry.refreshingUntil ?? .distantPast) > entry.date ? entry.refreshStarted : nil)
                .containerBackground(.fill.tertiary, for: .widget)
        } else {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(entry.balance == nil ? "QuotaGlance" : "DeepSeek")
                        .font(.headline)
                    Spacer()
                    Button(intent: RefreshQuotaIntent()) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
                            .frame(width: 26, height: 24).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("刷新额度")
                }
                Spacer(minLength: 0)
                if let balance = entry.balance {
                    if let error = balance.errorMessage {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    } else if let amount = balance.balanceRemaining {
                        Text(CurrencySymbol.format(amount, unit: balance.balanceUnit ?? ""))
                            .font(.system(size: compact ? 27 : 34, weight: .bold, design: .rounded))
                            .monospacedDigit().privacySensitive().minimumScaleFactor(0.55).lineLimit(1)
                        Text("账户余额").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Text("更新于 \(BeijingTime.stamp(balance.updatedAt))")
                        .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                } else {
                    Text("在应用和小组件设置中启用订阅或 DeepSeek 余额。")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
            }
            .invalidatableContent()
            .containerBackground(.fill.tertiary, for: .widget)
        }
    }
}
