import Foundation
import Darwin
import OSLog

/// 公开预告独立于账户额度。只保留类别、原帖编号和时间，不写入个人重置窗口。
struct ResetNotice: Codable, Equatable, Sendable {
    enum Topic: String, Codable, Sendable {
        case reset, boost, credits

        var title: String {
            switch self {
            case .reset: "Codex 重置预告"
            case .boost: "额度提升预告"
            case .credits: "额度发放预告"
            }
        }
    }

    let topic: Topic
    let postID: String
    let published: Date
    let deadline: Date?
    let expires: Date
    var windowStart: Date?
    var sourceZoneID: String?
    var hasWindow: Bool { windowStart != nil && deadline != nil }
    // Include source credit on the same surface for distributed builds.
    static let showFeedCredit = true
    var originalCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = sourceZoneID.flatMap(TimeZone.init(identifier:)) ?? TimeZone(secondsFromGMT: 0)!
        return calendar
    }
    var originalLabel: String {
        let zone = originalCalendar.timeZone
        if zone.identifier == "America/Los_Angeles" { return "美西时间" }
        if zone.secondsFromGMT(for: windowStart ?? published) == 0 { return "原时 UTC" }
        return zone.abbreviation(for: windowStart ?? published) ?? "原时区"
    }
    var caption: String {
        if hasWindow { return "具体时刻未定" }
        return deadline == nil ? "发帖时间" : "预计截止"
    }
    var originalText: String { timeText(calendar: originalCalendar) }
    var announcement: String {
        let times = "\(originalLabel)  \(originalText)\n北京时间  \(timeText())"
        return Self.showFeedCredit ? times + "\nData: codex-reset.com" : times
    }
    static let sourceURL = URL(string: "https://codex-reset.com/")!
    private static let postPrefix = "https://x.com/thsottiaux/status/"
    var postURL: URL { URL(string: Self.postPrefix + postID) ?? Self.sourceURL }

    static func isNoticeLink(_ url: URL) -> Bool {
        if url == sourceURL { return true }
        guard url.absoluteString.hasPrefix(postPrefix) else { return false }
        let digits = url.absoluteString.dropFirst(postPrefix.count)
        return (15...21).contains(digits.count) && digits.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// A Pacific calendar day can straddle two Beijing dates. Convert the two
    /// absolute bounds independently, including across daylight-saving changes.
    func timeText(calendar: Calendar = BeijingTime.calendar) -> String {
        func stamp(_ time: Date, includeDate: Bool = true) -> String {
            let clock = String(format: "%02d:%02d", calendar.component(.hour, from: time),
                               calendar.component(.minute, from: time))
            guard includeDate else { return clock }
            return "\(calendar.component(.month, from: time))/\(calendar.component(.day, from: time)) \(clock)"
        }
        guard let deadline else { return stamp(published) }
        // A day ending at 23:59:59.999 is shown up to the following minute.
        let end = Date(timeIntervalSince1970: ceil(deadline.timeIntervalSince1970 / 60) * 60)
        guard let start = windowStart else { return stamp(end) }
        let acrossDays = !calendar.isDate(start, inSameDayAs: end)
        return "\(stamp(start)) – \(stamp(end, includeDate: acrossDays))"
    }

    private struct Window: Decodable {
        let start_at, end_at, time_zone: String?
    }

    private struct Forecast: Decodable {
        struct Signal: Decodable {
            let tweet_id, url, at, signal_type: String?
            let active: Bool?
            let window: Window?
        }
        struct Outlook: Decodable { let display_signal: Signal? }
        let updated_at: String
        let last_reset_at: String?
        let stale: Bool?
        let official_signal, teased_window: Signal?
        let reset_outlook: Outlook?
    }

    private struct Feed: Decodable {
        struct Signal: Decodable {
            let tweet_id: String?
            let active: Bool?
        }
        struct Event: Decodable {
            let id, group, url, announced_at: String?
            let preview: Bool?
            let announcement_state, reset_verification_status, effective_at: String?
            let observed_at, observation_result: String?
            let official_window: Window?
        }
        let fetched_at: String
        let stale: Bool
        let signal: Signal?
        let events: [Event]
    }

    private static func timestamp(_ raw: String) -> Date? {
        // A time-only format omits the date and offset on older macOS releases.
        // Both API endpoints send full ISO 8601 timestamps with optional fractions.
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: raw.contains("."))
        return try? Date(raw, strategy: format)
    }

    // Keep only normalized public information in the app/widget cache. A failed
    // endpoint retains its own bounded result, independently of the other endpoint.
    struct Page: Codable, Equatable {
        var updated: Date
        var notices: [ResetNotice]
        var lastReset: Date?
        var settled: Set<String> = []
    }

    private static func make(topic: Topic, id: String?, address: String?, at: String?,
                             window: Window?, effectiveAt: String? = nil, fetched: Date, now: Date) -> ResetNotice? {
        guard let id, let address, address == postPrefix + id,
              let url = URL(string: address), isNoticeLink(url),
              let published = at.flatMap(timestamp), published <= now else { return nil }
        let deadline = window?.end_at.flatMap(timestamp)
        if window?.end_at != nil && deadline == nil { return nil }
        let start = window?.start_at.flatMap(timestamp)
        if window?.start_at != nil && start == nil { return nil }
        if let start, let deadline, start >= deadline { return nil }
        let effective = effectiveAt.flatMap(timestamp)
        if effectiveAt != nil && effective == nil { return nil }
        let stop = min(deadline ?? published.addingTimeInterval(86400), effective ?? .distantFuture)
        // Cover the next hourly poll, including publication and network lag.
        // An older upstream copy cannot keep extending the banner indefinitely.
        let expires = min(stop, now.addingTimeInterval(ResetNoticeReader.interval + 300),
                          fetched.addingTimeInterval(ResetNoticeReader.interval + 600))
        guard expires > now else { return nil }
        let sourceZone = window?.time_zone.flatMap(TimeZone.init(identifier:))
        return ResetNotice(topic: topic, postID: id, published: published, deadline: deadline,
                           expires: expires, windowStart: start, sourceZoneID: sourceZone?.identifier)
    }

    /// The forecast may have a dated commitment and a newer clarification whose
    /// post isn't flagged as an event in /feed. Never turn probabilities into alerts.
    static func forecastPage(_ data: Data, now: Date) throws -> Page? {
        let forecast = try JSONDecoder().decode(Forecast.self, from: data)
        guard forecast.stale != true, let fetched = timestamp(forecast.updated_at),
              (-300..<3600).contains(now.timeIntervalSince(fetched)) else { return nil }
        let lastReset = forecast.last_reset_at.flatMap(timestamp)
        if forecast.last_reset_at != nil && lastReset == nil { return nil }
        let official = forecast.official_signal ?? forecast.reset_outlook?.display_signal
        let notices = [forecast.teased_window, official].compactMap { value -> ResetNotice? in
            guard let value, value.active != false, value.window?.end_at != nil,
                  value.signal_type != "retracted", value.signal_type != "confirmed",
                  let item = make(topic: .reset, id: value.tweet_id, address: value.url, at: value.at,
                                  window: value.window, fetched: fetched, now: now),
                  item.published > (lastReset ?? .distantPast) else { return nil }
            return item
        }
        return Page(updated: fetched, notices: notices, lastReset: lastReset)
    }

    static func feedPage(_ data: Data, now: Date) throws -> Page? {
        let feed = try JSONDecoder().decode(Feed.self, from: data)
        guard !feed.stale, let fetched = timestamp(feed.fetched_at),
              (-300..<3600).contains(now.timeIntervalSince(fetched)) else { return nil }
        let settled = Set(feed.events.compactMap { event -> String? in
            guard event.group == "reset", let id = event.id, event.url == postPrefix + id,
                  event.observed_at != nil || event.observation_result == "reset_observed" ||
                  event.reset_verification_status == "verified" || event.announcement_state == "retracted" ||
                  event.announcement_state == "withdrawn" else { return nil }
            return id
        })
        let notices = feed.events.compactMap { event -> ResetNotice? in
            guard event.preview == true, let topic = event.group.flatMap(Topic.init(rawValue:)),
                  let id = event.id, !settled.contains(id),
                  event.announcement_state == nil || event.announcement_state == "hinted",
                  event.reset_verification_status == nil || event.reset_verification_status == "pending"
            else { return nil }
            if topic == .reset {
                if feed.signal?.tweet_id == id {
                    guard feed.signal?.active == true else { return nil }
                } else if event.announcement_state != "hinted" { return nil }
            }
            return make(topic: topic, id: id, address: event.url, at: event.announced_at,
                        window: event.official_window, effectiveAt: event.effective_at, fetched: fetched, now: now)
        }
        return Page(updated: fetched, notices: notices, settled: settled)
    }

    static func active(_ data: Data, now: Date) throws -> [ResetNotice] {
        try feedPage(data, now: now)?.notices ?? []
    }

    static func parse(_ data: Data, now: Date) throws -> ResetNotice? {
        try active(data, now: now).max { $0.published < $1.published }
    }

    static func newest(feed: Page?, forecast: Page?, now: Date, resetsOnly: Bool = false) -> ResetNotice? {
        let candidates = (forecast?.notices ?? []) + (feed?.notices ?? [])
        return candidates.filter {
            $0.expires > now && $0.published <= now && isNoticeLink($0.postURL) &&
            ($0.topic != .reset ? !resetsOnly :
                $0.published > (forecast?.lastReset ?? .distantPast) && feed?.settled.contains($0.postID) != true)
        }.max {
            if $0.published != $1.published { return $0.published < $1.published }
            return !$0.hasWindow && $1.hasWindow
        }
    }

    static func displayChanged(_ previous: ResetNotice?, _ next: ResetNotice?) -> Bool {
        // Rolling freshness changes every poll. Only visible changes need a WidgetKit reload.
        guard let previous, let next else { return previous != next }
        return previous.postID != next.postID || previous.topic != next.topic ||
            previous.timeText() != next.timeText() || previous.originalText != next.originalText ||
            previous.originalLabel != next.originalLabel || previous.caption != next.caption
    }
}

