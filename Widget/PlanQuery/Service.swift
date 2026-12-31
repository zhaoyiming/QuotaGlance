import Foundation

/// Private to the widget. The client cannot supply commands, paths or credentials.
@main
final class PlanQueryService: NSObject, NSXPCListenerDelegate, PlanQuerying {
    static func main() {
        let service = PlanQueryService()
        let listener = NSXPCListener.service()
        listener.delegate = service
        withExtendedLifetime(service) { listener.resume() }
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: PlanQuerying.self)
        connection.exportedObject = self
        connection.resume()
        return true
    }

    func query(_ name: String, interactive: Bool, reply: @escaping (Data?) -> Void) {
        guard let source = PlanSource(rawValue: name) else { reply(nil); return }
        Task(priority: interactive ? .userInitiated : .utility) {
            let result = await PlanClient.query(source, timeout: 10, interactive: interactive)
            reply(try? JSONEncoder().encode(result.get()))
        }
    }

    /// Only an outstanding desktop ticket can be claimed. Run the signed
    /// containing executable in its one-shot mode, without LaunchServices,
    /// an application session, a window or a login item.
    func refreshDesktop(_ id: String, reply: @escaping () -> Void) {
        var url = Bundle.main.bundleURL
        for _ in 0..<6 { url.deleteLastPathComponent() }
        guard let ticket = UUID(uuidString: id), url.pathExtension == "app",
              let bundle = Bundle(url: url), let identifier = bundle.bundleIdentifier,
              Bundle.main.bundleIdentifier == identifier + ".widget.PlanQuery",
              let executable = bundle.executableURL else { reply(); return }
        let task = Process()
        task.executableURL = executable
        task.arguments = ["--desktop-refresh-once", ticket.uuidString]
        task.qualityOfService = .userInitiated
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        task.terminationHandler = { _ in reply() }
        do { try task.run() }
        catch { task.terminationHandler = nil; reply() }
    }
}
