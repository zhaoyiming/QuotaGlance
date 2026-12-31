import Darwin
import Foundation
import OSLog
import UserNotifications

/// The two inputs are intentionally separate. A public post can never confirm a personal reset.
struct CodexAlertState: Codable, Equatable {
    struct Message: Codable, Equatable {
        enum Kind: String, Codable { case preview, personal, test }
        let kind: Kind
        let id: String
        let title: String
        let body: String
        let expires: Date
        var claimedUntil: Date?
    }

    private(set) var previewsSince: Date?
    private(set) var personalSince: Date?
    private var lastPost: String?
    private var latestPostDate: Date?
    private var baseline: PlanRow?
    private(set) var pending: [Message] = []

    mutating func configure(previews: Bool, personal: Bool, now: Date, current: PlanRow?) {
        if previews != (previewsSince != nil) {
            previewsSince = previews ? now : nil
            pending.removeAll { $0.kind == .preview }
        }
        if personal != (personalSince != nil) {
            personalSince = personal ? now : nil
            baseline = nil
            if personal, let current, current.id == .codex,
               (0...300).contains(now.timeIntervalSince(current.updated)) {
                baseline = current
            }
            pending.removeAll { $0.kind == .personal }
        }
    }

    mutating func observe(preview: ResetNotice?, now: Date) {
        guard let since = previewsSince else { return }
        // A successful feed refresh may also withdraw an unsent preview.
        pending.removeAll { $0.kind == .preview && $0.id != "preview-" + (preview?.postID ?? "") }
        guard let preview, preview.topic == .reset, preview.expires > now,
              preview.published > max(since, latestPostDate ?? .distantPast),
              preview.published <= now, preview.postID != lastPost else { return }
        latestPostDate = preview.published
        lastPost = preview.postID
        pending.append(Message(kind: .preview, id: "preview-" + preview.postID,
                               title: "Codex 重置预告 · \(preview.caption)",
                               body: preview.announcement,
                               expires: preview.expires))
    }

    mutating func observe(snapshot: PlanSnapshot, now: Date) {
        guard let since = personalSince, !snapshot.failed.contains(.codex) else { return }
        guard let row = snapshot.rows.first(where: { $0.id == .codex }) else {
            baseline = nil   // The source was explicitly disabled.
            pending.removeAll { $0.kind == .personal }
            return
        }
        guard row.updated >= since, row.updated > (baseline?.updated ?? .distantPast),
              (0...300).contains(now.timeIntervalSince(row.updated)) else { return }
        let old = baseline
        baseline = row
        guard let old else { return }

        func restored(_ before: PlanLimit?, _ after: PlanLimit?, _ label: String) -> String? {
            guard let before, let after, after.remaining > before.remaining else { return nil }
            // Include early resets and resets already followed by some usage. A clock
            // transition, a changed deadline alone or a partial top-up isn't sufficient.
            if after.remaining < 1 {
                guard let end = before.reset, let next = after.reset,
                      next > row.updated, next.timeIntervalSince(end) > 60 else { return nil }
            }
            return "\(label)剩余 \(after.percent)"
        }
        let windows = [restored(old.fiveHours, row.fiveHours, "5 小时"),
                       restored(old.week, row.week, "每周")].compactMap { $0 }
        guard !windows.isEmpty else { return }
        let stamp = BeijingTime.stamp(row.updated)
        pending.append(Message(kind: .personal, id: "personal-\(row.updated.timeIntervalSince1970)",
                               title: "你的 Codex 额度已重置",
                               body: windows.joined(separator: "，") + "\n北京时间 \(stamp) 查询确认",
                               expires: row.updated.addingTimeInterval(3600)))
    }

    mutating func requestTest(now: Date) {
        pending.removeAll { $0.kind == .test }
        pending.append(Message(kind: .test, id: "test-\(now.timeIntervalSince1970)",
                               title: "Codex 通知测试",
                               body: "桌面小组件已连接通知中心。北京时间 \(BeijingTime.stamp(now))",
                               expires: now.addingTimeInterval(300)))
    }

    /// Claim under the file lock, then release it before calling macOS. If a process
    /// exits during delivery, a later refresh can retry the same request identifier.
    mutating func claim(now: Date, includeTest: Bool) -> Message? {
        pending.removeAll { $0.expires <= now }
        guard let index = pending.firstIndex(where: {
            (includeTest || $0.kind != .test) && ($0.claimedUntil ?? .distantPast) <= now
        }) else { return nil }
        pending[index].claimedUntil = now.addingTimeInterval(60)
        return pending[index]
    }

    mutating func complete(_ message: Message) {
        pending.removeAll { $0.id == message.id }
    }
}

enum CodexAlerts {
    private static let log = Logger(subsystem: SharedStore.widgetBundleIdentifier, category: "alerts")
    private static var url: URL? { SharedStore.containerURL?.appendingPathComponent("codex-alerts-v1.json") }

    static var settings: CodexAlertState {
        guard let url, let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(CodexAlertState.self, from: data) else { return .init() }
        return state
    }

    @discardableResult
    static func update(_ change: (inout CodexAlertState) -> Void) -> Bool {
        guard let url else { return false }
        let fd = open(url.appendingPathExtension("lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { return false }
        do {
            let previous = settings
            var state = previous
            change(&state)
            if state != previous {
                try JSONEncoder().encode(state).write(to: url, options: .atomic)
            }
            return true
        } catch {
            log.error("Cannot save notification state")
            return false
        }
    }

    static func refresh(fromWidget: Bool = false) async {
        var next: CodexAlertState.Message?
        repeat {
            guard update({ state in
                if state.personalSince != nil { state.observe(snapshot: PlanSnapshot.load(), now: Date()) }
                next = state.claim(now: Date(), includeTest: fromWidget)
            }), let message = next else { return }
            let content = UNMutableNotificationContent()
            content.title = message.title
            content.body = message.body
            content.sound = .default
            content.threadIdentifier = "codex-\(message.kind.rawValue)"
            let center = UNUserNotificationCenter.current()
            let status = await center.notificationSettings().authorizationStatus
            log.notice("Authorization=\(status.rawValue, privacy: .public) widget=\(fromWidget, privacy: .public)")
            guard status == .authorized || status == .provisional else { return }
            do {
                try await center.add(UNNotificationRequest(identifier: message.id, content: content, trigger: nil))
                log.notice("Accepted \(message.kind.rawValue, privacy: .public) widget=\(fromWidget, privacy: .public)")
                guard update({ $0.complete(message) }) else { return }
            } catch {
                log.error("Notification delivery failed code=\((error as NSError).code, privacy: .public)")
                return
            }
        } while true
    }
}
