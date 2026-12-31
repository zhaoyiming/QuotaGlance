import Foundation
@testable import QuotaCore

enum PlanQuotaTests {
    static let suite = TestSuite("本机订阅额度", [
        ("Codex 只返回每周窗口时不虚构 5h", weekly),
        ("按窗口长度及 codex 分组取值", multi),
        ("Antigravity 两组与重置时间", groups),
        ("Antigravity 分段回复只在完整且有效时提前返回", partialReply),
        ("按指定日期显示重置时间，跨年后切换为今天", resetLabels),
        ("重置时间缺失、正好午夜和已到期", resetBoundaries),
        ("缓存中的 Claude/GPT 共享组明确标注来源", sharedLabel),
        ("缺失和越界不填满额度", malformed),
        ("失败保留旧时间，关闭独立清除", retention),
        ("桌面手动刷新忽略缓存年龄，自动刷新识别重置和失败", refreshPolicy),
        ("桌面请求仅能接手一次，超时交回小组件，更新状态会过期", handoff),
        ("独立刷新逐项展示、重启只补查缺失的订阅", partialDesktop),
        ("过期任务与失败结果不能显示为已更新", interruptedDesktop),
        ("跨进程同一订阅只能查询一次，两种订阅可同时查，结束后能再次查询", queryLease),
        ("Codex 两分钟刷新，Antigravity 五分钟刷新", separateIntervals),
        ("桌面查询不能恢复已停用来源或覆盖更新的结果", overlappingRefresh),
        ("只编码额度，丢弃其他字段", privacy),
        ("低额度百分比边界", rounding)
    ])

