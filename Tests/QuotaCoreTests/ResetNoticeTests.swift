import Foundation
@testable import QuotaCore

enum ResetNoticeTests {
    static let suite = TestSuite("中号额度预告", [
        ("预告时间戳兼容整秒、毫秒和跨日时区偏移", timestampFormats),
        ("美西整天预告保留北京时间的两个日期", localWindow),
        ("美西夏令时、同一天、仅给出截止时间", otherWindows),
        ("无效起点或倒序区间不展示", invalidWindow),
        ("排除日常帖、非预告、已撤回或已兑现事件", suppressed),
        ("时间窗口结束、过期数据和异常时间不展示", expired),
        ("无时间承诺时只展示发帖时间", untimed),
        ("只取最新的额度预告，不取无关话题", newest),
        ("原帖和数据来源只使用受限 HTTPS 链接", links),
        ("遵守 Retry-After 秒数和 HTTP 日期", backoff),
        ("预报接口独有的跨年重置预告和后续说明", forecastOnly),
        ("排除纯概率、过期、外链、已兑现和明确撤回的预报", rejectedForecasts),
        ("预告不依赖动态列表头条编号，撤回不再展示", independentHeadline),
        ("预告变化立即重绘，同一预告延长保鲜时间不反复刷新", reloadPolicy),
        ("两接口共用轮询节奏，同时刷新、限流和超时回退", pollAndFailover),
        ("每小时自动检查，手动刷新立即检查并从本次重新计时", hourly),
        ("升级时保留旧缓存和限流时间", migration),
        ("跨小时续期，中途撤回和截止仍立即生效", renewal),
    ])
    static let id = "1234567891234567890"
    static let now = try! Date("2026-12-29T09:00:00Z", strategy: .iso8601)
    static let preview: [String: Any] = [
        "id": id, "url": "https://x.com/thsottiaux/status/" + id,
        "announced_at": "2026-12-29T00:58:05.000Z",
        "preview": true, "group": "reset", "announcement_state": "hinted",
        "reset_verification_status": "pending",
        "official_window": ["start_at": "2026-12-29T08:00:00.000Z", "end_at": "2026-12-30T07:59:59.999Z",
                            "time_zone": "America/Los_Angeles"],
        "summary": "untrusted text"
    ]

    private static func parse(_ edits: [String: Any] = [:], active: Bool = true, stale: Bool = false,
                              fetched: String = "2026-12-29T08:59:00.000Z",
                              extra: [[String: Any]] = []) throws -> ResetNotice? {
        let body: [String: Any] = [
            "fetched_at": fetched, "stale": stale, "signal": ["tweet_id": id, "active": active],
            "events": [preview.merging(edits) { _, new in new }] + extra
        ]
        return try ResetNotice.parse(JSONSerialization.data(withJSONObject: body), now: now)
    }

    static func timestampFormats() throws {
        let fractional = try Expect.notNil(parse(
            ["announced_at": "2026-12-28T16:58:05.250-08:00"],
            fetched: "2026-12-29T16:59:00+08:00"))
        let whole = try Expect.notNil(parse(["announced_at": "2026-12-29T00:58:05Z"]))
        try Expect.equal(fractional.published.timeIntervalSince(whole.published), 0.25, accuracy: 0.001)
        try Expect.equal(fractional.timeText(), whole.timeText())
    }

    static func localWindow() throws {
        let notice = try Expect.notNil(parse())
        try Expect.equal(notice.topic, .reset)
        try Expect.equal(notice.timeText(), "12/29 16:00 – 12/30 16:00")
        try Expect.equal(notice.originalText, "12/29 00:00 – 12/30 00:00")
        try Expect.equal(notice.originalLabel, "美西时间")
        try Expect.equal(notice.caption, "具体时刻未定")
        try Expect.isTrue(notice.hasWindow)
        try Expect.equal(notice.expires, now.addingTimeInterval(3900))
        let saved = try JSONEncoder().encode(notice)
        try Expect.equal(try JSONDecoder().decode(ResetNotice.self, from: saved), notice)
        let normalized = String(decoding: saved, as: UTF8.self)
        try Expect.isTrue(!normalized.contains("untrusted"))
    }

