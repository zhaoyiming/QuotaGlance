import Darwin
import Foundation

/// Shared by the app and its private query service. Never linked into the widget.
enum PlanClient {
    typealias Failure = PlanParser.Failure
    // Each CLI has its own serial queue. A slow Antigravity login must not
    // prevent Codex from returning a new quota or confirming a reset.
    private static let codex = DispatchQueue(label: "QuotaGlance.plans.codex", qos: .utility,
                                            autoreleaseFrequency: .workItem)
    private static let antigravity = DispatchQueue(label: "QuotaGlance.plans.antigravity", qos: .utility,
                                                  autoreleaseFrequency: .workItem)

    static func query(_ source: PlanSource, timeout: TimeInterval = 30,
                      interactive: Bool = false) async -> Result<[PlanRow], Failure> {
        await withCheckedContinuation { done in
            let queue = source == .codex ? codex : antigravity
            queue.async(qos: interactive ? .userInitiated : .utility) {
                do {
                    done.resume(returning: .success(try run(source, timeout: timeout, interactive: interactive)))
                } catch let error as Failure {
                    done.resume(returning: .failure(error))
                } catch {
                    done.resume(returning: .failure(.response))
                }
            }
        }
    }

    private static func binary(_ source: PlanSource) throws -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let paths = source == .codex ? [
            "/opt/homebrew/lib/node_modules/@openai/codex/node_modules/@openai/codex-darwin-arm64/vendor/aarch64-apple-darwin/bin/codex",
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "/Applications/Codex.app/Contents/Resources/codex",
            "/opt/homebrew/bin/codex", "/usr/local/bin/codex"
        ] : ["\(home)/.local/bin/agy", "/opt/homebrew/bin/agy", "/usr/local/bin/agy"]
        guard let path = paths.first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw Failure.missing
        }
        return URL(fileURLWithPath: path)
    }

    private static func run(_ source: PlanSource, timeout: TimeInterval, interactive: Bool) throws -> [PlanRow] {
        let task = Process()
        if interactive { task.qualityOfService = .userInitiated }
        task.executableURL = try binary(source)
        task.arguments = source == .codex ? ["app-server", "--listen", "stdio://"] : ["usage", "--json"]
        let home = FileManager.default.homeDirectoryForCurrentUser
        task.currentDirectoryURL = home
        let keep = ["HOME","USER","LOGNAME","TMPDIR","LANG","LC_ALL","__CF_USER_TEXT_ENCODING",
                    "HTTP_PROXY","HTTPS_PROXY","ALL_PROXY","NO_PROXY","http_proxy","https_proxy","no_proxy"]
        var env = ProcessInfo.processInfo.environment.filter { keep.contains($0.key) }
        env["HOME"] = home.path
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"
        task.environment = env
        task.standardError = FileHandle.nullDevice
        let output = Pipe(), input = Pipe()
        task.standardOutput = output
        task.standardInput = source == .codex ? input : FileHandle.nullDevice
        try task.run()
        let reader = output.fileHandleForReading
        let writer = input.fileHandleForWriting
        defer {
            try? writer.close()
            try? reader.close()
            // Both clients normally exit after their reply. Never hold a fresh
            // quota while waiting for shutdown, but still bound child lifetime.
            if task.isRunning {
                let cleanup = DispatchQueue.global(qos: .utility)
                cleanup.asyncAfter(deadline: .now() + 1.5) {
                    guard task.isRunning else { return }
                    task.terminate()
                    cleanup.asyncAfter(deadline: .now() + 0.5) {
                        if task.isRunning { Darwin.kill(task.processIdentifier, SIGKILL) }
                    }
                }
            }
        }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 8192)
        func receive() throws -> Bool {
            let seconds = deadline - ProcessInfo.processInfo.systemUptime
            guard seconds > 0 else { throw Failure.timeout }
            var fd = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&fd, 1, Int32(seconds * 1000))
            if ready == 0 { throw Failure.timeout }
            if ready == -1 && errno == EINTR { return true }
            guard ready > 0 else { throw Failure.unavailable }
            let n = read(fd.fd, &chunk, chunk.count)
            if n == -1 && errno == EINTR { return true }
            guard n >= 0, buffer.count + n <= 2_000_000 else { throw Failure.response }
            if n == 0 { return false }
            buffer.append(contentsOf: chunk.prefix(n))
            return true
        }
        if source == .antigravity {
            while try receive() {
                if let rows = PlanParser.completeAntigravityReply(buffer) { return rows }
            }
            guard !buffer.isEmpty else { throw Failure.unavailable }
            return try PlanParser.antigravity(buffer)
        }

        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        func send(_ json: String) throws {
            try writer.write(contentsOf: Data((json + "\n").utf8))
        }
        func reply(_ id: Int) throws -> Data {
            while true {
                if let newline = buffer.firstIndex(of: 10) {
                    let line = Data(buffer[..<newline])
                    buffer.removeSubrange(...newline)
                    guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                          obj["id"] as? Int == id else { continue }
                    guard obj["result"] != nil, obj["error"] == nil else { throw Failure.unavailable }
                    return line
                }
                guard try receive() else { throw Failure.unavailable }
            }
        }
        try send(#"{"id":1,"method":"initialize","params":{"clientInfo":{"name":"quota_glance","title":"QuotaGlance","version":"1.1"}}}"#)
        _ = try reply(1)
        try send(#"{"method":"initialized"}"#)
        try send(#"{"id":2,"method":"account/rateLimits/read"}"#)
        return try PlanParser.codex(reply(2))
    }
}
