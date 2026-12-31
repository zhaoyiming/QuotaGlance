import AppKit
import Observation
import WidgetKit
import OSLog

@MainActor @Observable
final class PlanMonitor {
    private(set) var snapshot: PlanSnapshot
    private(set) var enabled: Set<PlanSource>
    private(set) var fetching: Set<PlanSource> = []
    private(set) var issues: [PlanSource: String] = [:]
    private(set) var writeFailed = false
    @ObservationIgnored private var lastAttempt: [PlanSource: Date] = [:]
    @ObservationIgnored private var queries: [PlanSource: Task<Void, Never>] = [:]
    @ObservationIgnored private var servingDesktop = false

    func refreshForDesktop() async {
        servingDesktop = true
        defer { servingDesktop = false }
        refresh(force: true)
        let active = Array(queries.values)
        for task in active { await task.value }
    }

    static func activeSources() -> Set<PlanSource> {
        Set(PlanSource.allCases.filter { UserDefaults.standard.object(forKey: $0.preference) as? Bool ?? true })
    }

    init() {
        enabled = Self.activeSources()
        snapshot = PlanSnapshot.load()
        for source in snapshot.sourcesToRefresh(at: Date(), force: true) where !enabled.contains(source) {
            publish(source, rows: [])
        }
        refresh()
    }

    func enable(_ source: PlanSource, _ on: Bool) {
        UserDefaults.standard.set(on, forKey: source.preference)
        if on {
            enabled.insert(source)
            lastAttempt[source] = nil
            refresh()
        } else {
            enabled.remove(source)
            issues[source] = nil
            publish(source, rows: [])
        }
    }

    /// Publish each result independently of DeepSeek and of public notices.
    func refresh(force: Bool = false) {
        // Widget clicks may have refreshed either source while the window was hidden.
        if !writeFailed {
            let current = PlanSnapshot.load()
            if current != snapshot {
                snapshot = current
                for source in enabled where !current.failed.contains(source) { issues[source] = nil }
            }
        }
        let now = Date()
        // Rows are timestamped on completion. Allow for the CLI round-trip so a
        // two-second query doesn't postpone the next poll by a whole minute.
        let due = snapshot.sourcesToRefresh(at: now, force: false, tolerance: 12)
        let known = snapshot.sourcesToRefresh(at: now, force: true)
        for source in PlanSource.allCases where enabled.contains(source) && !fetching.contains(source) {
            if !force && known.contains(source) && !due.contains(source) { continue }
            if let last = lastAttempt[source], Date().timeIntervalSince(last) < (force ? 3 : 60) {
                continue
            }
            guard let lease = PlanQueryLease(source) else { continue }
            let started = Date()
            lastAttempt[source] = started
            fetching.insert(source)
            queries[source] = Task {
                defer {
                    withExtendedLifetime(lease) {}
                    queries[source] = nil
                }
                let result = await PlanClient.query(source, timeout: force ? 10 : 30, interactive: force)
                if force {
                    let ms = Int(Date().timeIntervalSince(started) * 1000)
                    let count = (try? result.get().count) ?? 0
                    Logger(subsystem: SharedStore.widgetBundleIdentifier, category: "refresh")
                        .notice("Manual result \(source.rawValue, privacy: .public) rows=\(count, privacy: .public) ms=\(ms, privacy: .public)")
                }
                fetching.remove(source)
                guard enabled.contains(source) else { return }
                switch result {
                case .success:
                    issues[source] = nil
                case let .failure(error):
                    let cli = source == .codex ? "Codex" : "Antigravity"
                    switch error {
                    case .timeout: issues[source] = "查询超时"
                    case .missing: issues[source] = "未找到 \(cli) CLI"
                    default: issues[source] = "请检查 \(cli) CLI 的登录和网络"
                    }
                }
                publish(source, rows: try? result.get(), started: started)
            }
        }
    }

    private func publish(_ source: PlanSource, rows: [PlanRow]?, started: Date? = nil) {
        do {
            snapshot = try PlanSnapshot.update { current in
                if let started, current.rows.contains(where: { $0.id.source == source && $0.updated > started }) {
                    issues[source] = nil
                    return
                }
                current.replace(source, with: rows)
            }
            Logger(subsystem: "io.github.zhaoyiming.AIprogress", category: "plans")
                .notice("Subscription summary saved. Rows=\(self.snapshot.rows.count, privacy: .public), errors=\(self.snapshot.failed.count, privacy: .public)")
            writeFailed = false
            if source == .codex { Task { await CodexAlerts.refresh() } }
            // A visible dashboard already shows each result. macOS throttles
            // closely spaced foreground reloads, often delaying the final one.
            // The desktop listener sends one final reload after closing its ticket.
            if fetching.isEmpty {
                if !servingDesktop { WidgetCenter.shared.reloadAllTimelines() }
            } else if !NSApplication.shared.windows.contains(where: { $0.isVisible && !$0.isMiniaturized }) {
                WidgetCenter.shared.reloadAllTimelines()
            }
        } catch {
            snapshot.replace(source, with: rows)
            writeFailed = true
        }
    }
}
