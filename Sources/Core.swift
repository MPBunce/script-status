import Foundation

// MARK: - Model

enum Repeat: String, Codable, CaseIterable {
    case manual = "Only when I press Run"
    case interval = "Every few minutes"
    case daily = "Daily at a time"
}

enum Style: String, Codable, CaseIterable {
    case sound = "Banner with sound"
    case banner = "Silent banner"
    case list = "In the app only"
}

struct Monitor: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var command = ""
    var folder = NSHomeDirectory()
    var repeats = Repeat.interval
    var minutes = 60
    var hour = 9
    var minute = 0
    var style = Style.sound
    var paused = false
    /// Optional so data saved without it still loads.
    var replaces: Bool?
    var lastRun: Date?
    var error: String?

    func isDue(now: Date = Date()) -> Bool {
        if paused || repeats == .manual { return false }
        guard let lastRun else { return true }
        if repeats == .interval { return now.timeIntervalSince(lastRun) >= Double(max(minutes, 1) * 60) }
        guard let today = Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: now)
        else { return false }
        return now >= today && lastRun < today
    }

    /// When the schedule will next fire, as near as the app can tell. Nil if it will not run by itself.
    func nextRun(after now: Date = Date()) -> Date? {
        switch repeats {
        case _ where paused: return nil
        case .manual: return nil
        case .interval:
            let due = (lastRun ?? now).addingTimeInterval(Double(max(minutes, 1) * 60))
            return max(due, now)
        case .daily:
            return Calendar.current.nextDate(after: now, matching: DateComponents(hour: hour, minute: minute),
                                             matchingPolicy: .nextTime)
        }
    }

    var scheduleLabel: String {
        switch repeats {
        case .manual: return "manual"
        case .interval: return "every \(minutes) min"
        case .daily: return String(format: "daily at %02d:%02d", hour, minute)
        }
    }
}

/// One line a script printed.
struct Item: Codable, Identifiable {
    var id = UUID()
    var title: String
    var body: String
    var url: String?

    /// What makes two lines the same result.
    var key: String { "\(title)\n\(body)\n\(url ?? "")" }
    /// A plain line has no title of its own.
    var headline: String { title.isEmpty ? body : title }
}

struct Run: Codable, Identifiable {
    var id = UUID()
    var date: Date
    var seconds: Double
    var error: String?
    var output: String
    var errorOutput: String
    /// Kept apart from the output, which may be trimmed. Optional so older runs still load.
    var results: [Item]?
    var code: Int32?

    var items: [Item] { results ?? parseItems(output) }
}

struct Saved: Codable {
    var monitors: [Monitor] = []
    /// Recent runs, newest first, keyed by monitor id.
    var runs: [String: [Run]]?
}

// MARK: - Running commands

/// Runs a command in a login shell, so tools installed on the user's PATH are found.
/// Output goes to temporary files so a chatty command cannot block on a full pipe.
func runCommand(_ command: String, in folder: String, timeout: TimeInterval = 120) -> (output: String, errorOutput: String, error: String?, code: Int32?) {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let outURL = base.appendingPathExtension("out")
    let errURL = base.appendingPathExtension("err")
    defer {
        try? FileManager.default.removeItem(at: outURL)
        try? FileManager.default.removeItem(at: errURL)
    }
    FileManager.default.createFile(atPath: outURL.path, contents: nil)
    FileManager.default.createFile(atPath: errURL.path, contents: nil)
    do {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", command]
        process.currentDirectoryURL = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath)
        process.environment = ProcessInfo.processInfo.environment.merging(["PYTHONUNBUFFERED": "1"]) { _, new in new }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = try FileHandle(forWritingTo: outURL)
        process.standardError = try FileHandle(forWritingTo: errURL)
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        try process.run()
        var timedOut = false
        if done.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            // Stop what the shell started, then the shell itself.
            let children = Process()
            children.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
            children.arguments = ["-P", "\(process.processIdentifier)"]
            try? children.run()
            process.terminate()
            done.wait()
        }
        // Decoding this way keeps output that is not valid UTF-8.
        let output = String(decoding: (try? Data(contentsOf: outURL)) ?? Data(), as: UTF8.self)
        let stderr = String(decoding: (try? Data(contentsOf: errURL)) ?? Data(), as: UTF8.self)
        if timedOut { return (output, stderr, "Timed out after \(Int(timeout)) seconds", nil) }
        if process.terminationStatus != 0 {
            let last = stderr.split(separator: "\n").last.map(String.init)
            return (output, stderr, last ?? "Exited with code \(process.terminationStatus)", process.terminationStatus)
        }
        return (output, stderr, nil, 0)
    } catch {
        return ("", "", error.localizedDescription, nil)
    }
}

// MARK: - Results

/// Each printed line is a result. A JSON object with a "title" can also set "body" and "url".
func parseItems(_ output: String, limit: Int = 500) -> [Item] {
    Array(output.split(whereSeparator: \.isNewline).lazy.compactMap { raw -> Item? in
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.isEmpty { return nil }
        if let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
           let title = object["title"] as? String {
            return Item(title: title, body: object["body"] as? String ?? "", url: object["url"] as? String)
        }
        return Item(title: "", body: line)
    }.prefix(limit))
}

/// Results that the previous list did not have.
func newItems(_ items: [Item], since previous: [Item]) -> [Item] {
    let old = Set(previous.map(\.key))
    return items.filter { !old.contains($0.key) }
}

/// The end of long output, starting at a whole line where there is one.
func tail(_ text: String, limit: Int = 20_000) -> String {
    guard text.count > limit else { return text }
    let end = text.suffix(limit)
    guard let newline = end.firstIndex(where: \.isNewline) else { return String(end) }
    return String(end[end.index(after: newline)...])
}
