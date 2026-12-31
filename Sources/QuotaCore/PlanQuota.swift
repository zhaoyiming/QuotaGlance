import Foundation

/// All user-visible clocks and day boundaries use Beijing time, even while travelling.
enum BeijingTime {
    static let zone = TimeZone(identifier: "Asia/Shanghai") ?? TimeZone(secondsFromGMT: 8 * 3600)!
    static let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = zone
        return value
    }()
    static func clock(_ date: Date) -> String {
        String(format: "%02d:%02d", calendar.component(.hour, from: date), calendar.component(.minute, from: date))
    }
    static func stamp(_ date: Date) -> String {
        "\(calendar.component(.month, from: date))/\(calendar.component(.day, from: date)) \(clock(date))"
    }
}

/// Only normalized quota numbers are shared. CLI responses and account information
/// never go into either the provider credential store or the widget timeline.
enum PlanSource: String, CaseIterable, Codable, Sendable {
    case codex, antigravity
    var label: String { self == .codex ? "OpenAI Codex" : "Google Antigravity" }
    var preference: String { "plans.enabled.\(rawValue)" }
    var refreshInterval: TimeInterval { self == .codex ? 120 : 300 }
}

enum PlanGroup: String, Codable, CaseIterable, Sendable {
    case codex, gemini, claudeGPT
    var source: PlanSource { self == .codex ? .codex : .antigravity }
    var service: String { source == .codex ? "OpenAI" : "Antigravity" }
    var label: String {
        switch self {
        case .codex: return "Codex"
        case .gemini: return "Gemini"
        case .claudeGPT: return "Claude/GPT 共享"
        }
    }
}

struct PlanLimit: Codable, Equatable, Sendable {
    let remaining: Double
    let reset: Date?
    var percent: String {
        if remaining > 0 && remaining < 0.01 { return "<1%" }
        if remaining > 0.99 && remaining < 1 { return ">99%" }
        return "\(Int((remaining * 100).rounded()))%"
    }

    /// Use the timeline entry's date so the day label also works in future entries.
    func resetText(at now: Date, compact: Bool, calendar: Calendar = BeijingTime.calendar) -> String? {
        guard let reset else { return nil }
        guard reset > now else { return "待刷新" }
        let time = String(format: "%02d:%02d", calendar.component(.hour, from: reset),
                          calendar.component(.minute, from: reset))
        if calendar.isDate(reset, inSameDayAs: now) {
            return compact ? time : "今天 \(time)"
        }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
           calendar.isDate(reset, inSameDayAs: tomorrow) {
            return compact ? "明\(time)" : "明天 \(time)"
        }
        return "\(calendar.component(.month, from: reset))/\(calendar.component(.day, from: reset)) \(time)"
    }

    /// Absolute date → tomorrow → today → pending. No new quota query is needed.
    func resetTransitions(after now: Date, calendar: Calendar = BeijingTime.calendar) -> [Date] {
        guard let reset, reset > now else { return [] }
        let resetDay = calendar.startOfDay(for: reset)
        let previousDay = calendar.date(byAdding: .day, value: -1, to: resetDay)
        let midnights = [previousDay, resetDay].compactMap { $0 }.filter { now < $0 && $0 < reset }
        return midnights + [reset]
    }
}

struct PlanRow: Codable, Equatable, Identifiable, Sendable {
    let id: PlanGroup
    let fiveHours: PlanLimit?
    let week: PlanLimit?
    let updated: Date
}

struct PlanSnapshot: Codable, Equatable, Sendable {
    var rows: [PlanRow] = []
    var failed: Set<PlanSource> = []
    var visible: Bool { !rows.isEmpty || !failed.isEmpty }
    var oldest: Date? { rows.map(\.updated).min() }
    func refreshProgress(since start: Date, compact: Bool) -> String {
        let completed = Set(rows.filter { $0.updated >= start }.map { $0.id.source }).subtracting(failed)
        if completed == [.codex] { return compact ? "Codex ✓" : "Codex 已更新" }
        if completed == [.antigravity] { return compact ? "AG ✓" : "Antigravity 已更新" }
        return compact ? "更新中" : "订阅更新中"
    }
    func stale(at now: Date) -> Bool {
        !failed.isEmpty || oldest.map { now.timeIntervalSince($0) > 15 * 60 } == true ||
            rows.contains { row in
                [row.fiveHours, row.week].contains { ($0?.reset ?? .distantFuture) <= now }
            }
    }
    mutating func replace(_ source: PlanSource, with values: [PlanRow]?) {
        guard let values else {
            failed.insert(source) // Keep last good values and their original timestamps.
            return
        }
        failed.remove(source)
        rows.removeAll { $0.id.source == source }
        rows.append(contentsOf: values.filter { $0.id.source == source })
        rows.sort { PlanGroup.allCases.firstIndex(of: $0.id)! < PlanGroup.allCases.firstIndex(of: $1.id)! }
    }

