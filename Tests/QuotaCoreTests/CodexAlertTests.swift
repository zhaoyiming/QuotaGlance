import Foundation
@testable import QuotaCore

enum CodexAlertTests {
    static let suite = TestSuite("Codex 系统通知", [
        ("北京时间跨年，日期标签与时间线同步切换", beijing),
        ("首次启用不补历史预告，只接受有效的新重置预告", previews),
        ("同时存在增额和重置时两类消息互不遮挡", mixedFeed),
        ("时间到、旧数据、查询失败、单独变更日期或增额均不确认重置", negative),
        ("两个窗口一起恢复时合并，进程重启也不重复提醒", restored),
        ("提前恢复、重置后已使用和只有周限额的账号", weekly),
        ("关闭来源或停用通知后重新启用不补发", disabled),
        ("跨进程认领、失败重试、过期与测试隔离", delivery)
    ])
    static let now = try! Date("2026-12-31T16:05:00Z", strategy: .iso8601)
    static func time(_ offset: Double) -> Date { now.addingTimeInterval(offset) }
    static func sample(_ t: Double, _ ratio: Double, end: Double, both: Bool = false,
                       group: PlanGroup = .codex) -> PlanRow {
        let limit = PlanLimit(remaining: ratio, reset: time(end))
        return PlanRow(id: group, fiveHours: both ? limit : nil, week: limit, updated: time(t))
    }
    static func state(_ initial: PlanRow? = nil) -> CodexAlertState {
        var state = CodexAlertState()
        state.configure(previews: true, personal: true, now: now, current: initial)
        return state
    }
    static func beijing() throws {
        let limit = PlanLimit(remaining: 0.1, reset: now)
        try Expect.equal(BeijingTime.stamp(now), "1/1 00:05")
        try Expect.equal(BeijingTime.clock(time(-360)), "23:59")
        try Expect.equal(limit.resetText(at: time(-360), compact: false), "明天 00:05")
        try Expect.equal(limit.resetTransitions(after: time(-360)), [time(-300), now])
    }
    static func previews() throws {
        var s = state()
        func post(_ topic: ResetNotice.Topic, _ t: Double, _ expiry: Double = 600) -> ResetNotice {
            ResetNotice(topic: topic, postID: "1234567891234567890", published: time(t),
                        deadline: time(120), expires: time(expiry))
        }
        for n in [post(.reset, -1), post(.boost, 1), post(.credits, 1), post(.reset, 1, 3), post(.reset, 5)] {
            s.observe(preview: n, now: time(4))
        }
        try Expect.isTrue(s.pending.isEmpty)
        s.observe(preview: post(.reset, 1), now: time(4))
        let alert = try Expect.notNil(s.claim(now: time(4), includeTest: false))
        try Expect.equal(alert.kind, .preview)
        try Expect.isTrue(alert.body.contains("北京时间  1/1 00:07"))
        try Expect.isTrue(alert.title.contains("预计截止"))
        s.complete(alert)
        s.observe(preview: post(.reset, 2), now: time(7))
        try Expect.isTrue(s.pending.isEmpty)
    }
    static func mixedFeed() throws {
        var boost = ResetNoticeTests.preview
        boost["group"] = "boost"
        boost["announced_at"] = "2026-12-29T07:00:00Z"
        boost["id"] = "1234567891234567891"
        boost["url"] = "https://x.com/thsottiaux/status/1234567891234567891"
        let payload: [String: Any] = ["fetched_at": "2026-12-29T08:59:00Z", "stale": false,
            "signal": ["tweet_id": ResetNoticeTests.id, "active": true],
            "events": [boost, ResetNoticeTests.preview]]
        let data = try JSONSerialization.data(withJSONObject: payload)
        let active = try ResetNotice.active(data, now: ResetNoticeTests.now)
        let preview = try Expect.notNil(active.first(where: { $0.topic == .reset }))
        try Expect.equal(preview.postID, ResetNoticeTests.id)
        try Expect.equal(try ResetNotice.parse(data, now: ResetNoticeTests.now)?.topic, .boost)
        var s = CodexAlertState()
        s.configure(previews: true, personal: false, now: preview.published.addingTimeInterval(-1), current: nil)
        s.observe(preview: preview, now: ResetNoticeTests.now)
        let alert = try Expect.notNil(s.pending.first)
        try Expect.isTrue(alert.body.hasPrefix("美西时间  12/29 00:00 – 12/30 00:00\n北京时间  12/29 16:00 – 12/30 16:00"))
        try Expect.equal(alert.body.contains("codex-reset.com"), ResetNotice.showFeedCredit)
        try Expect.isTrue(alert.title.contains("具体时刻未定"))
    }
    static func negative() throws {
        var s = state(sample(-10, 0.1, end: 10))
        s.observe(snapshot: .init(rows: [sample(2, 1, end: 15)], failed: [.codex]), now: time(2))
        s.observe(snapshot: .init(rows: [sample(-20, 1, end: 500)]), now: time(30))
        s.observe(snapshot: .init(rows: [sample(30, 0.1, end: 10)]), now: time(30))
        s.observe(snapshot: .init(rows: [sample(45, 0.1, end: 800)]), now: time(45))
        s.observe(snapshot: .init(rows: [sample(60, 0.3, end: 800)]), now: time(60))
        s.observe(snapshot: .init(rows: [sample(65, 1, end: 800, group: .gemini)]), now: time(65))
        s.observe(snapshot: .init(rows: [sample(75, 1, end: 900)]), now: time(75))
        try Expect.isTrue(s.pending.isEmpty)
    }
    static func restored() throws {
        var s = state()
        s.observe(snapshot: .init(rows: [sample(1, 0.1, end: 45, both: true)]), now: time(2))
        try Expect.isTrue(s.pending.isEmpty)
        let fresh = PlanSnapshot(rows: [sample(50, 1, end: 900, both: true)])
        s.observe(snapshot: fresh, now: time(50))
        let alert = try Expect.notNil(s.claim(now: time(50), includeTest: false))
        try Expect.equal(alert.kind, .personal)
        try Expect.isTrue(alert.body.contains("5 小时剩余 100%，每周剩余 100%"))
        try Expect.isTrue(alert.body.contains("北京时间 1/1 00:05"))
        s.complete(alert)
        var restart = try JSONDecoder().decode(CodexAlertState.self, from: JSONEncoder().encode(s))
        restart.observe(snapshot: fresh, now: time(60))
        restart.observe(snapshot: .init(rows: [sample(70, 1, end: 900, both: true)]), now: time(70))
        try Expect.isTrue(restart.pending.isEmpty)
    }
    static func weekly() throws {
        for (end, remaining) in [(300.0, 1.0), (15.0, 0.89), (300.0, 0.94)] {
            var s = state(sample(-1, 0.1, end: end))
            s.observe(snapshot: .init(rows: [sample(20, remaining, end: 6000)]), now: time(20))
            try Expect.equal(s.pending.count, 1)
            try Expect.isTrue(s.pending[0].body.hasPrefix("每周剩余"))
        }
    }
    static func disabled() throws {
        var s = state(sample(-1, 0.3, end: 20))
        s.configure(previews: true, personal: false, now: now, current: nil)
        s.observe(snapshot: .init(rows: [sample(40, 1, end: 500)]), now: time(41))
        s.configure(previews: false, personal: true, now: time(42), current: nil)
        s.observe(snapshot: .init(rows: [sample(43, 0.5, end: 500)]), now: time(44))
        s.observe(snapshot: .init(), now: time(45))
        s.observe(snapshot: .init(rows: [sample(46, 1, end: 1000)]), now: time(46))
        try Expect.isTrue(s.pending.isEmpty)
    }
    static func delivery() throws {
        var s = state()
        s.requestTest(now: now)
        try Expect.isNil(s.claim(now: now, includeTest: false))
        let first = try Expect.notNil(s.claim(now: now, includeTest: true))
        try Expect.isNil(s.claim(now: time(20), includeTest: true))
        try Expect.equal(s.claim(now: time(65), includeTest: true)?.id, first.id)
        try Expect.isNil(s.claim(now: time(305), includeTest: true))
        try Expect.isTrue(s.pending.isEmpty)
    }
}