    static let fixture = Data(#"{"result":{"rateLimits":{"primary":{"windowDurationMins":10080,"usedPercent":48,"resetsAt":12345}}},"account":"PRIVATE_VALUE"}"#.utf8)
    static func weekly() throws {
        let row = try PlanParser.codex(fixture)[0]
        try Expect.equal(row.week?.percent, "52%")
        try Expect.equal(row.week?.reset?.timeIntervalSince1970, 12345)
        try Expect.equal(row.fiveHours, nil)
    }
    static func multi() throws {
        let raw = #"{"result":{"rateLimits":{"primary":{"usedPercent":5,"windowDurationMins":300}},"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":100,"windowDurationMins":10080},"secondary":{"usedPercent":1,"windowDurationMins":300}}}}}"#
        let row = try PlanParser.codex(Data(raw.utf8))[0]
        try Expect.equal(row.fiveHours?.percent, "99%")
        try Expect.equal(row.week?.percent, "0%")
    }
    static func groups() throws {
        let raw = #"{"command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"window":"weekly","remaining_fraction":0.806,"reset_time":"2026-12-24T03:27:37.120Z"},{"window":"5h","remaining_fraction":0.7,"reset_time":"2026-12-22T10:57:12Z"}]},{"name":"Claude and GPT models","buckets":[{"window":"weekly","remaining_fraction":1.0}]}]}}}"#
        let rows = try PlanParser.antigravity(Data(raw.utf8))
        try Expect.equal(rows.map(\.id), [.gemini, .claudeGPT])
        try Expect.equal(rows[0].week?.percent,"81%")
        try Expect.equal(rows[0].fiveHours?.percent,"70%")
        try Expect.isTrue(rows[0].week?.reset != nil && rows[0].fiveHours?.reset != nil)
        try Expect.equal(rows[1].week?.reset,nil)
        try Expect.equal(rows[1].fiveHours,nil)
    }
    static func partialReply() throws {
        let reply = Data(#"{"command":{"data":{"groups":[{"name":"Gemini","buckets":[{"window":"5h","remaining_fraction":0.5}]}]}}}"#.utf8)
        for end in reply.indices {
            try Expect.isNil(PlanParser.completeAntigravityReply(reply.prefix(end)))
        }
        try Expect.isNil(PlanParser.completeAntigravityReply(Data("{}".utf8)))
        try Expect.equal(PlanParser.completeAntigravityReply(reply)?.first?.id, .gemini)
        try Expect.equal(PlanParser.completeAntigravityReply(reply + Data("\r\n ".utf8))?.first?.fiveHours?.percent, "50%")
    }
    static func queryLease() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        do {
            let host = try Expect.notNil(PlanQueryLease(.codex, directory: dir))
            try withExtendedLifetime(host) {
                try Expect.isNil(PlanQueryLease(.codex, directory: dir))
                _ = try Expect.notNil(PlanQueryLease(.antigravity, directory: dir))
            }
        }
        _ = try Expect.notNil(PlanQueryLease(.codex, directory: dir))
    }

    static func partialDesktop() throws {
        let now = Date()
        let job = DesktopRefresh(id: UUID(), started: now, state: .widget)
        let decoded = try JSONDecoder().decode(DesktopRefresh.self, from: JSONEncoder().encode(job))
        try Expect.equal(job, decoded)
        try Expect.equal(job.pendingUntil(at: now), now.addingTimeInterval(15))
        let old = now.addingTimeInterval(-10)
        var snapshot = PlanSnapshot(rows: [
            PlanRow(id: .codex, fiveHours: nil, week: nil, updated: old),
            PlanRow(id: .gemini, fiveHours: nil, week: nil, updated: old)
        ])
        try Expect.equal(job.missingSources(in: snapshot), [.codex, .antigravity])
        try Expect.equal(snapshot.refreshProgress(since: now, compact: false), "订阅更新中")
        snapshot.replace(.codex, with: try PlanParser.codex(fixture, now: now))
        try Expect.equal(job.missingSources(in: snapshot), [.antigravity])
        try Expect.equal(snapshot.refreshProgress(since: now, compact: false), "Codex 已更新")
        snapshot.replace(.antigravity, with: [])
        try Expect.equal(job.missingSources(in: snapshot), [])
        snapshot.replace(.codex, with: [])
        snapshot.replace(.antigravity, with: [PlanRow(id: .gemini, fiveHours: nil, week: nil, updated: now)])
        try Expect.equal(snapshot.refreshProgress(since: now, compact: false), "Antigravity 已更新")
    }

    static func interruptedDesktop() throws {
        let now = Date()
        var job = DesktopRefresh(id: UUID(), started: now, state: .widget)
        var snapshot = PlanSnapshot(rows: try PlanParser.codex(fixture, now: now))
        snapshot.replace(.codex, with: nil)
        try Expect.equal(snapshot.refreshProgress(since: now, compact: false), "订阅更新中")
        try Expect.isNil(job.pendingUntil(at: now.addingTimeInterval(15)))
        try Expect.isTrue(job.needsRecovery(at: now.addingTimeInterval(16)))
        try Expect.isTrue(job.needsRecovery(at: now.addingTimeInterval(65)))
        try Expect.isTrue(!job.needsRecovery(at: now.addingTimeInterval(120)))
        try Expect.isTrue(!job.needsRecovery(at: now.addingTimeInterval(-1)))
        job.state = .finished
        try Expect.isTrue(!job.needsRecovery(at: now))
        job.state = .accepted
        try Expect.isTrue(!job.needsRecovery(at: now))
        try Expect.isTrue(job.needsRecovery(at: now.addingTimeInterval(65)))
        job.state = .publishing
        try Expect.isNil(job.pendingUntil(at: now))
        try Expect.isTrue(!job.needsRecovery(at: now.addingTimeInterval(65)))
    }

    static func handoff() throws {
        let now = Date()
        var request = DesktopRefresh(id: UUID(), started: now, state: .requested)
        try Expect.isNil(request.pendingUntil(at: now))
        try Expect.isTrue(!request.accept(at: now.addingTimeInterval(2)))
        try Expect.isTrue(request.accept(at: now.addingTimeInterval(0.05)))
        try Expect.isTrue(!request.accept(at: now.addingTimeInterval(0.1)))
        try Expect.equal(request.pendingUntil(at: now), now.addingTimeInterval(15))
        try Expect.isNil(request.pendingUntil(at: now.addingTimeInterval(15)))
        request.state = .local
        try Expect.isTrue(!request.accept(at: now))
        request.state = .finished
        try Expect.isNil(request.pendingUntil(at: now))
    }
    static func resetLabels() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try Expect.notNil(TimeZone(secondsFromGMT: 8 * 3600))
        let reset = try Date("2026-12-31T16:05:00Z", strategy: .iso8601)
        let limit = PlanLimit(remaining: 0.52, reset: reset)
        let jan1 = reset.addingTimeInterval(-300)
        let dec31 = jan1.addingTimeInterval(-86400)
        let dec30 = dec31.addingTimeInterval(-1)
        try Expect.equal(limit.resetTransitions(after: dec30, calendar: calendar), [dec31, jan1, reset])
        try Expect.equal(limit.resetText(at: dec30, compact: true, calendar: calendar), "1/1 00:05")
        try Expect.equal(limit.resetText(at: dec31, compact: true, calendar: calendar), "明00:05")
        try Expect.equal(limit.resetText(at: dec31, compact: false, calendar: calendar), "明天 00:05")
        try Expect.equal(limit.resetText(at: jan1, compact: true, calendar: calendar), "00:05")
        try Expect.equal(limit.resetText(at: jan1, compact: false, calendar: calendar), "今天 00:05")
    }
    static func resetBoundaries() throws {
        let midnight = BeijingTime.calendar.startOfDay(for: Date(timeIntervalSince1970: 1234567890))
        let limit = PlanLimit(remaining: 0, reset: midnight)
        try Expect.equal(limit.resetTransitions(after: midnight.addingTimeInterval(-60)), [midnight])
        try Expect.equal(limit.resetText(at: midnight, compact: false), "待刷新")
        try Expect.equal(limit.resetText(at: midnight.addingTimeInterval(1), compact: true), "待刷新")
        try Expect.equal(limit.resetTransitions(after: midnight), [])
        let missing = PlanLimit(remaining: 1, reset: nil)
        try Expect.isNil(missing.resetText(at: midnight, compact: true))
        try Expect.equal(missing.resetTransitions(after: midnight), [])
    }
    static func sharedLabel() throws {
        let raw = #"{"rows":[{"id":"codex","updated":1},{"id":"gemini","updated":2},{"id":"claudeGPT","updated":3,"week":{"remaining":0.52}}],"failed":[]}"#
        let snapshot = try JSONDecoder().decode(PlanSnapshot.self, from: Data(raw.utf8))
        try Expect.equal(snapshot.rows.map { $0.id.service }, ["OpenAI", "Antigravity", "Antigravity"])
        try Expect.equal(snapshot.rows.map { $0.id.label }, ["Codex", "Gemini", "Claude/GPT 共享"])
        try Expect.equal(snapshot.rows[2].week?.percent, "52%")
    }
    static func malformed() throws {
        for value in ["-0.2", "1.2", "null"] {
            let raw = #"{"command":{"data":{"groups":[{"name":"Gemini","buckets":[{"window":"weekly","remaining_fraction":\#(value)}]}]}}}"#
            try Expect.isTrue((try? PlanParser.antigravity(Data(raw.utf8))) == nil)
        }
        let bad = #"{"result":{"rateLimits":{"primary":{"usedPercent":40,"windowDurationMins":15}}}}"#
        try Expect.isTrue((try? PlanParser.codex(Data(bad.utf8))) == nil)
    }
    static func retention() throws {
        var snapshot = PlanSnapshot()
        let now = Date(timeIntervalSince1970: 12000)
        snapshot.replace(.codex, with: try PlanParser.codex(fixture, now: now))
        try Expect.isTrue(!snapshot.stale(at: now))
        try Expect.isTrue(snapshot.stale(at: now.addingTimeInterval(346)))
        snapshot.replace(.codex, with: nil)
        try Expect.equal(snapshot.oldest, now)
        try Expect.isTrue(snapshot.stale(at: now))
        snapshot.replace(.codex, with: [])
        try Expect.isTrue(!snapshot.visible)
    }
    static func refreshPolicy() throws {
        let now = Date(timeIntervalSince1970: 12340)
        var snapshot = PlanSnapshot()
        try Expect.equal(snapshot.sourcesToRefresh(at: now, force: true), [])
        snapshot.replace(.codex, with: try PlanParser.codex(fixture, now: now))
        try Expect.equal(snapshot.sourcesToRefresh(at: now, force: false), [])
        try Expect.equal(snapshot.sourcesToRefresh(at: now, force: true), [.codex])
        try Expect.equal(snapshot.sourcesToRefresh(at: now.addingTimeInterval(5), force: false), [.codex])
        snapshot.replace(.antigravity, with: nil)
        try Expect.equal(snapshot.sourcesToRefresh(at: now, force: false), [.antigravity])
        let fresh = PlanRow(id: .gemini, fiveHours: nil, week: PlanLimit(remaining: 1, reset: nil), updated: now)
        snapshot.replace(.antigravity, with: [fresh])
        try Expect.equal(snapshot.sourcesToRefresh(at: now.addingTimeInterval(299), force: false), [.codex])
        try Expect.equal(snapshot.sourcesToRefresh(at: now.addingTimeInterval(300), force: false), [.codex, .antigravity])
    }