/// 中号订阅总览与重置提醒共用缓存。没有预告也要缓存，避免重绘时重复联网。
actor ResetNoticeReader {
    static let shared = ResetNoticeReader()
    private static let log = Logger(subsystem: SharedStore.widgetBundleIdentifier, category: "notices")
    private var pending: Task<ResetNotice?, Never>?
    static let interval: TimeInterval = 3600
    private static let minimumInterval: TimeInterval = 60

    struct Cache: Codable {
        var feed: ResetNotice.Page?
        var forecast: ResetNotice.Page?
        var nextCheck = Date.distantPast
        var earliestRequest: Date?
        var notice: ResetNotice?
        var lastSuccess: Date?

        var nextAutomaticCheck: Date {
            // Existing v4 caches used nextCheck for the one-minute server limit.
            guard earliestRequest == nil, let lastSuccess else { return nextCheck }
            return max(nextCheck, lastSuccess.addingTimeInterval(ResetNoticeReader.interval))
        }

        // Reserve a single poll for all widget sizes, app and manual refresh. Leave
        // the previous content on disk while fetching, including after a crash.
        mutating func reserve(now: Date, manual: Bool = false) -> Bool {
            guard now >= (earliestRequest ?? nextCheck), manual || now >= nextAutomaticCheck else { return false }
            earliestRequest = now.addingTimeInterval(ResetNoticeReader.minimumInterval)
            nextCheck = now.addingTimeInterval(ResetNoticeReader.interval)
            return true
        }

        mutating func merge(feed newFeed: ResetNotice.Page?, forecast newForecast: ResetNotice.Page?,
                            now: Date, retryAfter: Date? = nil) -> Bool {
            if let retryAfter {
                earliestRequest = max(earliestRequest ?? nextCheck, retryAfter)
                nextCheck = max(nextCheck, retryAfter)
            }
            if let newFeed, newFeed.updated >= (feed?.updated ?? .distantPast) {
                feed = newFeed
                lastSuccess = now
            }
            if let newForecast, newForecast.updated >= (forecast?.updated ?? .distantPast) {
                forecast = newForecast
                lastSuccess = now
            }
            let old = notice
            notice = ResetNotice.newest(feed: feed, forecast: forecast, now: now)
            // Renew the timeline before a still-current preview's old expiry.
            if let old, let notice, old.expires.timeIntervalSince(now) <= 600,
               notice.expires > old.expires { return true }
            return ResetNotice.displayChanged(old, notice)
        }

        static var path: URL? { SharedStore.containerURL?.appendingPathComponent("codex-notice-v4.json") }
        static func read() -> Cache {
            guard let path, let data = try? Data(contentsOf: path),
                  let cache = try? JSONDecoder().decode(Self.self, from: data) else { return Cache() }
            return cache
        }

        static func edit(_ change: (inout Cache) -> Bool) throws -> Bool {
            guard let path else { throw CocoaError(.fileWriteUnknown) }
            let fd = open(path.appendingPathExtension("lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
            defer { close(fd) }
            guard flock(fd, LOCK_EX) == 0 else { throw CocoaError(.fileWriteUnknown) }
            var cache = read()
            guard change(&cache) else { return false }
            try JSONEncoder().encode(cache).write(to: path, options: .atomic)
            return true
        }
    }

    static func cached(at now: Date) -> ResetNotice? {
        guard let notice = Cache.read().notice, notice.expires > now,
              ResetNotice.isNoticeLink(notice.postURL) else { return nil }
        return notice
    }

    static var nextPollDelay: TimeInterval {
        let delay = Cache.read().nextAutomaticCheck.timeIntervalSinceNow
        return delay > 0 ? min(interval, delay + 0.1) : interval
    }

    func load(enabled: Bool, manual: Bool = false) async -> ResetNotice? {
        guard enabled else { return nil }
        if let pending {
            // A timeline requested by a faster quota result can render now.
            if manual { return await pending.value }
            return Self.cached(at: Date())
        }
        let start = Date()
        if !manual {
            let cache = Cache.read()
            if start < cache.nextAutomaticCheck {
                guard let notice = cache.notice, notice.expires > start,
                      ResetNotice.isNoticeLink(notice.postURL) else { return nil }
                return notice
            }
        }
        do {
            guard try Cache.edit({ $0.reserve(now: start, manual: manual) }) else {
                if manual { Self.log.notice("Manual notice check reused shared result during cooldown") }
                return Self.cached(at: start)
            }
        } catch {
            Self.log.error("Cannot reserve shared notice refresh")
            return Self.cached(at: start)
        }
        Self.log.notice("Checking public notices manual=\(manual, privacy: .public)")
        let task = Task { await Self.fetch(start: start) }
        pending = task
        defer { pending = nil }
        return await task.value
    }

    static func retryInterval(_ header: String?, now: Date) -> TimeInterval {
        guard let header else { return 300 }
        if let seconds = Int(header) { return max(65, Double(seconds)) }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = TimeZone(secondsFromGMT: 0)
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return max(65, format.date(from: header)?.timeIntervalSince(now) ?? 300)
    }

    private enum Endpoint: String { case forecast, feed }
    private struct Response {
        var page: ResetNotice.Page?
        var retryAfter: Date?
    }

    private static func read(_ endpoint: Endpoint, session: URLSession) async -> Response {
        let url = ResetNotice.sourceURL.appendingPathComponent("api").appendingPathComponent(endpoint.rawValue)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        request.setValue("QuotaGlance/1.0 (+https://github.com/zhaoyiming/QuotaGlance)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, http.url?.host == url.host,
                  http.url?.scheme == "https" else { throw URLError(.badServerResponse) }
            if http.statusCode == 429 || http.statusCode == 503 {
                let now = Date()
                let delay = retryInterval(http.value(forHTTPHeaderField: "Retry-After"), now: now)
                log.error("Public \(endpoint.rawValue, privacy: .public) backoff \(delay, privacy: .public)s")
                return Response(retryAfter: now.addingTimeInterval(delay))
            }
            guard http.statusCode == 200, data.count < 1_000_000 else { throw URLError(.badServerResponse) }
            let page = try endpoint == .forecast
                ? ResetNotice.forecastPage(data, now: Date()) : ResetNotice.feedPage(data, now: Date())
            return Response(page: page)
        } catch {
            log.error("Public \(endpoint.rawValue, privacy: .public) failed code=\((error as NSError).code, privacy: .public)")
            return Response()
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 8
        return URLSession(configuration: config)
    }()

    private static func fetch(start: Date) async -> ResetNotice? {
        async let a = read(.forecast, session: session)
        async let b = read(.feed, session: session)
        let (forecast, feed) = await (a, b)
        let now = Date()
        var changed = false
        var reset: ResetNotice?
        do {
            let saved = try Cache.edit { cache in
                guard abs(cache.nextCheck.timeIntervalSince(start) - interval) < 0.01 else { return false }
                changed = cache.merge(feed: feed.page, forecast: forecast.page, now: now,
                                      retryAfter: [feed.retryAfter, forecast.retryAfter].compactMap { $0 }.max())
                reset = ResetNotice.newest(feed: cache.feed, forecast: cache.forecast, now: now, resetsOnly: true)
                return true
            }
            guard saved else { return cached(at: now) }
        } catch {
            log.error("Cannot save shared notice refresh")
            return cached(at: now)
        }
        log.notice("Public forecast=\(forecast.page != nil, privacy: .public) feed=\(feed.page != nil, privacy: .public) reset=\(reset != nil, privacy: .public) changed=\(changed, privacy: .public)")
        if changed { WidgetReloader.reload() }
        if feed.page != nil || forecast.page != nil {
            CodexAlerts.update { $0.observe(preview: reset, now: now) }
            await CodexAlerts.refresh()
        }
        return cached(at: now)
    }
}