    static func otherWindows() throws {
        let summer = try Expect.notNil(parse(["official_window": [
            "start_at": "2027-07-02T00:00:00-07:00", "end_at": "2027-07-02T23:59:59.999-07:00",
            "time_zone": "America/Los_Angeles"]]))
        try Expect.equal(summer.timeText(), "7/2 15:00 – 7/3 15:00")
        try Expect.equal(summer.originalText, "7/2 00:00 – 7/3 00:00")
        let transition = try Expect.notNil(parse(["official_window": [
            "start_at": "2027-03-14T08:00:00Z", "end_at": "2027-03-15T06:59:59.999Z",
            "time_zone": "America/Los_Angeles"]]))
        try Expect.equal(transition.originalText, "3/14 00:00 – 3/15 00:00")
        try Expect.equal(transition.timeText(), "3/14 16:00 – 3/15 15:00")
        let today = try Expect.notNil(parse(["official_window": [
            "start_at": "2026-12-29T08:00:00Z", "end_at": "2026-12-29T10:00:00Z"]]))
        try Expect.equal(today.timeText(), "12/29 16:00 – 18:00")
        try Expect.equal(today.originalText, "12/29 08:00 – 10:00")
        try Expect.equal(today.originalLabel, "原时 UTC")
        let by = try Expect.notNil(parse(["official_window": ["end_at": "2026-12-30T08:00:00Z"]]))
        try Expect.equal(by.timeText(), "12/30 16:00")
        try Expect.equal(by.caption, "预计截止")
        try Expect.isTrue(!by.hasWindow)
    }

    static func invalidWindow() throws {
        for start in ["invalid", "2026-12-30T08:00:00Z", "2026-12-30T09:00:00Z"] {
            try Expect.isNil(try parse(["official_window": [
                "start_at": start, "end_at": "2026-12-30T08:00:00Z"]]))
        }
    }

    static func suppressed() throws {
        try Expect.equal(try parse(active: false), nil)
        try Expect.equal(try parse(["preview": false]), nil)
        try Expect.equal(try parse(["group": "discussion"]), nil)
        try Expect.equal(try parse(["announcement_state": "announced"]), nil)
        try Expect.equal(try parse(["reset_verification_status": "verified"]), nil)
        try Expect.equal(try parse(["effective_at": "2026-12-29T08:59:00Z"]), nil)
    }

    static func expired() throws {
        try Expect.equal(try parse(stale: true), nil)
        try Expect.equal(try parse(fetched: "2026-12-29T07:00:00Z"), nil)
        try Expect.equal(try parse(["official_window": ["end_at": "2026-12-29T09:00:00Z"]]), nil)
        try Expect.equal(try parse(["official_window": ["end_at": "invalid"]]), nil)
        try Expect.equal(try parse(["announced_at": "2026-12-30T03:00:00Z"]), nil)
    }

    static func untimed() throws {
        let notice = try Expect.notNil(parse(["official_window": NSNull()]))
        try Expect.equal(notice.originalText, "12/29 00:58")
        try Expect.equal(notice.timeText(), "12/29 08:58")
        try Expect.equal(notice.caption, "发帖时间")
        try Expect.equal(try parse(["announced_at": "2026-12-28T06:00:00Z", "official_window": NSNull()]), nil)
    }

    static func newest() throws {
        var boost = preview
        boost["group"] = "boost"
        boost["announced_at"] = "2026-12-29T07:01:00Z"
        var other = boost
        other["group"] = "other"
        other["announced_at"] = "2026-12-29T07:02:00Z"
        try Expect.equal(try parse(extra: [other, boost])?.topic, .boost)
        try Expect.equal(try parse(["group": "credits"])?.topic, .credits)
    }

    static func links() throws {
        let url = try Expect.notNil(parse()?.postURL)
        try Expect.isTrue(ResetNotice.isNoticeLink(url))
        try Expect.isTrue(ResetNotice.isNoticeLink(ResetNotice.sourceURL))
        for raw in ["https://example.org/post", "https://x.com/other/status/" + id,
                    url.absoluteString + "?redirect=test", "https://x.com/thsottiaux/status/123"] {
            try Expect.equal(try parse(["url": raw]), nil)
            try Expect.isTrue(!ResetNotice.isNoticeLink(try Expect.notNil(URL(string: raw))))
        }
    }

    static func backoff() throws {
        try Expect.equal(ResetNoticeReader.retryInterval("900", now: now), 900)
        try Expect.equal(ResetNoticeReader.retryInterval("3", now: now), 65)
        try Expect.equal(ResetNoticeReader.retryInterval("Tue, 29 Dec 2026 09:08:00 GMT", now: now), 480)
        try Expect.equal(ResetNoticeReader.retryInterval(nil, now: now), 300)
    }

