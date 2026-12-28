import Foundation

var failures = 0
func check(_ ok: Bool, _ name: String) {
    if !ok { failures += 1; print("FAIL: \(name)") }
}
func at(_ hour: Int, _ minute: Int = 0) -> Date {
    Calendar.current.date(from: DateComponents(year: 2026, month: 6, day: 10, hour: hour, minute: minute))!
}

var monitor = Monitor()
check(monitor.isDue(now: at(9)), "a script that never ran is due")
monitor.lastRun = at(9)
check(!monitor.isDue(now: at(9, 30)), "interval not elapsed")
check(monitor.isDue(now: at(10)), "interval elapsed")
monitor.repeats = .daily
monitor.hour = 9
monitor.lastRun = at(8)
check(!monitor.isDue(now: at(8, 30)), "daily before its time")
check(monitor.isDue(now: at(9)), "daily at its time")
monitor.lastRun = at(9)
check(!monitor.isDue(now: at(23)), "daily runs once")
monitor.paused = false
monitor.lastRun = at(8)
check(monitor.nextRun(after: at(8)) == at(9), "next daily run is today")
check(monitor.nextRun(after: at(10)) == at(9).addingTimeInterval(86_400), "next daily run is tomorrow")
monitor.repeats = .interval
monitor.minutes = 30
check(monitor.nextRun(after: at(8)) == at(8, 30), "next interval run")
check(monitor.nextRun(after: at(12)) == at(12), "overdue interval runs now")
monitor.repeats = .manual
check(monitor.nextRun() == nil, "manual has no next run")
monitor.repeats = .daily
monitor.paused = true
monitor.lastRun = nil
check(!monitor.isDue(), "paused is never due")

let items = parseItems("plain\n\n{\"title\":\"T\",\"url\":\"https://example.com\"}\n{broken")
check(items.map(\.headline) == ["plain", "T", "{broken"], "lines and JSON parse")

