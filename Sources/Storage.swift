import Foundation

/// The data file, shared by the app and by the background runs that launchd starts.
struct Storage {
    let folder: URL
    var file: URL { folder.appendingPathComponent("data.json") }

    /// Where scripts live unless another folder is chosen. Only this part of the data is synced.
    var scriptsFolder: URL {
        let url = folder.appendingPathComponent("scripts", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// The folder chosen for syncing, or the app's own.
    var syncedFolder: String {
        let chosen = UserDefaults.standard.string(forKey: "syncFolder") ?? ""
        return chosen.isEmpty ? scriptsFolder.path : chosen
    }

    /// Set SCRIPT_STATUS_DATA to try the app on other data. Schedules are left alone while it is set.
    static let override = ProcessInfo.processInfo.environment["SCRIPT_STATUS_DATA"]
    static let standard = Storage(folder: override.map { URL(fileURLWithPath: $0, isDirectory: true) }
        ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ScriptStatus", isDirectory: true))

    init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// Takes a file lock. Returns nil if it is held elsewhere and `wait` is false.
    private func lock(_ name: String, wait: Bool) -> Int32? {
        let handle = open(folder.appendingPathComponent(name).path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard handle >= 0 else { return nil }
        if flock(handle, wait ? LOCK_EX : LOCK_EX | LOCK_NB) == 0 { return handle }
        close(handle)
        return nil
    }

    private func unlock(_ handle: Int32) {
        flock(handle, LOCK_UN)
        close(handle)
    }

    private func read() -> Saved {
        guard let data = try? Data(contentsOf: file) else { return Saved() }
        if let saved = try? JSONDecoder().decode(Saved.self, from: data) { return saved }
        // Keep an unreadable file instead of overwriting it on the next save.
        try? FileManager.default.moveItem(at: file, to: folder.appendingPathComponent("data.unreadable.json"))
        return Saved()
    }

    func load() -> Saved {
        let handle = lock("data.lock", wait: true)
        defer { handle.map(unlock) }
        return read()
    }

    /// Reads the newest data, applies the change and writes it, without another process in between.
    @discardableResult
    func update(_ change: (inout Saved) -> Void) throws -> Saved {
        let handle = lock("data.lock", wait: true)
        defer { handle.map(unlock) }
        var saved = read()
        change(&saved)
        try JSONEncoder().encode(saved).write(to: file, options: .atomic)
        return saved
    }

    /// Held for as long as a script runs, so it never runs twice at once.
    private func runLock(_ id: UUID) -> Int32? {
        for _ in 0..<5 {
            if let handle = lock("run-\(id.uuidString).lock", wait: false) { return handle }
            usleep(50_000) // The app may be checking whether it is running.
        }
        return nil
    }

    func isRunning(_ id: UUID) -> Bool {
        guard let handle = lock("run-\(id.uuidString).lock", wait: false) else { return true }
        unlock(handle)
        return false
    }

    /// Runs a script, records the run and returns what should be announced.
    /// Returns nil if the script no longer exists or is already running.
    func perform(_ id: UUID) throws -> (monitor: Monitor, fresh: [Item])? {
        guard let held = runLock(id) else { return nil }
        defer { unlock(held) }
        guard let monitor = load().monitors.first(where: { $0.id == id }) else { return nil }
        let started = Date()
        let result = runCommand(monitor.command, in: monitor.folder)
        let items = parseItems(result.output)
        var outcome: (monitor: Monitor, fresh: [Item])?
        try update { saved in
            // It may have been edited or deleted while it ran.
            guard let index = saved.monitors.firstIndex(where: { $0.id == id }) else { return }
            let current = saved.monitors[index]
            var all = saved.runs ?? [:]
            let history = all[id.uuidString] ?? []

            // New results only, unless the script asks for every line.
            var fresh: [Item] = []
            if current.replaces == false {
                fresh = items
            } else if result.error == nil {
                fresh = newItems(items, since: history.first { $0.error == nil }?.items ?? [])
            }
            // Report a failure once, not on every run while it stays broken.
            if let error = result.error, current.error == nil {
                fresh.insert(Item(title: "\(current.name) failed", body: error), at: 0)
            }

            saved.monitors[index].lastRun = Date()
            saved.monitors[index].error = result.error
            let record = Run(date: started, seconds: Date().timeIntervalSince(started), error: result.error,
                             output: tail(result.output), errorOutput: tail(result.errorOutput),
                             results: items, code: result.code)
            all[id.uuidString] = Array(([record] + history).prefix(20))
            saved.runs = all
            outcome = (current, fresh)
        }
        return outcome
    }
}
