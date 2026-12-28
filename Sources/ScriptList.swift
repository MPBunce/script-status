import Foundation

/// The part of a script's entry that is saved in the synced folder: how to run it, not what happened.
struct Definition: Codable, Equatable {
    var id: UUID
    var name: String
    var command: String
    /// Relative to the synced folder; empty for the folder itself.
    var subfolder: String
    var repeats: Repeat
    var minutes: Int
    var hour: Int
    var minute: Int
    var style: Style
    var replaces: Bool?
}

enum ScriptList {
    static let fileName = "script-status.json"
    /// Recent runs and their results, keyed by script id.
    static let historyName = "script-history.json"
    static let historyLimit = 20

    /// Every run from either side once, newest first.
    static func combine(_ mine: [Run], _ theirs: [Run]) -> [Run] {
        var seen = Set<UUID>()
        return Array((mine + theirs).sorted { $0.date > $1.date }
            .filter { seen.insert($0.id).inserted }
            .prefix(historyLimit))
    }

    /// Combines this Mac's entries and the repository's, given what both last agreed on.
    /// Where both changed the same entry, this Mac's version is kept.
    static func merge(base: [Definition], local: [Definition], remote: [Definition]) -> [Definition] {
        func byID(_ list: [Definition]) -> [UUID: Definition] {
            Dictionary(list.map { ($0.id, $0) }) { first, _ in first }
        }
        let (b, l, r) = (byID(base), byID(local), byID(remote))
        return Set(l.keys).union(r.keys).compactMap { id -> Definition? in
            if l[id] == b[id] { return r[id] }
            if r[id] == b[id] { return l[id] }
            return l[id] ?? r[id]
        }
        .sorted { ($0.name, $0.id.uuidString) < ($1.name, $1.id.uuidString) }
    }

    /// Brings the repository's list into the app, and with `upload` saves this Mac's changes to it.
    /// Returns what changed here, if anything.
    static func share(_ sync: GitSync, storage: Storage, upload: Bool) throws -> String {
        guard let address = sync.remote else { return "" }
        let file = sync.folder.appendingPathComponent(fileName)
        let exists = FileManager.default.fileExists(atPath: file.path)
        var remote: [Definition] = []
        if exists {
            do { remote = try JSONDecoder().decode([Definition].self, from: Data(contentsOf: file)) }
            catch { throw SyncError(message: "\(fileName) could not be read, so scripts were left as they are.") }
        }

        let historyFile = sync.folder.appendingPathComponent(historyName)
        let oldHistory = try? Data(contentsOf: historyFile)
        var theirs: [String: [Run]] = [:]
        if let oldHistory {
            do { theirs = try JSONDecoder().decode([String: [Run]].self, from: oldHistory) }
            catch { throw SyncError(message: "\(historyName) could not be read, so scripts were left as they are.") }
        }

        var merged: [Definition] = []
        var history: [String: [Run]] = [:]
        var added = 0, changed = 0, removed = 0
        try storage.update { saved in
            let base = exists && saved.sharedFrom == address ? saved.shared ?? [] : []
            let local = saved.monitors.compactMap { definition(of: $0, in: sync.folder) }
            merged = merge(base: base, local: local, remote: remote)

            for entry in local where !merged.contains(where: { $0.id == entry.id }) {
                // Removed on another Mac. A script moved out of the folder here is not in `local`.
                guard let index = saved.monitors.firstIndex(where: { $0.id == entry.id }) else { continue }
                saved.monitors[index].paused = true
                saved.monitors[index].unshared = true
                removed += 1
            }
            for entry in merged {
                if let index = saved.monitors.firstIndex(where: { $0.id == entry.id }) {
                    guard let mine = local.first(where: { $0.id == entry.id }), mine != entry else { continue }
                    // Something different would run, so wait to be looked at.
                    if mine.command != entry.command || mine.subfolder != entry.subfolder {
                        saved.monitors[index].paused = true
                    }
                    apply(entry, to: &saved.monitors[index], in: sync.folder)
                    changed += 1
                } else {
                    var monitor = Monitor()
                    monitor.id = entry.id
                    monitor.paused = true
                    apply(entry, to: &monitor, in: sync.folder)
                    saved.monitors.append(monitor)
                    added += 1
                }
            }
            var all = saved.runs ?? [:]
            for entry in merged {
                let key = entry.id.uuidString
                let runs = combine(all[key] ?? [], theirs[key] ?? [])
                if runs.isEmpty { continue }
                history[key] = runs
                guard let index = saved.monitors.firstIndex(where: { $0.id == entry.id }) else { continue }
                all[key] = runs
                // A script new to this Mac shows how it last went.
                if saved.monitors[index].lastRun == nil {
                    saved.monitors[index].lastRun = runs[0].date
                    saved.monitors[index].error = runs[0].error
                }
            }
            saved.runs = all
            saved.shared = remote
            saved.sharedFrom = address
        }

        if upload {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            var files: [(name: String, data: Data)] = []
            let listed = remote.sorted { ($0.name, $0.id.uuidString) < ($1.name, $1.id.uuidString) }
            if merged != listed { files.append((fileName, try encoder.encode(merged))) }
            let runs = try encoder.encode(history)
            if runs != oldHistory && !(history.isEmpty && oldHistory == nil) { files.append((historyName, runs)) }
            if !files.isEmpty {
                try sync.upload(files)
                try storage.update { $0.shared = merged }
            }
        }

        func count(_ n: Int) -> String { "\(n) script\(n == 1 ? "" : "s")" }
        var notes: [String] = []
        if added > 0 { notes.append("Added \(count(added)), paused until you resume.") }
        if changed > 0 { notes.append("Updated \(count(changed)).") }
        if removed > 0 { notes.append("Paused \(count(removed)) removed on another Mac.") }
        return notes.joined(separator: " ")
    }

    /// Nil for scripts that are not shared: no command, outside the folder, or removed elsewhere.
    private static func definition(of monitor: Monitor, in root: URL) -> Definition? {
        if monitor.unshared == true || monitor.command.isEmpty { return nil }
        let folder = URL(fileURLWithPath: (monitor.folder as NSString).expandingTildeInPath)
            .resolvingSymlinksInPath().path
        guard folder == root.path || folder.hasPrefix(root.path + "/") else { return nil }
        return Definition(id: monitor.id, name: monitor.name, command: monitor.command,
                          subfolder: String(folder.dropFirst(root.path.count + 1)),
                          repeats: monitor.repeats, minutes: monitor.minutes, hour: monitor.hour,
                          minute: monitor.minute, style: monitor.style, replaces: monitor.replaces)
    }

    private static func apply(_ entry: Definition, to monitor: inout Monitor, in root: URL) {
        // A file from elsewhere must not point outside the folder.
        let parts = entry.subfolder.split(separator: "/").filter { $0 != ".." && $0 != "." }
        monitor.name = entry.name
        monitor.command = entry.command
        monitor.folder = parts.reduce(root) { $0.appendingPathComponent(String($1)) }.path
        monitor.repeats = entry.repeats
        monitor.minutes = max(entry.minutes, 1)
        monitor.hour = min(max(entry.hour, 0), 23)
        monitor.minute = min(max(entry.minute, 0), 59)
        monitor.style = entry.style
        monitor.replaces = entry.replaces
    }
}