    static func separateIntervals() throws {
        let now = Date(timeIntervalSince1970: 100)
        let rows = [PlanGroup.codex, .gemini].map {
            PlanRow(id: $0, fiveHours: nil, week: PlanLimit(remaining: 0.4, reset: nil), updated: now)
        }
        let snapshot = PlanSnapshot(rows: rows)
        try Expect.equal(snapshot.sourcesToRefresh(at: now.addingTimeInterval(118), force: false), [])
        try Expect.equal(snapshot.sourcesToRefresh(at: now.addingTimeInterval(118), force: false, tolerance: 12), [.codex])
        try Expect.equal(snapshot.sourcesToRefresh(at: now.addingTimeInterval(120), force: false), [.codex])
        try Expect.equal(snapshot.sourcesToRefresh(at: now.addingTimeInterval(300), force: false), [.codex, .antigravity])
    }
    static func overlappingRefresh() throws {
        let start = Date(timeIntervalSince1970: 12300)
        let newer = try PlanParser.codex(fixture, now: start.addingTimeInterval(1))
        var snapshot = PlanSnapshot(rows: newer)
        snapshot.mergeWidgetResult(.codex, rows: nil, started: start)
        try Expect.isTrue(snapshot.failed.isEmpty)
        snapshot.mergeWidgetResult(.codex, rows: nil, started: start.addingTimeInterval(2))
        try Expect.equal(snapshot.failed, [.codex])
        try Expect.equal(snapshot.rows, newer)
        snapshot.replace(.codex, with: [])
        snapshot.mergeWidgetResult(.codex, rows: newer, started: start)
        try Expect.isTrue(!snapshot.visible)
    }

    static func privacy() throws {
        let snapshot = PlanSnapshot(rows: try PlanParser.codex(fixture))
        let data = try JSONEncoder().encode(snapshot)
        try Expect.isTrue(!String(decoding:data,as:UTF8.self).contains("PRIVATE_VALUE"))
        try Expect.equal(try JSONDecoder().decode(PlanSnapshot.self, from: data), snapshot)
    }
    static func rounding() throws {
        let result = [0.0,0.001,0.999,1.0].map { PlanLimit(remaining:$0, reset:nil).percent }
        try Expect.equal(result, ["0%","<1%",">99%","100%"])
    }
}
