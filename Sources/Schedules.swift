import Foundation

/// Keeps one launchd agent per scheduled script, so it runs whether or not the app is open.
enum Schedules {
    static let prefix = "com.mpbunce.scriptstatus.job."
    static let folder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/LaunchAgents", isDirectory: true)

    static func label(_ id: UUID) -> String { prefix + id.uuidString }

    /// Nil when the script should not run on its own.
    static func agent(for monitor: Monitor, executable: String, log: String) -> [String: Any]? {
        if monitor.paused || monitor.repeats == .manual { return nil }
        var agent: [String: Any] = [
            "Label": label(monitor.id),
            "ProgramArguments": [executable, "--run", monitor.id.uuidString],
            "StandardOutPath": log,
            "StandardErrorPath": log,
        ]
        if monitor.repeats == .interval {
            agent["StartInterval"] = max(monitor.minutes, 1) * 60
        } else {
            agent["StartCalendarInterval"] = ["Hour": monitor.hour, "Minute": monitor.minute]
        }
        return agent
    }

    @discardableResult
    private static func launchctl(_ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }

    /// Adds, changes and removes agents to match the scripts. Returns a message if any could not be loaded.
    static func sync(_ monitors: [Monitor], executable: String, log: String) -> String? {
        let domain = "gui/\(getuid())"
        var failed: [String] = []
        var wanted: Set<String> = []
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        for monitor in monitors {
            guard let agent = agent(for: monitor, executable: executable, log: log) else { continue }
            let name = label(monitor.id)
            wanted.insert(name + ".plist")
            let file = folder.appendingPathComponent(name + ".plist")
            let current = (try? Data(contentsOf: file))
                .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) } as? NSDictionary
            // Reloading restarts an interval, so leave an unchanged, loaded agent alone.
            if current == agent as NSDictionary, launchctl(["print", "\(domain)/\(name)"]) == 0 { continue }
            launchctl(["bootout", "\(domain)/\(name)"])
            guard let data = try? PropertyListSerialization.data(fromPropertyList: agent, format: .xml, options: 0),
                  (try? data.write(to: file, options: .atomic)) != nil,
                  launchctl(["bootstrap", domain, file.path]) == 0
            else {
                failed.append(monitor.name)
                continue
            }
        }

        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for file in files where file.hasPrefix(prefix) && file.hasSuffix(".plist") && !wanted.contains(file) {
            launchctl(["bootout", "\(domain)/\(file.dropLast(".plist".count))"])
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(file))
        }
        return failed.isEmpty ? nil : "Could not schedule \(failed.joined(separator: ", "))."
    }
}