    private static let check = try! Date("2026-12-31T06:35:00Z", strategy: .iso8601)
    private static let newer = "1234567891234567891"
    private static func forecast(_ edits: [String: Any] = [:], at now: Date = check) throws -> ResetNotice.Page? {
        let window = ["time_zone": "America/Los_Angeles", "start_at": "2026-12-31T08:00:00Z",
                      "end_at": "2027-01-01T07:59:59.999Z"]
        let official: [String: Any] = ["tweet_id": id, "url": "https://x.com/thsottiaux/status/" + id,
             "at": "2026-12-31T04:13:28Z", "signal_type": "dated_commitment", "window": window]
        let tease: [String: Any] = ["tweet_id": newer, "url": "https://x.com/thsottiaux/status/" + newer,
             "at": "2026-12-31T05:36:44Z", "window": window, "day": "tomorrow"]
        let body: [String: Any] = ["updated_at": "2026-12-31T06:34:12Z", "official_signal": official,
             "teased_window": tease, "last_reset_at": "2026-12-30T01:37:03Z"]
        return try ResetNotice.forecastPage(JSONSerialization.data(withJSONObject: body.merging(edits) { _, new in new }),
                                            now: now)
    }

    static func forecastOnly() throws {
        let page = try Expect.notNil(forecast())
        let notice = try Expect.notNil(ResetNotice.newest(feed: nil, forecast: page, now: check))
        try Expect.equal(notice.postID, newer)
        try Expect.equal(notice.originalText, "12/31 00:00 – 1/1 00:00")
        try Expect.equal(notice.timeText(), "12/31 16:00 – 1/1 16:00")
        let withoutTease = try forecast(["teased_window": NSNull()])
        try Expect.equal(ResetNotice.newest(feed: nil, forecast: withoutTease, now: check)?.postID, id)
        var alerts = CodexAlertState()
        alerts.configure(previews: true, personal: true, now: check.addingTimeInterval(-86400), current: nil)
        alerts.observe(preview: notice, now: check)
        alerts.observe(preview: notice, now: check)
        try Expect.equal(alerts.pending.map(\.kind), [.preview])
    }

    static func rejectedForecasts() throws {
        try Expect.isNil(try forecast(["stale": true]))
        try Expect.isNil(try forecast(["updated_at": "2026-12-30T06:30:00Z"]))
        let external: [String: Any] = ["tweet_id": id, "url": "https://example.org/" + id,
             "at": "2026-12-31T04:00:00Z", "window": ["end_at": "2026-12-31T18:00:00Z"]]
        for edits: [String: Any] in [
            ["last_reset_at": "2026-12-31T06:30:00Z"],
            ["teased_window": NSNull(), "official_signal": NSNull(), "probabilities": ["rounded_24h": 99]],
            ["teased_window": external, "official_signal": NSNull()]
        ] {
            try Expect.equal(try forecast(edits)?.notices.count, 0)
        }
        let withdrawn = ResetNotice.Page(updated: check, notices: [], settled: [newer, id])
        try Expect.isNil(ResetNotice.newest(feed: withdrawn, forecast: try forecast(), now: check))
    }

    static func independentHeadline() throws {
        func page(_ edits: [String: Any]) throws -> ResetNotice.Page? {
            let payload: [String: Any] = ["fetched_at": "2026-12-29T08:59:00Z", "stale": false,
                "signal": ["active": true, "tweet_id": newer], "events": [preview.merging(edits) { _, new in new }]]
            return try ResetNotice.feedPage(JSONSerialization.data(withJSONObject: payload), now: now)
        }
        try Expect.equal(try page([:])?.notices.first?.postID, id)
        try Expect.equal(try page(["observation_result": "reset_observed"])?.notices.count, 0)
        try Expect.equal(try page(["announcement_state": "withdrawn"])?.notices.count, 0)
    }