let pretty = parseItems("""
[
  {"id": 1, "name": "api", "status": "up", "ms": 12},
  {"id": 2, "name": "db", "description": "slow"},
  "text entry", 7
]
""")
check(pretty.map(\.headline) == ["api", "db", "text entry", "7"], "pretty printed array")
check(pretty[0].body == "ms: 12 · status: up", "other fields become the detail")
check(pretty[1].body == "slow", "description is the detail")
check(parseItems(#"{"results": [{"title": "a"}, {"title": "b"}]}"#).count == 2, "wrapped list")
check(parseItems("[]").isEmpty && parseItems(#"{"data": []}"#).isEmpty, "empty list has no results")
check(parseItems(#"{"ok": true, "count": 3}"#).map(\.headline) == ["count: 3 · ok: true"], "object without a title")
check(parseItems("{\"title\": \"a\"}\n{\"title\": \"b\"}").count == 2, "JSON lines")
check(parseItems("42").map(\.body) == ["42"], "a number is a line")
check(parseItems("[INFO] started").map(\.body) == ["[INFO] started"], "a log line with brackets")
check(newItems(parseItems(#"[{"id": 1, "name": "api", "ms": 99}]"#),
               since: parseItems(#"[{"id": 1, "name": "api", "ms": 12}]"#)).isEmpty, "same id is not new")
check(items[1].url == "https://example.com", "JSON link")
check(parseItems("a\nb\nc", limit: 2).count == 2, "result limit")
check(newItems(parseItems("a\nb"), since: parseItems("a")).map(\.body) == ["b"], "only new lines")
check(tail("aaa\nbbb\nccc", limit: 6) == "ccc", "trim at a line break")

let ok = runCommand("echo hi; echo warn >&2", in: NSTemporaryDirectory())
check(ok.output == "hi\n" && ok.errorOutput == "warn\n" && ok.error == nil, "successful command")
check(runCommand("echo boom >&2; exit 3", in: NSTemporaryDirectory()).error == "boom", "failed command")
check(runCommand("sleep 5", in: NSTemporaryDirectory(), timeout: 0.5).error?.hasPrefix("Timed out") == true, "timeout")

let storage = Storage(folder: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString))
var job = Monitor()
job.name = "job"
job.command = "echo one"
_ = try! storage.update { $0.monitors = [job] }
check(try! storage.perform(job.id)?.fresh.map(\.body) == ["one"], "first run announces its results")
check(try! storage.perform(job.id)?.fresh.isEmpty == true, "same results are not announced again")
_ = try! storage.update { $0.monitors[0].command = "echo one; echo two" }
check(try! storage.perform(job.id)?.fresh.map(\.body) == ["two"], "only the new line is announced")
check(storage.load().runs?[job.id.uuidString]?.count == 3, "runs are recorded")
check(try! storage.perform(UUID()) == nil, "unknown script is skipped")
check(!storage.isRunning(job.id), "lock is released after a run")

// Two writers must not lose each other's changes.
DispatchQueue.concurrentPerform(iterations: 40) { i in
    var extra = Monitor()
    extra.name = "extra \(i)"
    _ = try! storage.update { $0.monitors.append(extra) }
}
check(storage.load().monitors.count == 41, "concurrent saves all survive")
try? FileManager.default.removeItem(at: storage.folder)

var scheduled = Monitor()
scheduled.minutes = 15
let every = Schedules.agent(for: scheduled, executable: "/x", log: "/l")
check(every?["StartInterval"] as? Int == 900, "interval schedule")
check(every?["ProgramArguments"] as? [String] == ["/x", "--run", scheduled.id.uuidString], "agent arguments")
scheduled.repeats = .daily
check(Schedules.agent(for: scheduled, executable: "/x", log: "/l")?["StartCalendarInterval"] as? [String: Int]
      == ["Hour": 9, "Minute": 0], "daily schedule")
scheduled.paused = true
check(Schedules.agent(for: scheduled, executable: "/x", log: "/l") == nil, "paused has no agent")

// Sync, against a local repository standing in for GitHub.
let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
func dir(_ name: String) -> URL {
    let url = temp.appendingPathComponent(name)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
func write(_ text: String, _ url: URL) { try! text.write(to: url, atomically: true, encoding: .utf8) }
func read(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
let server = dir("server.git"), mine = dir("mine"), other = dir("other")
_ = runCommand("git init -q --bare -b main", in: server.path)
let first = GitSync(folder: mine.path), second = GitSync(folder: other.path)
write("print(1)", mine.appendingPathComponent("a.py"))
write("TOKEN=x", mine.appendingPathComponent(".env"))
check(first.files() == ["a.py"], "secrets are not listed")
check(!first.isRepository, "listing adds nothing to the folder")
do {
    _ = try first.connect(server.path)
    _ = try first.sync()
    write("print(2)", other.appendingPathComponent("b.py"))
    _ = try second.connect(server.path)
    check(read(other.appendingPathComponent("a.py")) == "print(1)", "connecting brings the remote files")
    check(read(other.appendingPathComponent("b.py")) == "print(2)", "connecting keeps local files")
    check(!FileManager.default.fileExists(atPath: other.appendingPathComponent(".env").path), "secrets are not uploaded")
    _ = try second.sync()
    _ = try first.pull()
    check(read(mine.appendingPathComponent("b.py")) == "print(2)", "pull gets changes")
    write("mine", mine.appendingPathComponent("a.py"))
    write("theirs", other.appendingPathComponent("a.py"))
    _ = try second.sync()
    do { _ = try first.sync(); check(false, "conflict is reported") } catch {
        check(read(mine.appendingPathComponent("a.py")) == "mine", "conflict overwrites nothing")
    }
} catch {
    check(false, "sync: \(error.localizedDescription)")
}
// The script list travels with the folder.
let server2 = dir("server2.git")
_ = runCommand("git init -q --bare -b main", in: server2.path)
let here = GitSync(folder: dir("here").path), there = GitSync(folder: dir("there").path)
let hereData = Storage(folder: dir("hereData")), thereData = Storage(folder: dir("thereData"))
var shared = Monitor()
shared.name = "job"
shared.command = "python3 a.py"
shared.folder = here.folder.path
var outside = shared
outside.id = UUID()
outside.folder = "/tmp"
write("print(1)", here.folder.appendingPathComponent("a.py"))
func both(_ sync: GitSync, _ data: Storage) throws -> String {
    _ = try sync.sync()
    return try ScriptList.share(sync, storage: data, upload: true)
}
do {
    try hereData.update { $0.monitors = [shared, outside] }
    _ = try here.connect(server2.path)
    _ = try both(here, hereData)
    _ = try there.connect(server2.path)
    _ = try ScriptList.share(there, storage: thereData, upload: false)
    var got = thereData.load().monitors
    check(got.map(\.id) == [shared.id], "only scripts in the folder are shared")
    check(got.first?.paused == true && got.first?.folder == there.folder.path, "imported paused, in this folder")

    let ran = Run(date: Date(), seconds: 1, error: nil, output: "found", errorOutput: "")
    try hereData.update { $0.runs = [shared.id.uuidString: [ran]] }
    _ = try both(here, hereData)
    _ = try ScriptList.share(there, storage: thereData, upload: false)
    _ = try there.pull()
    _ = try ScriptList.share(there, storage: thereData, upload: false)
    check(thereData.load().runs?[shared.id.uuidString]?.map(\.output) == ["found"], "history arrives")
    check(thereData.load().monitors[0].lastRun != nil, "imported script shows its last run")
    check(ScriptList.combine([ran], [ran]).count == 1, "a run is kept once")
    try thereData.update { $0.monitors[0].paused = false; $0.monitors[0].minutes = 5 }
    _ = try both(there, thereData)
    _ = try both(here, hereData)
    check(hereData.load().monitors.first { $0.id == shared.id }?.minutes == 5, "schedule change arrives")
    check(hereData.load().monitors.first { $0.id == shared.id }?.paused == false, "schedule change does not pause")

    try hereData.update { $0.monitors[0].command = "python3 b.py" }
    _ = try both(here, hereData)
    _ = try both(there, thereData)
    got = thereData.load().monitors
    check(got[0].command == "python3 b.py" && got[0].paused, "a new command arrives paused")

    try thereData.update { $0.monitors = [] }
    _ = try both(there, thereData)
    _ = try both(here, hereData)
    let left = hereData.load().monitors.first { $0.id == shared.id }
    check(left?.paused == true && left?.unshared == true, "removal elsewhere pauses and keeps")
    _ = try both(here, hereData)
    _ = try both(there, thereData)
    check(thereData.load().monitors.isEmpty, "a removed script does not come back")
} catch {
    check(false, "script list: \(error.localizedDescription)")
}

// The app's own folder, which has a space in its path on a real Mac.
let appData = Storage(folder: dir("Application Support"))
let own = GitSync(folder: appData.scriptsFolder.path)
check(own.problem == nil && own.files().isEmpty, "the app's scripts folder can be synced")
do {
    _ = try own.connect(server2.path)
    check(FileManager.default.fileExists(atPath: appData.scriptsFolder.appendingPathComponent("a.py").path),
          "connecting pulls into the app folder")
} catch {
    check(false, "app folder: \(error.localizedDescription)")
}

check(GitSync(folder: NSHomeDirectory()).problem != nil, "the home folder is refused")
do { _ = try first.create(name: "a; rm -rf x"); check(false, "bad name") } catch {}
try? FileManager.default.removeItem(at: temp)

print(failures == 0 ? "All tests passed" : "\(failures) test(s) failed")
exit(failures == 0 ? 0 : 1)
