import Darwin
import Foundation
import OSLog

/// Persist the current interaction before returning to WidgetKit. If the
/// extension is relaunched, its next timeline can finish any missing rows.
struct DesktopRefresh: Codable, Equatable {
    enum State: String, Codable { case requested, accepted, publishing, finished, local, widget }
    let id: UUID
    let started: Date
    var state: State

    func pendingUntil(at now: Date) -> Date? {
        guard state == .accepted || state == .widget,
              (0..<15).contains(now.timeIntervalSince(started)) else { return nil }
        return started.addingTimeInterval(15)
    }

    func missingSources(in snapshot: PlanSnapshot) -> [PlanSource] {
        snapshot.sourcesToRefresh(at: started, force: true).filter { source in
            !snapshot.rows.contains { $0.id.source == source && $0.updated >= started }
        }
    }

    func needsRecovery(at date: Date) -> Bool {
        let age = date.timeIntervalSince(started)
        return (0..<120).contains(age) && (state == .widget || (state == .accepted && age >= 15))
    }

    static func recordWidgetRequest() -> Self? {
        edit { current in
            let now = Date()
            if let current, current.pendingUntil(at: now) != nil { return current }
            return Self(id: UUID(), started: now, state: .widget)
        }
    }

    func finish() {
        Self.edit { current in
            guard var current, current.id == id else { return nil }
            current.state = .finished
            return current
        }
    }

    /// The last reload is asynchronous. Don't exit before WidgetKit has
    /// requested a timeline containing the saved values. Bound the wait when
    /// macOS defers a reload or the user removes the widget mid-query.
    func publishAndWait() async {
        guard Self.edit({ current in
            guard var current, current.id == id, current.state == .accepted else { return nil }
            current.state = .publishing
            return current
        }) != nil else { return }
        WidgetReloader.reload()
        for delay in [80, 180, 500] {
            try? await Task.sleep(for: .milliseconds(delay))
            guard let current = Self.read(), current.id == id, current.state == .publishing else { return }
        }
        WidgetReloader.reload()
        try? await Task.sleep(for: .milliseconds(200))
        finish()
    }

    mutating func accept(at now: Date) -> Bool {
        guard state == .requested, (0..<1).contains(now.timeIntervalSince(started)) else { return false }
        state = .accepted
        return true
    }