    static func reloadPolicy() throws {
        var cache = ResetNoticeReader.Cache()
        var page = try Expect.notNil(forecast())
        try Expect.isTrue(cache.merge(feed: nil, forecast: page, now: check))
        page.updated = check
        let first = try Expect.notNil(page.notices.first)
        page.notices = [ResetNotice(topic: .reset, postID: first.postID, published: first.published,
            deadline: first.deadline, expires: check.addingTimeInterval(3600),
            windowStart: first.windowStart, sourceZoneID: first.sourceZoneID)]
        try Expect.isTrue(!cache.merge(feed: nil, forecast: page, now: check))
        page.notices[0].windowStart = check
        try Expect.isTrue(cache.merge(feed: nil, forecast: page, now: check))
        page.notices = []
        try Expect.isTrue(cache.merge(feed: nil, forecast: page, now: check))
        try Expect.isNil(cache.notice)
    }

    static func pollAndFailover() throws {
        var cache = ResetNoticeReader.Cache()
        try Expect.isTrue(cache.reserve(now: check))
        var widget = try JSONDecoder().decode(ResetNoticeReader.Cache.self, from: JSONEncoder().encode(cache))
        try Expect.isTrue(!widget.reserve(now: check.addingTimeInterval(59), manual: true))
        try Expect.isTrue(!widget.reserve(now: check.addingTimeInterval(60)))
        try Expect.isTrue(widget.reserve(now: check.addingTimeInterval(60), manual: true))
        let limit = check.addingTimeInterval(900)
        try Expect.isTrue(cache.merge(feed: nil, forecast: try forecast(), now: check, retryAfter: limit))
        try Expect.isTrue(!cache.reserve(now: check.addingTimeInterval(120), manual: true))
        try Expect.isTrue(cache.reserve(now: limit, manual: true))
        try Expect.isTrue(!cache.merge(feed: .init(updated: check, notices: []), forecast: nil, now: limit))
        try Expect.equal(cache.notice?.postID, newer)
        try Expect.isTrue(cache.merge(feed: nil, forecast: nil, now: check.addingTimeInterval(3901)))
        try Expect.isNil(cache.notice)
    }

    static func hourly() throws {
        var cache = ResetNoticeReader.Cache()
        try Expect.isTrue(cache.reserve(now: check))
        try Expect.isTrue(!cache.reserve(now: check.addingTimeInterval(3599)))
        try Expect.isTrue(cache.reserve(now: check.addingTimeInterval(3600)))
        try Expect.isTrue(cache.reserve(now: check.addingTimeInterval(3720), manual: true))
        try Expect.isTrue(!cache.reserve(now: check.addingTimeInterval(7200)))
        try Expect.isTrue(cache.reserve(now: check.addingTimeInterval(7320)))
        let limit = check.addingTimeInterval(12000)
        _ = cache.merge(feed: nil, forecast: nil, now: check.addingTimeInterval(7321), retryAfter: limit)
        try Expect.isTrue(!cache.reserve(now: check.addingTimeInterval(11000)))
        try Expect.isTrue(!cache.reserve(now: check.addingTimeInterval(11000), manual: true))
        try Expect.isTrue(cache.reserve(now: limit))
    }

    static func migration() throws {
        let legacy = try JSONEncoder().encode(["nextCheck": check.addingTimeInterval(60), "lastSuccess": check])
        var cache = try JSONDecoder().decode(ResetNoticeReader.Cache.self, from: legacy)
        try Expect.equal(cache.nextAutomaticCheck, check.addingTimeInterval(3600))
        try Expect.isTrue(!cache.reserve(now: check.addingTimeInterval(90)))
        try Expect.isTrue(!cache.reserve(now: check.addingTimeInterval(45), manual: true))
        try Expect.isTrue(cache.reserve(now: check.addingTimeInterval(90), manual: true))
    }

    static func renewal() throws {
        var cache = ResetNoticeReader.Cache()
        var page = try Expect.notNil(forecast())
        try Expect.isTrue(cache.merge(feed: nil, forecast: page, now: check))
        let later = check.addingTimeInterval(3600)
        try Expect.isTrue(try Expect.notNil(cache.notice).expires > later)
        page = try Expect.notNil(forecast(["updated_at": "2026-12-31T07:34:12Z"], at: later))
        try Expect.isTrue(cache.merge(feed: nil, forecast: page, now: later))
        try Expect.isTrue(!cache.merge(feed: nil, forecast: page, now: later))
        page.notices = []
        try Expect.isTrue(cache.merge(feed: nil, forecast: page, now: later))
        let close = try parse(["official_window": ["end_at": "2026-12-29T09:02:00Z"]])
        try Expect.equal(close?.expires, now.addingTimeInterval(120))
    }
}
