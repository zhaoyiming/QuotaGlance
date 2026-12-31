import SwiftUI
import UserNotifications
import WidgetKit

/// 主窗口。上半部分是额度概览，下半部分是配置。
struct DashboardView: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.scenePhase) private var scenePhase

    private var store: QuotaStore { environment.store }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                quotaSection
                Divider()
                CodexNotificationSettings()
                Divider()
                sourcesSection
                Divider()
                widgetSection
            }
            .padding(20)
        }
        .frame(width: 520, height: 620)
        .suppressingInitialTextFieldFocus()
        // 打开窗口时先出缓存；数据缺失或过期再补一轮。
        .task { await environment.refreshIfStale() }
        // 切回前台时也检查一次：窗口开着很久没动、或刚被系统挂起过，数据可能已过期。
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            Task { await environment.refreshIfStale() }
        }
    }

    // MARK: - 额度概览

    @ViewBuilder
    private var quotaSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("剩余额度").font(.headline)
                Text("北京时间").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if store.isRefreshing || !environment.plans.fetching.isEmpty {
                    ProgressView().controlSize(.small).scaleEffect(0.7)
                }
                Button {
                    Task { await environment.refresh() }
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .disabled(store.isRefreshing)
            }

            ForEach(PlanSource.allCases, id: \.self) { source in
                PlanCard(monitor: environment.plans, source: source)
            }
            if environment.plans.writeFailed {
                Label("无法保存小组件数据", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if !environment.plans.enabled.isEmpty {
                Text("预告每小时自动检查，点刷新立即检查，1 分钟内共用结果。Codex 约每 2 分钟更新，Antigravity 约每 5 分钟更新。完全退出后由 macOS 调度。")
                    .font(.caption).foregroundStyle(.secondary)
                if let checked = environment.lastPreviewCheck {
                    Text("上次检查预告  \(BeijingTime.stamp(checked))").font(.caption).foregroundStyle(.secondary)
                }
            }
            if store.results.isEmpty && environment.plans.enabled.isEmpty {
                emptyQuotaHint
            } else {
                ForEach(store.results) { result in
                    ProviderCardView(result: result)
                }
            }
        }
    }

    private var emptyQuotaHint: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("还没有启用任何额度来源")
                .font(.callout)
            Text("打开上方的订阅开关，或在下方启用 DeepSeek 并填写 API Key。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - 额度来源

    private var sourcesSection: some View {
        ProviderSettingsCard()
    }

    // MARK: - 小组件

    private var widgetSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("桌面小组件")
                .font(.headline)

            if !SharedStore.isShared {
                Label(
                    "写不进小组件的数据目录，桌面上的小组件会一直显示空状态。",
                    systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("中号总览显示倒计时和 Tibo 的额度预告。点预告可查看原帖。预告同时列出原时区和北京时间，个人重置以本机查询为准。右键编辑小组件可单独关闭预告。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct CodexNotificationSettings: View {
    @Environment(\.scenePhase) private var phase
    @AppStorage("codex.notifications.requested") private var enableAfterAuthorization = false
    @State private var settings = CodexAlerts.settings
    @State private var status: UNAuthorizationStatus = .notDetermined
    @State private var requesting = false
    @State private var feedback: String?

    private var previews: Bool { settings.previewsSince != nil }
    private var personal: Bool { settings.personalSince != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("Codex 通知", systemImage: "bell").font(.headline)
                Spacer()
                if status == .denied {
                    Button("打开系统通知设置") {
                        if let link = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                            NSWorkspace.shared.open(link)
                        }
                    }
                } else if status == .notDetermined || (!previews && !personal) {
                    Button("开启两项通知") {
                        enableAfterAuthorization = true
                        Task { await reload() }
                    }
                    .disabled(requesting)
                } else {
                    Button("测试桌面通知") {
                        let saved = CodexAlerts.update { $0.requestTest(now: Date()) }
                        feedback = saved ? "桌面小组件将在下次刷新时发送测试通知，5 分钟内有效。" : "无法保存测试请求。"
                        if saved { WidgetCenter.shared.reloadAllTimelines() }
                    }
                }
            }
            if status == .authorized || status == .provisional {
                HStack(spacing: 22) {
                    Toggle("新重置预告", isOn: Binding(get: { previews }, set: { save(previews: $0, personal: personal) }))
                    Toggle("我的 Codex 额度已重置", isOn: Binding(get: { personal }, set: { save(previews: previews, personal: $0) }))
                }
                .toggleStyle(.switch).controlSize(.small)
            } else if requesting {
                Text("请在 macOS 的通知提示中点「允许」。").font(.caption)
            } else if status == .denied {
                Text("macOS 已关闭此应用的通知，请在系统设置里允许通知。")
                    .font(.caption).foregroundStyle(.orange)
            }
            Text("新预告来自 Tibo。个人重置以本机 Codex 查到的 5 小时或每周额度恢复为准。预告显示两地时间，个人提醒使用北京时间。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let feedback { Text(feedback).font(.caption).foregroundStyle(.secondary) }
        }
        .task { await reload() }
        .onChange(of: phase) { _, new in
            if new == .active { Task { await reload() } }
        }
    }

    private func reload() async {
        let center = UNUserNotificationCenter.current()
        status = await center.notificationSettings().authorizationStatus
        // Resume only an explicit opt-in interrupted before macOS returned its decision.
        if enableAfterAuthorization && status == .notDetermined && !requesting {
            requesting = true
            defer { requesting = false }
            do {
                _ = try await center.requestAuthorization(options: [.alert, .sound])
                status = await center.notificationSettings().authorizationStatus
            } catch {
                feedback = "请求通知权限失败，请重试。"
            }
        }
        settings = CodexAlerts.settings
        // The user may finish granting permission in System Settings after a relaunch.
        if enableAfterAuthorization && (status == .authorized || status == .provisional) {
            save(previews: true, personal: true)
        }
    }

    private func save(previews: Bool, personal: Bool) {
        let saved = CodexAlerts.update { state in
            let snapshot = PlanSnapshot.load()
            let current = snapshot.failed.contains(.codex) ? nil : snapshot.rows.first { $0.id == .codex }
            state.configure(previews: previews, personal: personal, now: Date(), current: current)
        }
        settings = CodexAlerts.settings
        feedback = saved ? nil : "无法保存通知设置。"
        if saved {
            enableAfterAuthorization = false
            WidgetCenter.shared.reloadAllTimelines()
        }
    }
}
