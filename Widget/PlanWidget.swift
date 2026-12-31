import AppIntents
import SwiftUI
import WidgetKit

struct PlanWidget: View {
    @Environment(\.colorScheme) private var scheme
    let snapshot: PlanSnapshot
    let deepSeek: WidgetSnapshot?
    let compact: Bool
    let date: Date
    var notice: ResetNotice? = nil
    var refreshStarted: Date?

    private var visibleNotice: ResetNotice? {
        guard !compact, let notice, notice.expires > date else { return nil }
        return notice
    }

    private var gap: CGFloat { compact ? 3 : 8 }
    private var labelWidth: CGFloat { compact ? 56 : 85 }
    private var shortWindowWidth: CGFloat? { compact ? 30 : nil }
    private var stale: Bool { snapshot.stale(at: date) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: gap) {
                Text(compact ? "北京时间" : "重置 · 北京时间")
                    .frame(width: labelWidth, alignment: .leading)
                Text(compact ? "5h" : "5 小时").frame(maxWidth: .infinity)
                    .frame(width: shortWindowWidth)
                Text("每周").frame(maxWidth: .infinity)
            }
            .font(.system(size: compact ? 10 : 11, weight: .semibold))
            .foregroundStyle(.secondary)
            Spacer(minLength: 2)
            ForEach(snapshot.rows) { row in
                HStack(spacing: gap) {
                    label(row.id)
                    meter(row.fiveHours, group: row.id)
                        .frame(width: shortWindowWidth)
                    meter(row.week, group: row.id)
                }
                .invalidatableContent()
                Spacer(minLength: 2)
            }
            if snapshot.rows.isEmpty {
                Text("请打开 QuotaGlance 检查登录")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 2)
            }
            if let visibleNotice {
                noticeRow(visibleNotice)
            } else {
                Divider()
            }
            HStack(spacing: compact ? 2 : 6) {
                if let deepSeek {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: compact ? 4 : 8) {
                            Text("DeepSeek").font(.system(size: compact ? 10 : 12, weight: .medium))
                            if let error = deepSeek.errorMessage {
                                Text(error).font(.system(size: compact ? 10 : 12, weight: .semibold))
                                    .foregroundStyle(.orange)
                            } else if let value = deepSeek.balanceRemaining {
                                Text(CurrencySymbol.format(value, unit: deepSeek.balanceUnit ?? ""))
                                    .font(.system(size: compact ? 12 : 14, weight: .bold, design: .rounded))
                                    .fontWidth(compact && stale ? .condensed : .standard)
                                    .monospacedDigit().privacySensitive()
                            }
                        }
                        if compact { updateTimes }
                    }
                    .invalidatableContent()
                }
                Spacer(minLength: 0)
                if stale {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        .font(.system(size: 10)).accessibilityLabel("显示缓存，请点刷新")
                }
                if !compact || deepSeek == nil { updateTimes }
                Button(intent: RefreshQuotaIntent()) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                        .frame(width: compact ? 24 : 30, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("刷新额度")
            }
            .padding(.top, visibleNotice == nil ? 3 : 0)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.72)
        .padding(.horizontal, compact ? -3 : 0)
    }

    private func noticeRow(_ item: ResetNotice) -> some View {
        let accent: Color = scheme == .dark ? .cyan : Color(red: 0.04, green: 0.32, blue: 0.64)
        return HStack(spacing: 5) {
            VStack(alignment: .leading, spacing: 0) {
                Link(destination: item.postURL) {
                    HStack(spacing: 3) {
                        Text(item.topic.title).fontWeight(.semibold)
                        Image(systemName: "arrow.up.right").font(.system(size: 8, weight: .bold))
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("\(item.topic.title)，打开原帖")
                if ResetNotice.showFeedCredit {
                    Link("Data: codex-reset.com", destination: ResetNotice.sourceURL)
                        .font(.system(size: 9)).fontWidth(.condensed)
                } else {
                    Text(item.caption).font(.system(size: 9))
                }
            }
            .frame(width: 84, alignment: .leading)
            Divider().frame(height: 19)
            VStack(alignment: .leading, spacing: 0) {
                Text(item.originalLabel)
                Text("北京时间").fontWeight(.semibold)
            }
            .frame(width: 42, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                Text(item.originalText)
                Text(item.timeText()).fontWeight(.semibold)
            }
            .monospacedDigit()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 10))
        .foregroundStyle(accent)
        .buttonStyle(.plain)
        .padding(.horizontal, 6)
        .frame(height: 27)
        .background(accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 5))
        .invalidatableContent()
    }

    private var updateTimes: some View {
        HStack(spacing: compact ? 4 : 8) {
            if let start = refreshStarted {
                let progress = snapshot.refreshProgress(since: start, compact: compact)
                Text(progress).accessibilityLabel(progress)
            } else if let oldest = snapshot.oldest {
                Text("订阅 \(BeijingTime.clock(oldest))")
                    .accessibilityLabel("订阅更新于 \(BeijingTime.clock(oldest))")
            }
            if let deepSeek, !deepSeek.hasError, deepSeek.balanceRemaining != nil {
                if date.timeIntervalSince(deepSeek.updatedAt) > 20 * 60 {
                    Text("余额缓存").foregroundStyle(.orange)
                } else {
                    Text("余额 \(BeijingTime.clock(deepSeek.updatedAt))")
                        .accessibilityLabel("余额更新于 \(BeijingTime.clock(deepSeek.updatedAt))")
                }
            }
        }
        .font(.system(size: compact ? 9 : 10)).monospacedDigit()
        .foregroundStyle(.secondary).invalidatableContent()
    }

    private func tint(_ id: PlanGroup) -> Color {
        switch id {
        case .codex: return scheme == .dark ? .teal : Color(red: 0.01, green: 0.49, blue: 0.46)
        case .gemini: return scheme == .dark ? .cyan : Color(red: 0.04, green: 0.38, blue: 0.78)
        case .claudeGPT: return scheme == .dark ? Color(red: 0.72, green: 0.68, blue: 1) : .indigo
        }
    }

    private func label(_ id: PlanGroup) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(id.service)
                .font(.system(size: compact ? 10.5 : 12.5, weight: .semibold, design: .rounded))
            Text(id.label)
                .font(.system(size: compact ? 9.5 : 10.5, weight: .medium))
                .fontWidth(compact && id == .claudeGPT ? .condensed : .standard)
                .foregroundStyle(.secondary)
        }
        .frame(width: labelWidth, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(id.service) · \(id.label)")
    }

    @ViewBuilder
    private func meter(_ limit: PlanLimit?, group: PlanGroup) -> some View {
        if let limit {
            let color: Color = limit.remaining <= 0.1 ? .red : limit.remaining <= 0.25 ? .orange : tint(group)
            let percent = Text(limit.percent)
                .font(.system(size: compact ? 12 : 13, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(color)
            let bar = GeometryReader { geometry in
                Capsule().fill(.quaternary)
                    .overlay(alignment: .leading) {
                        Capsule().fill(color).frame(width: geometry.size.width * limit.remaining)
                    }
            }.frame(height: compact ? 3 : 4)
            let time = limit.resetText(at: date, compact: compact)
            HStack(spacing: 5) {
                VStack(spacing: compact ? 1 : 2) {
                    percent
                    bar
                    if compact {
                        Text(time ?? "—")
                            .font(.system(size: 9))
                            .fontWidth(.condensed)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(time.map { "重置时间 \($0)" } ?? "未提供重置时间")
                    }
                }
                .frame(width: compact ? nil : 36)
                if !compact {
                    VStack(alignment: .leading, spacing: 0) {
                        if let time {
                            Text(time).monospacedDigit().accessibilityLabel("重置时间 \(time)")
                        } else {
                            Text("未提供时间").foregroundStyle(.secondary)
                        }
                        if let reset = limit.reset, reset > date {
                            Text("\(Text(reset, style: .relative))后")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .font(.system(size: 10))
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
        } else {
            Text("—").font(.caption).foregroundStyle(.tertiary).frame(maxWidth: .infinity)
        }
    }
}