    private static let directory: URL? = {
        guard let folder = SharedStore.containerURL?.appendingPathComponent("desktop-refresh", isDirectory: true)
        else { return nil }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        } catch { return nil }
    }()

    static func read() -> Self? {
        guard let url = directory?.appendingPathComponent("request.json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    @discardableResult
    private static func edit(_ change: (Self?) -> Self?) -> Self? {
        guard let directory else { return nil }
        let fd = open(directory.appendingPathComponent("lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { return nil }
        let old = read()
        guard let next = change(old) else { return nil }
        if next != old {
            do {
                try JSONEncoder().encode(next).write(to: directory.appendingPathComponent("request.json"), options: .atomic)
            } catch { return nil }
        }
        return next
    }

    static func offer() async -> Bool {
        let host = isListening
        #if QUOTA_HOST
        guard host else { return false }
        #endif
        let newID = UUID()
        guard let request = edit({ old in
            let now = Date()
            if let old, old.pendingUntil(at: now) != nil ||
                (old.state == .requested && (0..<1).contains(now.timeIntervalSince(old.started))) { return old }
            return Self(id: newID, started: now, state: .requested)
        }) else { return false }
        if request.state == .accepted { return true }
        if request.state == .widget { return false }
        #if !QUOTA_HOST
        // The extension must not hold the query locks across suspension. Wait
        // for the process that actually owns the work to acknowledge the ticket.
        if !host && request.id == newID {
            let connection = NSXPCConnection(serviceName: SharedStore.widgetBundleIdentifier + ".PlanQuery")
            connection.remoteObjectInterface = NSXPCInterface(with: PlanQuerying.self)
            connection.resume()
            let service = connection.remoteObjectProxyWithErrorHandler { _ in connection.invalidate() }
            (service as? PlanQuerying)?.refreshDesktop(request.id.uuidString) { connection.invalidate() }
        }
        #endif
        for _ in 0..<(host ? 12 : 40) {
            try? await Task.sleep(for: .milliseconds(10))
            guard let current = read(), current.id == request.id else { break }
            if current.state != .requested { return current.state != .local && current.state != .widget }
        }
        let result = edit { current in
            guard var current, current.id == request.id else { return nil }
            if current.state == .requested { current.state = .local }
            return current
        }
        return result?.state == .accepted || result?.state == .publishing || result?.state == .finished
    }

    private static var isListening: Bool {
        guard let directory else { return false }
        let fd = open(directory.appendingPathComponent("host.lock").path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        return flock(fd, LOCK_SH | LOCK_NB) != 0 && errno == EWOULDBLOCK
    }

    #if QUOTA_HOST
    static func claim(_ id: UUID) -> Self? {
        edit { current in
            guard var current, current.id == id, current.accept(at: Date()) else { return nil }
            return current
        }
    }

    static func listen(_ refresh: @escaping @MainActor () async -> Void) -> DispatchSourceFileSystemObject? {
        guard let directory else { return nil }
        let fd = open(directory.path, O_EVTONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        let host = open(directory.appendingPathComponent("host.lock").path,
                        O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard host >= 0, flock(host, LOCK_EX | LOCK_NB) == 0 else {
            if host >= 0 { close(host) }
            close(fd)
            return nil
        }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setCancelHandler { close(fd); close(host) }
        source.setEventHandler {
            guard read()?.state == .requested else { return }
            Task { @MainActor in
                guard let accepted = edit({ current in
                    guard var current, current.accept(at: Date()) else { return nil }
                    return current
                }) else { return }
                await refresh()
                accepted.finish()
                WidgetReloader.reload()
            }
        }
        source.resume()
        return source
    }
    #endif
}

/// Single-flight across the host and WidgetKit. Keep the per-source lock
/// through publication, without blocking the other CLI or a timeline redraw.
final class PlanQueryLease: @unchecked Sendable {
    private let fd: Int32

    init?(_ source: PlanSource, directory: URL? = SharedStore.containerURL) {
        guard let url = directory?.appendingPathComponent("query-\(source.rawValue).lock") else {
            fd = -1
            return
        }
        let descriptor = open(url.path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if descriptor >= 0, flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let busy = errno == EWOULDBLOCK
            close(descriptor)
            if busy { return nil }
            // Unavailable locking must not disable querying.
            fd = -1
        } else { fd = descriptor }
    }

    deinit { if fd >= 0 { close(fd) } }
}

extension PlanSnapshot {
    private static var url: URL? { SharedStore.containerURL?.appendingPathComponent("plans-v1.json") }

    static func load() -> PlanSnapshot {
        guard let url, let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(Self.self, from: data) else { return .init() }
        return snapshot
    }

    /// The app and the widget both publish results. Hold the lock just for the
    /// read/modify/write, never while a provider is running.
    static func update(_ change: (inout PlanSnapshot) -> Void) throws -> PlanSnapshot {
        guard let url else { throw CocoaError(.fileWriteUnknown) }
        let fd = open(url.appendingPathExtension("lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw CocoaError(.fileWriteUnknown) }
        let previous = Self.load()
        var snapshot = previous
        change(&snapshot)
        guard snapshot != previous else { return snapshot }
        try JSONEncoder().encode(snapshot).write(to: url, options: .atomic)
        return snapshot
    }
}

/// Share work between widget sizes, the timeline and the interactive button.
actor WidgetPlanRefresh {
    static let shared = WidgetPlanRefresh()
    private static let log = Logger(subsystem: SharedStore.widgetBundleIdentifier, category: "refresh")
    private var inFlight: [PlanSource: Task<Void, Never>] = [:]
    private var lastAttempt: [PlanSource: Date] = [:]
    private var manual: (id: UUID, task: Task<Void, Never>)?

    /// Keep the intent alive while it owns the XPC connections. WidgetKit can
    /// stop this process as soon as perform() and its follow-up timeline return.
    func refreshManually() async {
        if let manual { return await manual.task.value }
        guard let request = DesktopRefresh.recordWidgetRequest() else {
            return await refresh(force: true)
        }
        guard request.state == .widget else { return }
        await start(request).value
    }

    private func start(_ request: DesktopRefresh) -> Task<Void, Never> {
        let task = Task(priority: .userInitiated) {
            await refresh(force: true, request: request)
            request.finish()
            if manual?.id == request.id { manual = nil }
        }
        manual = (request.id, task)
        return task
    }

    func recoverIfNeeded(_ request: DesktopRefresh) async {
        guard request.needsRecovery(at: Date()) else { return }
        if let manual {
            // Fresh timelines are free to render each partial result immediately.
            if request.pendingUntil(at: Date()) == nil { await manual.task.value }
            return
        }
        guard let current = DesktopRefresh.read(), current == request else { return }
        await start(request).value
    }

    func refresh(force: Bool, request: DesktopRefresh? = nil) async {
        let now = Date()
        let snapshot = PlanSnapshot.load()
        let sources = request?.missingSources(in: snapshot) ?? snapshot.sourcesToRefresh(at: now, force: force)
        var tasks: [Task<Void, Never>] = []
        for source in sources {
            // A manual click during a Codex-only poll must still start Antigravity.
            // Timeline redraws can use the rows already saved without waiting.
            if let active = inFlight[source] {
                if force { tasks.append(active) }
                continue
            }
            if let last = lastAttempt[source], now.timeIntervalSince(last) < (force ? 3 : 60) { continue }
            guard let lease = PlanQueryLease(source) else { continue }
            lastAttempt[source] = now
            let task = Task {
                defer {
                    withExtendedLifetime(lease) {}
                    inFlight[source] = nil
                }
                let rows = await Self.query(source, interactive: force)
                do {
                    _ = try PlanSnapshot.update { $0.mergeWidgetResult(source, rows: rows, started: now) }
                    let elapsed = Int(Date().timeIntervalSince(now) * 1000)
                    Self.log.notice("Desktop result \(source.rawValue, privacy: .public) rows=\(rows?.count ?? 0, privacy: .public) ms=\(elapsed, privacy: .public)")
                    if inFlight.count > 1 && (force || manual != nil) { WidgetReloader.reload() }
                    if source == .codex { await CodexAlerts.refresh(fromWidget: true) }
                } catch {
                    Self.log.error("Failed to save desktop quotas")
                }
            }
            inFlight[source] = task
            tasks.append(task)
        }
        if !tasks.isEmpty {
            let count = tasks.count
            Self.log.notice("Desktop refresh manual=\(force, privacy: .public) sources=\(count, privacy: .public)")
        }
        for task in tasks { await task.value }
    }

    private static func query(_ source: PlanSource, interactive: Bool) async -> [PlanRow]? {
        #if QUOTA_HOST
        // On older systems App Intents may run in the already-running host.
        return try? await PlanClient.query(source, timeout: 10, interactive: interactive).get()
        #else
        let connection = NSXPCConnection(serviceName: SharedStore.widgetBundleIdentifier + ".PlanQuery")
        connection.remoteObjectInterface = NSXPCInterface(with: PlanQuerying.self)
        let (stream, replies) = AsyncStream<Data>.makeStream()
        connection.interruptionHandler = { replies.finish() }
        connection.invalidationHandler = { replies.finish() }
        connection.resume()
        defer { connection.invalidate() }
        let proxy = connection.remoteObjectProxyWithErrorHandler { error in
            log.error("Query service unavailable, code=\((error as NSError).code, privacy: .public)")
            replies.finish()
        }
        guard let service = proxy as? PlanQuerying else { return nil }
        service.query(source.rawValue, interactive: interactive) { data in
            if let data { replies.yield(data) }
            replies.finish()
        }
        // Include launch/IPC time in the bound even if the service never replies.
        DispatchQueue.global().asyncAfter(deadline: .now() + 12) { replies.finish() }
        for await data in stream {
            guard let rows = try? JSONDecoder().decode([PlanRow].self, from: data),
                  !rows.isEmpty, rows.allSatisfy({ $0.id.source == source }) else { return nil }
            return rows
        }
        return nil
        #endif
    }
}