    // A disabled source has neither rows nor a failure marker, including in v1 caches.
    func sourcesToRefresh(at now: Date, force: Bool, tolerance: TimeInterval = 0) -> [PlanSource] {
        PlanSource.allCases.filter { source in
            if failed.contains(source) { return true }
            return rows.contains { row in
                guard row.id.source == source else { return false }
                return force || now.timeIntervalSince(row.updated) >= source.refreshInterval - tolerance ||
                    [row.fiveHours, row.week].contains { ($0?.reset ?? .distantFuture) <= now }
            }
        }
    }

    mutating func mergeWidgetResult(_ source: PlanSource, rows result: [PlanRow]?, started: Date) {
        let current = rows.filter { $0.id.source == source }
        // The user may have disabled this source or obtained newer results in the app.
        guard !current.isEmpty || failed.contains(source),
              !current.contains(where: { $0.updated > started }) else { return }
        replace(source, with: result)
    }
}

/// Only fixed provider names go in, only normalized rows come back.
@objc(PlanQuerying) protocol PlanQuerying {
    func query(_ name: String, interactive: Bool, reply: @escaping (Data?) -> Void)
    func refreshDesktop(_ id: String, reply: @escaping () -> Void)
}

enum PlanParser {
    enum Failure: Error { case missing, response, timeout, unavailable }

    private struct CodexReply: Decodable {
        struct Window: Decodable {
            let usedPercent: Double
            let windowDurationMins: Int?
            let resetsAt: Double?
        }
        struct Bucket: Decodable {
            let limitId: String?
            let primary: Window?
            let secondary: Window?
        }
        struct Limits: Decodable {
            let rateLimits: Bucket?
            let rateLimitsByLimitId: [String: Bucket]?
        }
        let result: Limits
    }
    static func codex(_ data: Data, now: Date = Date()) throws -> [PlanRow] {
        let limits = try JSONDecoder().decode(CodexReply.self, from: data).result
        guard let bucket = limits.rateLimitsByLimitId?["codex"] ?? limits.rateLimits,
              bucket.limitId == nil || bucket.limitId == "codex" else { throw Failure.response }
        var five, weekly: PlanLimit?
        for w in [bucket.primary, bucket.secondary].compactMap({ $0 }) {
            guard (0...100).contains(w.usedPercent) else { throw Failure.response }
            let value = PlanLimit(remaining: (100 - w.usedPercent) / 100,
                                  reset: w.resetsAt.map(Date.init(timeIntervalSince1970:)))
            switch w.windowDurationMins {
            case 300: five = value
            case 10080: weekly = value
            default: continue // Never label the first window as 5h based on its position.
            }
        }
        guard five != nil || weekly != nil else { throw Failure.response }
        return [PlanRow(id: .codex, fiveHours: five, week: weekly, updated: now)]
    }

    private struct AgyReply: Decodable {
        struct Bucket: Decodable {
            let id: String?
            let window: String
            let remaining_fraction: Double?
            let reset_time: String?
        }
        struct Group: Decodable { let name: String; let buckets: [Bucket] }
        struct Usage: Decodable { let groups: [Group] }
        struct Command: Decodable { let data: Usage }
        let command: Command
    }
    /// agy usage --json writes one object before shutting down. Only accept
    /// a complete, validated reply, even if a pipe read ends on a nested brace.
    static func completeAntigravityReply(_ data: Data) -> [PlanRow]? {
        guard data.last(where: { $0 > 32 }) == 0x7d else { return nil }
        return try? antigravity(data)
    }

    static func antigravity(_ data: Data, now: Date = Date()) throws -> [PlanRow] {
        let usage = try JSONDecoder().decode(AgyReply.self, from: data).command.data
        let iso = ISO8601DateFormatter()
        let fractions = ISO8601DateFormatter()
        fractions.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var rows: [PlanRow] = []
        for group in usage.groups {
            let id: PlanGroup
            if group.buckets.contains(where: { $0.id?.hasPrefix("gemini-") == true }) ||
                group.name.localizedCaseInsensitiveContains("gemini") {
                id = .gemini
            } else if group.buckets.contains(where: { $0.id?.hasPrefix("3p-") == true }) ||
                        group.name.localizedCaseInsensitiveContains("claude") {
                id = .claudeGPT
            } else { continue }
            var five, weekly: PlanLimit?
            for bucket in group.buckets {
                guard let left = bucket.remaining_fraction else { continue }
                guard (0...1).contains(left) else { throw Failure.response }
                let reset = bucket.reset_time.flatMap { iso.date(from: $0) ?? fractions.date(from: $0) }
                let value = PlanLimit(remaining: left, reset: reset)
                switch bucket.window {
                case "weekly": weekly = value
                case "5h": five = value
                default: continue
                }
            }
            if five != nil || weekly != nil {
                guard !rows.contains(where: { $0.id == id }) else { throw Failure.response }
                rows.append(PlanRow(id: id, fiveHours: five, week: weekly, updated: now))
            }
        }
        guard !rows.isEmpty else { throw Failure.response }
        return rows
    }
}
