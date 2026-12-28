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
    /// Set when another Mac removed it from the synced list, so it is not added back.
    var unshared: Bool?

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
    /// The script's own "id", if it gave one.
    var ref: String?

    /// What makes two results the same. An id wins, so a changing field does not make an old result new.
    var key: String { ref.map { "id:\($0)" } ?? "\(title)\n\(body)\n\(url ?? "")" }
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
    /// The synced script list as last seen in the repository, and which repository that was.
    var shared: [Definition]?
    var sharedFrom: String?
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

/// Turns what a command printed into results. It understands, in this order:
/// a JSON document that is an array or an object (also pretty printed, or wrapped in "results", "items" or "data"),
/// and otherwise one result per line, where a line may itself be a JSON object.
func parseItems(_ output: String, limit: Int = 500) -> [Item] {
    let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
    if let document = json(text), let entries = entries(of: document) {
        return Array(entries.prefix(limit).map(item))
    }
    return Array(text.split(whereSeparator: \.isNewline).lazy.compactMap { raw -> Item? in
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.isEmpty { return nil }
        if let object = json(line) as? [String: Any] { return item(object) }
        return Item(title: "", body: line)
    }.prefix(limit))
}

private let titleKeys = ["title", "name", "message"]
private let bodyKeys = ["body", "description", "detail"]
private let linkKeys = ["url", "link", "html_url"]

/// Only arrays and objects count; a bare number or string is just a line of text.
private func json(_ text: String) -> Any? {
    guard text.hasPrefix("{") || text.hasPrefix("[") else { return nil }
    return try? JSONSerialization.jsonObject(with: Data(text.utf8))
}

private func entries(of document: Any) -> [Any]? {
    if let array = document as? [Any] { return array }
    guard let object = document as? [String: Any] else { return nil }
    if titleKeys.allSatisfy({ object[$0] == nil }) {
        for key in ["results", "items", "data"] {
            if let array = object[key] as? [Any] { return array }
        }
    }
    return [object]
}

/// Text for a single value. Nested objects and lists are left out.
private func scalar(_ value: Any?) -> String? {
    switch value {
    case let string as String: return string.isEmpty ? nil : string
    case let number as NSNumber:
        return CFGetTypeID(number) == CFBooleanGetTypeID() ? (number.boolValue ? "true" : "false") : number.stringValue
    default: return nil
    }
}

private func item(_ entry: Any) -> Item {
    guard let object = entry as? [String: Any] else {
        return Item(title: "", body: scalar(entry) ?? "\(entry)")
    }
    func first(_ keys: [String]) -> (key: String, value: String)? {
        for key in keys {
            if let value = scalar(object[key]) { return (key, value) }
        }
        return nil
    }
    let title = first(titleKeys), body = first(bodyKeys), link = first(linkKeys)
    let id = scalar(object["id"])

    // With no title or description of its own, show the object's other fields.
    let used = [title?.key, body?.key, link?.key, "id"].compactMap { $0 }
    let others = object.keys.sorted().filter { !used.contains($0) }
        .compactMap { key in scalar(object[key]).map { "\(key): \($0)" } }
    let summary = String(others.prefix(4).joined(separator: " · ").prefix(200))

    let headline = title?.value ?? body?.value ?? (summary.isEmpty ? id ?? "(empty)" : summary)
    let detail = title != nil ? body?.value ?? summary : (body != nil ? summary : "")
    return Item(title: headline, body: detail, url: link?.value, ref: id)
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
